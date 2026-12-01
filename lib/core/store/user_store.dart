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

  /// 启动时调用：从本地恢复凭证，并发起**一次验证请求**确认登录态。
  ///
  /// 验证接口 `GET /api/auth/user/token/validate`（后端 009配套 起 Bearer
  /// 鉴权式并移出网关白名单）：凭证放 Authorization 头由拦截器注入，
  /// access 过期时网关 401 → 拦截器无感刷新并重发（新 Bearer 头）→ 通过，
  /// init 全程不感知刷新；refresh 也失效时拦截器回调 [forceLogout] 清凭证，
  /// 本方法兜底兜住 401。网络异常等暂态失败则信任本地凭证先进首页
  /// （断网不丢登录态）。
  ///
  /// 刷新逻辑唯一入口在 HttpClient 拦截器，本类不做任何主动刷新。
  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    _accessToken = prefs.getString(_aTokenKey);
    _refreshToken = prefs.getString(_refreshTokenKey);
    _sessionId = prefs.getString(_sessionIdKey);
    _user = _restoreUserInfo(prefs.getString(_userInfoKey));

    if (_accessToken != null &&
        _refreshToken != null &&
        _sessionId != null &&
        _user != null) {
      await _verifySession();
    } else {
      // 凭证不齐（旧版单 token 残留 / 数据损坏）：旧 token 已无服务端
      // 会话可校验，无法恢复，清掉残留回登录页
      await _clearCredentials();
    }
    _initialized = true;
    debugPrint('[UserStore] init() — isLoggedIn=$_isLoggedIn');
    notifyListeners();
  }

  /// 会话验证：调 Bearer 鉴权式的 token 校验接口
  Future<void> _verifySession() async {
    final response = await HttpClient.instance.get<Map<String, dynamic>>(
      '/api/auth/user/token/validate',
    );
    if (response.code == 200 && response.data != null) {
      // 凭证有效（含经拦截器无感刷新后续期成功）；顺带刷新本地 userInfo
      _user = UserInfo.fromJson(response.data!);
      _isLoggedIn = true;
      await _persistCredentials();
      debugPrint('[UserStore] init() — 会话验证通过');
      return;
    }
    if (response.code == 401 &&
        _accessToken != null &&
        AuthErrorCodes.shouldRelogin(response.err)) {
      // 不可恢复 401（会话失效/账号锁定等）且凭证未被刷新链路清理 → 清掉
      debugPrint('[UserStore] init() — 会话失效: ${response.err}');
      await _clearCredentials();
      return;
    }
    // 其余均为暂态：401+expired（刷新链路网络抖动，凭证仍有效）、
    // 网络异常等 → 信任本地凭证先进首页（断网不丢登录态）；
    // 凭证已被 [_forcedLogout] 清空则保持未登录
    _isLoggedIn = _accessToken != null &&
        _refreshToken != null &&
        _sessionId != null &&
        _user != null;
    debugPrint(
      '[UserStore] init() — 验证暂态失败(${response.code} ${response.err})，'
      'isLoggedIn=$_isLoggedIn',
    );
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

  /// 调用后端 refresh 接口换新双 token（仅被拦截器经静态入口调用）。
  /// 成功：更新内存并持久化，返回新 accessToken；
  /// refresh 确认失效（401）：调 [_forcedLogout] 清凭证回登录页，返回 null；
  /// 暂态失败（网络异常等）：保留凭证仅返回 null，不踢登录（拦截器对
  /// null 仅透传原请求错误，登录态不动，下次请求再试）。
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
      // refresh 确认失效（REFRESH_TOKEN_INVALID / REPLAYED）：凭证不可恢复
      await _forcedLogout(response.err);
    }
    // 其余（网络异常等暂态失败）：保留凭证，本次按失败处理
    return null;
  }

  /// 强制登出：清凭证并通知 UI 回登录页。
  /// 触发方：①拦截器收到不可恢复 401（会话失效/账号锁定等）；
  /// ②refresh 确认失效（[_doRefresh] 内 401 分支）。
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
