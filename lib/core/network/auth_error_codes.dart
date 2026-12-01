/// 认证错误码常量 — 与后端 `auth-common` 的 `AuthError` 枚举一一对应。
///
/// 后端在 401 响应中经 `Result.err` 字段下发枚举名（如 "EXPIRED_NEED_REFRESH"），
/// 前端**按 err 值分流处理，不得解析 message 文案**（message 仅用于直接展示）。
///
/// 两侧均禁止书写裸字符串字面量，引用处一律使用本文件的常量。
/// 后端枚举增删时需同步维护此处。
abstract final class AuthErrorCodes {
  /// 未携带凭证或凭证缺失（缺 Authorization 头 / 非 Bearer 前缀 / 关键参数为空）
  static const String unauthorized = 'UNAUTHORIZED'; // 要求重新登录

  /// AccessToken 解析失败（token 为空或其他非法情况）
  static const String tokenError = 'TOKEN_ERROR'; // 要求重新登录

  /// AccessToken 已过期，客户端应改走 RefreshToken 刷新
  static const String expiredNeedRefresh = 'EXPIRED_NEED_REFRESH'; // 无感自动刷新

  /// AccessToken 格式不合法（MalformedJwtException）
  static const String invalidToken = 'INVALID_TOKEN'; // 要求重新登录

  /// 会话已被登出或长会话超时（Redis 会话 ZSET 中不存在）
  static const String tokenInvalidated = 'TOKEN_INVALIDATED'; // 要求重新登录

  /// 账号被锁定（登录失败次数达上限），data 携带 minutes：剩余锁定分钟，-1 为永久锁定
  static const String accountLocked = 'ACCOUNT_LOCKED'; // 要求重新登录

  /// RefreshToken 在 Redis 中不存在（已过期或从未签发），只能重新登录
  static const String refreshTokenInvalid = 'REFRESH_TOKEN_INVALID'; // 要求重新登录

  /// RefreshToken 重放（已被使用过），对应会话已被服务端销毁，必须重新登录
  static const String refreshTokenReplayed = 'REFRESH_TOKEN_REPLAYED'; // 要求重新登录

  /// 凭证合法但用户已不存在（如被删除）
  static const String userNotFound = 'USER_NOT_FOUND'; // 要求重新登录

  /// 鉴权兜底失败（Redis 不可用、验签异常等未归类错误）
  static const String authFailed = 'AUTH_FAILED'; // 要求重新登录

  /// 收到 401 时是否应走 RefreshToken 无感刷新（仅过期一种情况）
  static bool shouldRefresh(String? err) => err == expiredNeedRefresh;

  /// 收到 401 时是否应踢回登录页（除"过期可刷新"外的全部情况）
  static bool shouldRelogin(String? err) => !shouldRefresh(err);
}
