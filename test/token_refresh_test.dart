import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:note_for_android/core/network/auth_error_codes.dart';
import 'package:note_for_android/core/network/http_client.dart';

/// 双 token 无感刷新拦截器测试（009-flutter-double-token）
///
/// 用脚本化假 Adapter 模拟后端响应，覆盖：
/// - 401 + EXPIRED_NEED_REFRESH → 刷新后自动重发原请求（用户无感）
/// - 并发 401 单飞锁（只发一次 refresh）
/// - 不可恢复 401 → 强制登出回调、不刷新
/// - 刷新失败 → 强制登出回调
/// - 白名单接口（refresh 自身）401 不触发刷新（防死循环）
/// - 重试后的请求再次 401 不再刷新（防无限循环）
/// - plain 模式下 401 body（JSON 字符串）的 err/message 提取
void main() {
  late ScriptedAdapter adapter;
  var currentAccess = 'old';
  var refreshResult = 'new';
  var refreshCalls = 0;
  final logoutErrs = <String?>[];

  setUp(() {
    currentAccess = 'old';
    refreshResult = 'new';
    refreshCalls = 0;
    logoutErrs.clear();
    adapter = ScriptedAdapter();
    HttpClient.init(
      baseUrl: 'http://test',
      tokenProvider: TokenProvider(
        getToken: () => currentAccess,
        refreshToken: () async {
          refreshCalls++;
          currentAccess = refreshResult; // 模拟 UserStore 换新后 getToken 生效
          return refreshResult;
        },
        onForcedLogout: logoutErrs.add,
      ),
    );
    HttpClient.instance.dio.httpClientAdapter = adapter;
  });

  ResponseBody jsonBody(Map<String, dynamic> body, int status) =>
      ResponseBody.fromString(
        jsonEncode(body),
        status,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );

  ResponseBody expired401() => jsonBody({
        'code': 401,
        'err': AuthErrorCodes.expiredNeedRefresh,
        'message': '登录已过期，请刷新后重试',
      }, 401);

  test('401 EXPIRED_NEED_REFRESH → 刷新并用新 token 重发原请求，调用方无感', () async {
    adapter.responder = (options) async {
      expect(options.path, '/api/note/list');
      if (options.headers['Authorization'] == 'Bearer old') {
        return expired401();
      }
      return jsonBody({'code': 200, 'message': 'ok', 'data': [1, 2]}, 200);
    };

    final res = await HttpClient.instance.get<List>('/api/note/list');

    expect(res.isSuccess, isTrue);
    expect(res.code, 200);
    expect(refreshCalls, 1); // 只刷新一次
    // 重发请求携带的是新 token
    final retried = adapter.requests
        .where((r) => r.path == '/api/note/list')
        .toList()
        .last;
    expect(retried.headers['Authorization'], 'Bearer new');
    expect(logoutErrs, isEmpty); // 无感：不触发登出
  });

  test('并发两个 401 → 单飞锁只刷新一次，两个请求均重发成功', () async {
    adapter.responder = (options) async {
      final path = options.path;
      if (path == '/api/note/a' || path == '/api/note/b') {
        if (options.headers['Authorization'] == 'Bearer old') {
          return expired401();
        }
        return jsonBody({'code': 200, 'message': 'ok'}, 200);
      }
      fail('unexpected path: $path');
    };

    final results = await Future.wait([
      HttpClient.instance.get('/api/note/a'),
      HttpClient.instance.get('/api/note/b'),
    ]);

    expect(results.every((r) => r.code == 200), isTrue);
    expect(refreshCalls, 1, reason: '并发 401 必须复用同一次刷新');
    expect(logoutErrs, isEmpty);
  });

  test('不可恢复 401（TOKEN_INVALIDATED）→ 不刷新，触发强制登出，err 透传给调用方', () async {
    adapter.responder = (options) async => jsonBody({
          'code': 401,
          'err': AuthErrorCodes.tokenInvalidated,
          'message': '登录状态已失效，请重新登录',
        }, 401);

    final res = await HttpClient.instance.get('/api/note/list');

    expect(res.isSuccess, isFalse);
    expect(res.code, 401);
    expect(res.err, AuthErrorCodes.tokenInvalidated);
    expect(res.message, '登录状态已失效，请重新登录'); // plain body 的 message 提取
    expect(refreshCalls, 0);
    expect(logoutErrs, [AuthErrorCodes.tokenInvalidated]);
  });

  test('刷新失败（refresh 回调返回 null）→ 不踢登录，原错误透传', () async {
    // 暂态失败（网络抖动）时凭证仍有效，是否登出由刷新实现方在
    // "refresh 确认失效(401)"时自行决定；拦截器对 null 仅透传
    refreshResult = '';
    adapter.responder = (options) async => expired401();

    final res = await HttpClient.instance.get('/api/note/list');

    expect(res.isSuccess, isFalse);
    expect(res.err, AuthErrorCodes.expiredNeedRefresh);
    expect(refreshCalls, 1);
    expect(logoutErrs, isEmpty, reason: '暂态刷新失败不得强制登出');
  });

  test('重发 FormData 请求时 clone，不因已 finalize 而崩溃', () async {
    adapter.responder = (options) async {
      if (options.headers['Authorization'] == 'Bearer old') {
        return expired401();
      }
      return jsonBody({'code': 200, 'message': 'ok'}, 200);
    };

    final res = await HttpClient.instance.upload(
      '/api/note/upload',
      formData: FormData.fromMap({
        'file': MultipartFile.fromString('content'),
      }),
    );

    expect(res.code, 200, reason: 'FormData 已 finalize，重发必须 clone 才能成功');
  });

  test('白名单 refresh 接口自身 401 → 不触发刷新（防死循环），不触发登出', () async {
    adapter.responder = (options) async => jsonBody({
          'code': 401,
          'err': AuthErrorCodes.refreshTokenInvalid,
          'message': '登录已过期，请重新登录',
        }, 401);

    final res = await HttpClient.instance.post('/api/auth/user/refresh');

    expect(res.isSuccess, isFalse);
    expect(res.err, AuthErrorCodes.refreshTokenInvalid);
    expect(refreshCalls, 0, reason: 'refresh 自身的 401 严禁再触发刷新');
    expect(logoutErrs, isEmpty, reason: '白名单 401 由调用方（UserStore）自行处理');
  });

  test('重发后再次 401 → 不再二次刷新（防无限循环）', () async {
    adapter.responder = (options) async {
      if (options.extra['_auth_retried_'] == true) {
        return expired401(); // 新 token 仍过期
      }
      return expired401();
    };

    final res = await HttpClient.instance.get('/api/note/list');

    expect(res.isSuccess, isFalse);
    expect(refreshCalls, 1);
  });

  test('请求发出期间 token 已被其他请求换新 → 直接复用新 token，不再刷新', () async {
    // 场景：请求 A 发出时带 old，飞行期间并发请求已完成刷新（currentAccess=new），
    // A 收到 401 后应复用 new 重发而不是再刷一次（旧 refreshToken 已被后端旋转消费）
    adapter.responder = (options) async {
      expect(options.path, '/api/note/list');
      if (options.headers['Authorization'] == 'Bearer old') {
        // 收到 401 前模拟"其他请求"已完成刷新
        currentAccess = 'new';
        return expired401();
      }
      return jsonBody({'code': 200, 'message': 'ok'}, 200);
    };

    final res = await HttpClient.instance.get('/api/note/list');

    expect(res.code, 200);
    expect(refreshCalls, 0, reason: 'token 已换新时应复用，不得再次刷新（防重放）');
  });

  test('ACCOUNT_LOCKED 的 401 data 也可从 plain body 提取', () async {
    adapter.responder = (options) async => jsonBody({
          'code': 401,
          'err': AuthErrorCodes.accountLocked,
          'message': '账号已被锁定，请 2 分钟后再试',
          'data': {'minutes': 2},
        }, 401);

    final res = await HttpClient.instance.get('/api/note/list');

    expect(res.err, AuthErrorCodes.accountLocked);
    expect(res.message, contains('2 分钟'));
    expect(refreshCalls, 0);
    expect(logoutErrs, [AuthErrorCodes.accountLocked]);
  });
}

/// 脚本化假 Adapter：记录所有请求，按 responder 应答
class ScriptedAdapter implements HttpClientAdapter {
  late Future<ResponseBody> Function(RequestOptions options) responder;

  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future? cancelFuture,
  ) async {
    requests.add(options);
    return responder(options);
  }

  @override
  void close({bool force = false}) {}
}
