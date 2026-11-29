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

  test('init: 三件套+userInfo 齐全 → 直接恢复登录态，不发任何网络请求', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('access_token', 'expiredAcc'); // 即使 access 已过期
    await prefs.setString('refresh_token', 'oldRef');
    await prefs.setString('session_id', 'ses1');
    await prefs.setString('user_info', jsonEncode(userInfo));

    var requestCount = 0;
    adapter.responder = (options) async {
      requestCount++;
      fail('init 不得发起任何网络请求，实际请求了: ${options.path}');
    };

    final store = UserStore();
    await store.init();

    expect(store.isLoggedIn, isTrue);
    expect(store.accessToken, 'expiredAcc');
    expect(store.refreshToken, 'oldRef');
    expect(store.user?.account, 'tester');
    expect(requestCount, 0);
    // access 过期与否交由首个业务请求经拦截器无感刷新兜底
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

  test('init 恢复登录后，业务请求 401 过期 → 拦截器刷新换新；refresh 再失效 → 强制登出', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('access_token', 'expiredAcc');
    await prefs.setString('refresh_token', 'oldRef');
    await prefs.setString('session_id', 'ses1');
    await prefs.setString('user_info', jsonEncode(userInfo));

    // refresh 第一次成功（换新双 token），第二次失效（模拟会话被服务端销毁）
    var refreshCount = 0;
    adapter.responder = (options) async {
      switch (options.path) {
        case '/api/note/list':
          return jsonBody({
            'code': 401,
            'err': AuthErrorCodes.expiredNeedRefresh,
          }, 401);
        case '/api/auth/user/refresh':
          refreshCount++;
          if (refreshCount == 1) {
            expect(options.data['refreshToken'], 'oldRef');
            return jsonBody({
              'code': 200,
              'data': {'accessToken': 'acc2', 'refreshToken': 'ref2'},
            }, 200);
          }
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
    expect(store.isLoggedIn, isTrue); // init 不发请求，直接恢复

    // 第一个业务请求：401 过期 → 拦截器刷新成功 → 重发又 401（responder 恒 401）
    // → 重试上限不再刷新 → 按失败返回
    final res = await HttpClient.instance.get('/api/note/list');
    expect(res.isSuccess, isFalse);
    expect(refreshCount, 1);
    expect(store.accessToken, 'acc2'); // 双 token 已换新并落盘
    expect(prefs.getString('access_token'), 'acc2');

    // 第二个业务请求：再次 401 → 刷新失败（REFRESH_TOKEN_INVALID）
    // → forceLogout 清凭证回未登录
    final res2 = await HttpClient.instance.get('/api/note/list');
    expect(res2.isSuccess, isFalse);
    expect(refreshCount, 2);
    expect(store.isLoggedIn, isFalse, reason: 'refresh 失效必须强制登出');
    expect(store.accessToken, isNull);
    expect(prefs.getString('refresh_token'), isNull);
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
