import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:note_for_android/core/network/auth_error_codes.dart';
import 'package:note_for_android/core/network/http_client.dart';
import 'package:note_for_android/core/store/user_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// UserStore 双 token 三件套测试（009-flutter-double-token）
///
/// 用脚本化假 Adapter 模拟后端，覆盖：
/// - login 三件套 + userInfo 持久化
/// - init 由本地凭证恢复登录态（validate 通过）
/// - init 时 access 过期 → 自动走 refresh 恢复（双 token 换新并落盘）
/// - init 时 refresh 也失效 → 清凭证保持未登录
/// - logout 调后端销毁会话并清空本地
void main() {
  late ScriptedAdapter adapter;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    adapter = ScriptedAdapter();
    HttpClient.init(
      baseUrl: 'http://test',
      tokenProvider: TokenProvider(
        getToken: UserStore.provideToken,
        refreshToken: UserStore.refreshAccessToken,
        onForcedLogout: UserStore.forceLogout,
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

  const userInfo = {
    'id': 7,
    'account': 'tester',
    'nickname': '测试用户',
    'gender': '',
  };

  test('login 保存三件套 + userInfo 到本地，provideToken 返回 accessToken', () async {
    final store = UserStore();
    await store.login(
      user: UserInfo.fromJson(userInfo),
      accessToken: 'acc1',
      refreshToken: 'ref1',
      sessionId: 'ses1',
    );

    expect(store.isLoggedIn, isTrue);
    expect(UserStore.provideToken(), 'acc1');
    expect(store.refreshToken, 'ref1');
    expect(store.sessionId, 'ses1');
    expect(store.user?.id, 7);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('access_token'), 'acc1');
    expect(prefs.getString('refresh_token'), 'ref1');
    expect(prefs.getString('session_id'), 'ses1');
    expect(jsonDecode(prefs.getString('user_info')!)['account'], 'tester');
  });

  test('init: 三件套+userInfo 齐全 → 发一次 Bearer 验证请求（token/validate），通过即恢复登录', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('access_token', 'validAcc');
    await prefs.setString('refresh_token', 'ref1');
    await prefs.setString('session_id', 'ses1');
    await prefs.setString('user_info', jsonEncode(userInfo));

    adapter.responder = (options) async {
      expect(options.path, '/api/auth/user/token/validate');
      expect(options.uri.queryParameters.containsKey('token'), isFalse,
          reason: 'validate 已 Bearer 化，凭证在头不在 query');
      expect(
        options.headers['Authorization'],
        'Bearer validAcc',
        reason: '验证请求必须是 Bearer 鉴权式，与拦截器重发机制兼容',
      );
      const freshInfo = {
        'id': 7,
        'account': 'tester',
        'nickname': '服务端最新昵称',
        'gender': '',
      };
      return jsonBody({'code': 200, 'data': freshInfo}, 200);
    };

    final store = UserStore();
    await store.init();

    expect(store.isLoggedIn, isTrue);
    expect(store.user?.nickname, '服务端最新昵称', reason: '验证顺带更新本地 userInfo');
    expect(jsonDecode(prefs.getString('user_info')!)['nickname'], '服务端最新昵称');
  });

  test('init: access 已过期 → 拦截器无感刷新重发验证请求 → 恢复登录（init 不感知刷新）', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('access_token', 'expiredAcc');
    await prefs.setString('refresh_token', 'oldRef');
    await prefs.setString('session_id', 'ses1');
    await prefs.setString('user_info', jsonEncode(userInfo));

    adapter.responder = (options) async {
      switch (options.path) {
        case '/api/auth/user/token/validate':
          if (options.headers['Authorization'] == 'Bearer expiredAcc') {
            return jsonBody({
              'code': 401,
              'err': AuthErrorCodes.expiredNeedRefresh,
            }, 401);
          }
          // 重发带新 Bearer → 成功
          return jsonBody({'code': 200, 'data': userInfo}, 200);
        case '/api/auth/user/refresh':
          expect(options.data['refreshToken'], 'oldRef');
          expect(options.data['sessionId'], 'ses1');
          return jsonBody({
            'code': 200,
            'data': {'accessToken': 'newAcc', 'refreshToken': 'newRef'},
          }, 200);
        default:
          fail('unexpected path: ${options.path}');
      }
    };

    final store = UserStore();
    await store.init();

    expect(store.isLoggedIn, isTrue);
    expect(store.accessToken, 'newAcc', reason: '拦截器刷新后的双 token 已落盘');
    expect(store.refreshToken, 'newRef');
    expect(prefs.getString('access_token'), 'newAcc');
  });

  test('init: refresh 也失效（401）→ UserStore 内部强制登出，init 保持未登录', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('access_token', 'expiredAcc');
    await prefs.setString('refresh_token', 'deadRef');
    await prefs.setString('session_id', 'ses1');
    await prefs.setString('user_info', jsonEncode(userInfo));

    adapter.responder = (options) async {
      switch (options.path) {
        case '/api/auth/user/token/validate':
          return jsonBody({
            'code': 401,
            'err': AuthErrorCodes.expiredNeedRefresh,
          }, 401);
        case '/api/auth/user/refresh':
          return jsonBody({
            'code': 401,
            'err': AuthErrorCodes.refreshTokenInvalid,
          }, 401);
        default:
          fail('unexpected path: ${options.path}');
      }
    };

    final store = UserStore();
    await store.init();

    expect(store.isLoggedIn, isFalse);
    expect(store.accessToken, isNull);
    expect(prefs.getString('access_token'), isNull);
    expect(prefs.getString('refresh_token'), isNull);
  });

  test('init: access 过期 + refresh 暂态失败（网络抖动）→ 保留凭证信任本地，不误踢登录', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('access_token', 'expiredAcc');
    await prefs.setString('refresh_token', 'stillValidRef');
    await prefs.setString('session_id', 'ses1');
    await prefs.setString('user_info', jsonEncode(userInfo));

    adapter.responder = (options) async {
      switch (options.path) {
        case '/api/auth/user/token/validate':
          return jsonBody({
            'code': 401,
            'err': AuthErrorCodes.expiredNeedRefresh,
          }, 401);
        case '/api/auth/user/refresh':
          // 网络抖动：网关 503（非 401，refresh 未被判定失效）
          return ResponseBody.fromString('gateway timeout', 504);
        default:
          fail('unexpected path: ${options.path}');
      }
    };

    final store = UserStore();
    await store.init();

    expect(store.isLoggedIn, isTrue, reason: 'refresh 仍有效，暂态失败不得清凭证');
    expect(store.accessToken, 'expiredAcc');
    expect(prefs.getString('refresh_token'), 'stillValidRef');
  });

  test('init: 验证请求网络异常（暂态）→ 信任本地凭证先进首页，不丢登录态', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('access_token', 'validAcc');
    await prefs.setString('refresh_token', 'ref1');
    await prefs.setString('session_id', 'ses1');
    await prefs.setString('user_info', jsonEncode(userInfo));

    adapter.responder = (options) async => ResponseBody.fromString(
          '服务不可达',
          503,
          headers: {
            Headers.contentTypeHeader: ['text/plain'],
          },
        );

    final store = UserStore();
    await store.init();

    expect(store.isLoggedIn, isTrue, reason: '断网/服务不可用不应把用户踢回登录页');
    expect(store.accessToken, 'validAcc');
  });

  test('init: 凭证不齐（旧版仅 access_token 残留）→ 清理凭证保持未登录', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('access_token', 'legacyAcc');

    final store = UserStore();
    await store.init();

    expect(store.isLoggedIn, isFalse);
    expect(store.accessToken, isNull);
    expect(prefs.getString('access_token'), isNull);
  });

  test('logout: 调后端销毁会话并清空本地全部凭证', () async {
    final store = UserStore();
    await store.login(
      user: UserInfo.fromJson(userInfo),
      accessToken: 'acc1',
      refreshToken: 'ref1',
      sessionId: 'ses1',
    );

    var logoutCalled = false;
    adapter.responder = (options) async {
      if (options.path == '/api/auth/user/logout') {
        logoutCalled = true;
        expect(
          options.headers['Authorization'],
          'Bearer acc1',
          reason: 'logout 需携带 accessToken',
        );
        return jsonBody({'code': 200, 'message': 'ok'}, 200);
      }
      fail('unexpected path: ${options.path}');
    };

    await store.logout();

    expect(logoutCalled, isTrue);
    expect(store.isLoggedIn, isFalse);
    expect(store.accessToken, isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('access_token'), isNull);
    expect(prefs.getString('refresh_token'), isNull);
    expect(prefs.getString('session_id'), isNull);
    expect(prefs.getString('user_info'), isNull);
  });
}

/// 脚本化假 Adapter：记录所有请求，按 responder 应答
class ScriptedAdapter implements HttpClientAdapter {
  late Future<ResponseBody> Function(RequestOptions options) responder;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<dynamic>? requestStream,
    Future? cancelFuture,
  ) async {
    return responder(options);
  }

  @override
  void close({bool force = false}) {}
}
