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

  test('init: 双 token 凭证齐全 → 直接 refresh 换新并恢复登录（不走 validate）', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('access_token', 'expiredAcc');
    await prefs.setString('refresh_token', 'oldRef');
    await prefs.setString('session_id', 'ses1');
    await prefs.setString('user_info', jsonEncode(userInfo));

    adapter.responder = (options) async {
      expect(
        options.path,
        '/api/auth/user/refresh',
        reason: '凭证齐全时 init 只应调 refresh，不得再调 validate',
      );
      expect(options.data['refreshToken'], 'oldRef');
      expect(options.data['sessionId'], 'ses1');
      expect(options.data['account'], 'tester');
      expect(options.data['userId'], 7);
      return jsonBody({
        'code': 200,
        'message': '刷新成功',
        'data': {'accessToken': 'newAcc', 'refreshToken': 'newRef'},
      }, 200);
    };

    final store = UserStore();
    await store.init();

    expect(store.isLoggedIn, isTrue);
    expect(store.accessToken, 'newAcc');
    expect(store.refreshToken, 'newRef');
    // 换新后的双 token 已落盘
    expect(prefs.getString('access_token'), 'newAcc');
    expect(prefs.getString('refresh_token'), 'newRef');
  });

  test('init: 旧版仅 access_token 残留 → validate 兼容恢复', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('access_token', 'validAcc');

    adapter.responder = (options) async {
      expect(options.path, '/api/auth/user/token/validate');
      expect(options.uri.queryParameters['token'], 'validAcc');
      return jsonBody({'code': 200, 'message': 'ok', 'data': userInfo}, 200);
    };

    final store = UserStore();
    await store.init();

    expect(store.isLoggedIn, isTrue);
    expect(store.user?.account, 'tester');
  });

  test('init: refresh 失效（REFRESH_TOKEN_INVALID）→ 清凭证保持未登录', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('access_token', 'expiredAcc');
    await prefs.setString('refresh_token', 'deadRef');
    await prefs.setString('session_id', 'ses1');
    await prefs.setString('user_info', jsonEncode(userInfo));

    adapter.responder = (options) async {
      expect(options.path, '/api/auth/user/refresh');
      return jsonBody({
        'code': 401,
        'err': AuthErrorCodes.refreshTokenInvalid,
        'message': '登录已过期，请重新登录',
      }, 401);
    };

    final store = UserStore();
    await store.init();

    expect(store.isLoggedIn, isFalse);
    expect(store.accessToken, isNull);
    expect(prefs.getString('access_token'), isNull);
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
