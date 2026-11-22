import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:note_for_android/core/network/auth_error_codes.dart';
import 'package:note_for_android/core/network/http_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 用户信息模型
class UserInfo {
  final int id;
  final String account;
  final String gender;
  final String nickname;
  final String? avatar;
  final String? phoneNumber;
  final String? email;

  const UserInfo({
    required this.id,
    required this.account,
    required this.gender,
    required this.nickname,
    this.avatar,
    this.phoneNumber,
    this.email,
  });

  factory UserInfo.fromJson(Map<String, dynamic> json) {
    return UserInfo(
      id: (json['id'] as num?)?.toInt() ?? 0,
      account: json['account'] as String? ?? '',
      gender: json['gender'] as String? ?? '',
      nickname: json['nickname'] as String? ?? 'default_nickname',
      avatar: json['avatar'] as String?,
      phoneNumber: json['phoneNumber'] as String?,
      email: json['email'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'account': account,
        'gender': gender,
        'nickname': nickname,
        'avatar': avatar,
        'phoneNumber': phoneNumber,
        'email': email,
      };
}

/// 全局用户状态管理
/// 用 `context.read<UserStore>()` 读取，`context.watch<UserStore>()` 监听变化
///
/// 双 Token 鉴权（对齐后端 auth-module doubleToken 方案）：
/// - [login] 时保存 accessToken / refreshToken / sessionId 三件套到本地；
/// - 业务请求由 HttpClient 自动携带 Bearer accessToken；
/// - accessToken 过期（401 + EXPIRED_NEED_REFRESH）时经 [refreshAccessToken]
///   用 refreshToken 无感换新，两个 token 均会旋转，需一并覆盖保存；
/// - refresh 失效（过期/重放）时凭证不可恢复，强制登出回登录页。
class UserStore extends ChangeNotifier {
  static const _aTokenKey = 'access_token';
  static const _refreshTokenKey = 'refresh_token';
  static const _sessionIdKey = 'session_id';
  static const _userInfoKey = 'user_info';

  /// 全局引用，供 HttpClient 的 TokenProvider 静态调用
  static UserStore? _instance;
  static String? provideToken() => _instance?._accessToken;

  // ---- 状态 ----
  UserInfo? _user;
  String? _accessToken;
  String? _refreshToken;
  String? _sessionId;
  bool _isLoggedIn = false;
  bool _initialized = false;

  UserStore() {
    _instance = this;
  }

  // ---- Getter ----
  UserInfo? get user => _user;
  String? get accessToken => _accessToken;
  String? get refreshToken => _refreshToken;
  String? get sessionId => _sessionId;
  String? get token => _accessToken; // 兼容旧名
  bool get isLoggedIn => _isLoggedIn;
  bool get initialized => _initialized;

  /// 启动时调用：从本地恢复凭证，刷新后恢复登录状态
  ///
  /// 双 token 凭证齐全时**直接走 refresh 恢复**（不走 validate）：
  /// - refresh 是网关白名单接口，不会被 Bearer 校验拦截，也不会与
  ///   HttpClient 的 401 自动刷新重发机制叠加成双重刷新；
  /// - 成功即拿到新鲜 accessToken，避免恢复后首个业务请求立刻触发刷新；
  /// - 失败（REFRESH_TOKEN_INVALID/REPLAYED）则清凭证回登录页。
  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    _accessToken = prefs.getString(_aTokenKey);
    _refreshToken = prefs.getString(_refreshTokenKey);
    _sessionId = prefs.getString(_sessionIdKey);
    _user = _restoreUserInfo(prefs.getString(_userInfoKey));

    if (_refreshToken != null && _sessionId != null && _user != null) {
      // 双 token 凭证齐全 → refresh 换新并恢复登录
      final newToken = await refreshAccessToken();
      if (newToken != null) {
        _isLoggedIn = true;
        debugPrint('[UserStore] init() — 通过 refreshToken 恢复登录');
      }
    } else if (_accessToken != null) {
      // 旧版单 token 残留（无 refreshToken/sessionId）→ validate 兼容恢复
      await _validateAccessToken();
    }
    _initialized = true;
    debugPrint('[UserStore] init() — isLoggedIn=$_isLoggedIn');
    notifyListeners();
  }

  /// 旧版单 token 凭证的兼容恢复路径（仅当本地无 refreshToken 时使用）
  Future<void> _validateAccessToken() async {
    final response = await HttpClient.instance.get<Map<String, dynamic>>(
      '/api/auth/user/token/validate',
      queryParameters: {'token': _accessToken},
    );
    if (response.code == 200 && response.data != null) {
      _user = UserInfo.fromJson(response.data!);
      _isLoggedIn = true;
      await _persistCredentials();
      debugPrint('[UserStore] init() — token 验证通过');
    } else if (response.code == 401) {
      // 无 refreshToken 兜底，401 即不可恢复
      debugPrint('[UserStore] init() — token 失效: ${response.err}');
      await _clearCredentials();
    } else {
      // 网络异常等：保留凭证（下次启动再验），本次按未登录处理
      debugPrint('[UserStore] init() — 验证 token 失败: ${response.message}');
    }
  }

  // ---- 登录 ----
  Future<void> login({
    required UserInfo user,
    required String accessToken,
    required String refreshToken,
    required String sessionId,
  }) async {
    _user = user;
    _accessToken = accessToken;
    _refreshToken = refreshToken;
    _sessionId = sessionId;
    _isLoggedIn = true;

    await _persistCredentials();
    debugPrint('[UserStore] login() — 双 token + sessionId 已保存到本地');
    notifyListeners();
  }

  // ---- 登出 ----
  /// 主动登出：先调后端销毁会话（尽力而为），再清本地凭证
  Future<void> logout() async {
    try {
      await HttpClient.instance.post('/api/auth/user/logout');
    } catch (e) {
      // 后端登出失败不阻断本地登出（本地凭证清除后 access 自然失效于过期）
      debugPrint('[UserStore] logout() — 后端登出请求失败: $e');
    }
    await _clearCredentials();
    debugPrint('[UserStore] logout() — 本地凭证已清除');
    notifyListeners();
  }

  // ---- 刷新 / 强制登出（供 HttpClient 静态回调） ----

  /// 调用后端 refresh 接口换新双 token。
  /// 成功：更新内存并持久化，返回新 accessToken；
  /// 失败：refresh 已失效（401）则清凭证返回 null，网络异常则保留凭证返回 null。
  static Future<String?> refreshAccessToken() =>
      _instance?._doRefresh() ?? Future<String?>.value(null);

  /// HttpClient 侧刷新失败 / 收到不可恢复 401 时回调，强制登出回登录页
  static void forceLogout([String? err]) => _instance?._forcedLogout(err);

  Future<String?> _doRefresh() async {
    if (_refreshToken == null || _sessionId == null || _user == null) {
      return null;
    }
    final response = await HttpClient.instance.post<Map<String, dynamic>>(
      '/api/auth/user/refresh',
      data: {
        'userId': _user!.id,
        'sessionId': _sessionId,
        'account': _user!.account,
        'refreshToken': _refreshToken,
      },
    );
    if (response.code == 200 && response.data != null) {
      _accessToken = response.data!['accessToken'] as String?;
      _refreshToken = response.data!['refreshToken'] as String?;
      await _persistCredentials();
      debugPrint('[UserStore] refresh() — 双 token 已换新');
      return _accessToken;
    }
    debugPrint(
      '[UserStore] refresh() — 失败: code=${response.code} err=${response.err}',
    );
    if (response.code == 401) {
      // REFRESH_TOKEN_INVALID / REFRESH_TOKEN_REPLAYED：凭证不可恢复
      await _clearCredentials();
      notifyListeners();
    }
    // 网络异常等暂态失败：保留凭证，本次请求按失败处理
    return null;
  }

  Future<void> _forcedLogout(String? err) async {
    debugPrint('[UserStore] 强制登出: err=$err');
    await _clearCredentials();
    notifyListeners();
  }

  // ---- 更新用户信息（不改登录状态） ----
  void updateUser(UserInfo user) {
    _user = user;
    notifyListeners();
  }

  // ---- 凭证持久化 ----

  Future<void> _persistCredentials() async {
    final prefs = await SharedPreferences.getInstance();
    await _put(prefs, _aTokenKey, _accessToken);
    await _put(prefs, _refreshTokenKey, _refreshToken);
    await _put(prefs, _sessionIdKey, _sessionId);
    if (_user != null) {
      await prefs.setString(_userInfoKey, jsonEncode(_user!.toJson()));
    }
  }

  /// 非空写入、空值移除，避免残留空字符串被误判为有效凭证
  static Future<void> _put(
    SharedPreferences prefs,
    String key,
    String? value,
  ) async {
    if (value != null && value.isNotEmpty) {
      await prefs.setString(key, value);
    } else {
      await prefs.remove(key);
    }
  }

  Future<void> _clearCredentials() async {
    _user = null;
    _accessToken = null;
    _refreshToken = null;
    _sessionId = null;
    _isLoggedIn = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_aTokenKey);
    await prefs.remove(_refreshTokenKey);
    await prefs.remove(_sessionIdKey);
    await prefs.remove(_userInfoKey);
  }

  UserInfo? _restoreUserInfo(String? json) {
    if (json == null || json.isEmpty) return null;
    try {
      return UserInfo.fromJson(jsonDecode(json) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }
}
