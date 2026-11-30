// ignore_for_file: avoid_debugPrint

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import 'auth_error_codes.dart';

// ════════════════════════════════════════════════════════════════════════════
//  ApiResponse — 统一的后端响应模型
//  后端无论返回什么格式（标准 JSON 或纯字符串），都包装成这个对象返回给 UI 层
// ════════════════════════════════════════════════════════════════════════════

/// 统一 API 响应模型
///
/// 所有网络请求的返回值都封装成 [ApiResponse]，UI 层统一用 [isSuccess] 判断成功/失败。
///
/// 泛型 [T] 表示 data 字段的实际类型，例如：
///   `ApiResponse<List<Map>>`  → data 是一个 List
///   `ApiResponse<String>`     → data 是一个 String
class ApiResponse<T> {
  /// 业务状态码（通常是后端 JSON 里的 "code" 字段，如 200/400/500）
  final int? code;

  final String? err;

  /// 后端返回的提示消息（通常是后端 JSON 里的 "message" 字段）
  final String? message;

  /// 真正的业务数据，类型由泛型 [T] 决定
  final T? data;

  /// 请求是否成功（true = 成功，false = 失败）
  final bool isSuccess;

  const ApiResponse({
    this.code,
    this.err,
    this.message,
    this.data,
    required this.isSuccess,
  });

  /// 快速创建一个成功响应
  ///
  /// 用法: ApiResponse.success(data)
  factory ApiResponse.success(
    T? data, {
    int? code,
    String? message,
    String? err,
  }) {
    return ApiResponse(
      isSuccess: true,
      data: data,
      code: code,
      message: message,
      err: err,
    );
  }

  /// 快速创建一个失败响应
  ///
  /// 用法: ApiResponse.failure(message: '网络异常')
  factory ApiResponse.failure({
    int? code,
    String? message,
    String? err,
    T? data,
  }) {
    return ApiResponse(
      isSuccess: false,
      data: data,
      code: code,
      message: message ?? '请求失败',
      err: err,
    );
  }

  @override
  String toString() =>
      'ApiResponse(code: $code, message: $message, data: $data, isSuccess: $isSuccess)';
}

/// HTTP 异常类
///
/// 用于表示网络层面的错误（非业务错误），如连接失败、超时等。
/// 目前暂时保留，可扩展用于全局错误处理。
class HttpException implements Exception {
  /// HTTP 状态码（如 404、500）
  final int? statusCode;

  /// 错误描述
  final String message;

  /// 额外的错误数据
  final dynamic data;

  const HttpException({this.statusCode, this.message = '网络异常', this.data});

  @override
  String toString() =>
      'HttpException(statusCode: $statusCode, message: $message)';
}

// ════════════════════════════════════════════════════════════════════════════
//  HttpClient — 统一的 HTTP 请求客户端
//  采用单例模式，整个 App 共享一个 Dio 实例
// ════════════════════════════════════════════════════════════════════════════

/// 统一的 HTTP 请求客户端（单例模式）
///
/// ```
/// // 1. 在 main() 中初始化
/// HttpClient.init(baseUrl: 'https://api.example.com');
///
/// // 2. 在任意地方发起请求
/// final res = await HttpClient.instance.get('/hello');
/// if (res.isSuccess) {
///   debugPrint(res.data);
/// }
/// ```
///
/// 支持功能：
/// - GET / POST / PUT / PATCH / DELETE
/// - 文件上传（带进度）、文件下载（带进度）
/// - 自动注入 Token（需实现 [TokenProvider]）
/// - 超时控制、错误中文提示、请求日志打印
class HttpClient {
  // ──────────────────────────────────────────────
  //  单例部分
  // ──────────────────────────────────────────────

  /// 内部持有的单例对象
  static HttpClient? _instance;

  /// Dio 实例（Dio 是真正发请求的三方库）
  late final Dio _dio;

  /// 私有构造方法 — 外部不能直接 new，只能通过 [init] 或 [instance] 获取
  ///
  /// 初始化时创建 Dio 实例，配置基础选项，并挂载内置拦截器。
  HttpClient._internal({
    String? baseUrl, // 基础地址，如 https://api.example.com
    Duration? connectTimeout, // 连接超时时间
    Duration? receiveTimeout, // 接收超时时间
    Map<String, dynamic>? headers, // 自定义请求头
    List<Interceptor>? interceptors, // 额外的拦截器（可选）
    TokenProvider? tokenProvider, // Token 管理（可选）
  }) {
    // 创建 Dio 实例并配置基础选项
    _dio = Dio(
      BaseOptions(
        baseUrl: baseUrl ?? '',
        connectTimeout: connectTimeout ?? const Duration(seconds: 15),
        receiveTimeout: receiveTimeout ?? const Duration(seconds: 15),
        // 设置返回原始字符串，由 _handleResponse 自行判读是 JSON 还是纯文本
        responseType: ResponseType.plain,
        headers:
            headers ??
            {'Content-Type': 'application/json', 'Accept': 'application/json'},
      ),
    );

    // 挂载内置拦截器（按顺序执行）
    _dio.interceptors.addAll([
      _LogInterceptor(), // ① 日志：打印每次请求和响应
      _TokenInterceptor(tokenProvider, _dio), // ② Token：注入 Bearer + 401 无感刷新重试
      _ErrorInterceptor(), // ③ 错误：统一处理网络异常
      ...?interceptors, // ④ 外部传入的自定义拦截器（如果有）
    ]);
  }

  /// 初始化 HttpClient（只在 App 启动时调用一次）
  ///
  /// 通常放在 main() 里：
  /// ```dart
  /// void main() {
  ///   HttpClient.init(baseUrl: 'https://api.example.com');
  ///   runApp(MyApp());
  /// }
  /// ```
  static void init({
    String? baseUrl,
    Duration? connectTimeout,
    Duration? receiveTimeout,
    Map<String, dynamic>? headers,
    List<Interceptor>? interceptors,
    TokenProvider? tokenProvider,
  }) {
    _instance = HttpClient._internal(
      baseUrl: baseUrl,
      connectTimeout: connectTimeout,
      receiveTimeout: receiveTimeout,
      headers: headers,
      interceptors: interceptors,
      tokenProvider: tokenProvider,
    );
  }

  /// 获取单例
  ///
  /// 如果还没初始化，会自动用默认配置创建一个实例。
  /// 建议先调用 [init] 明确配置 baseUrl。
  ///
  /// ```dart
  /// final res = await HttpClient.instance.get('/api/note/user/info');
  /// ```
  static HttpClient get instance {
    _instance ??= HttpClient._internal();
    return _instance!;
  }

  /// 获取原始 Dio 实例
  ///
  /// 某些特殊场景（如自定义拦截器、直接操作请求等）需要绕开封装方法，
  /// 可以直接访问 Dio 的原生 API。
  Dio get dio => _dio;

  // ──────────────────────────────────────────────
  //  对外提供的 HTTP 方法
  //  GET / POST / PUT / PATCH / DELETE
  // ──────────────────────────────────────────────

  /// GET 请求
  ///
  /// [path]  — 请求路径，如 '/hello'，会拼接到 baseUrl 后面
  /// [queryParameters] — URL 查询参数，如 {'page': 1, 'size': 20}
  /// [cancelToken] — 取消令牌，用于手动取消请求, 如 cancelToken.cancel() 切换页面后取消未完成的请求
  /// [options] — 额外的请求配置，如 headers、contentType 等，会
  /// ```dart
  /// final res = await HttpClient.instance.get<List>('/notes');
  /// ```
  Future<ApiResponse<T>> get<T>(
    String path, {
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
  }) async {
    return _request<T>(
      'GET',
      path,
      queryParameters: queryParameters,
      options: options,
      cancelToken: cancelToken,
    );
  }

  /// POST 请求 — 常用于创建数据
  ///
  /// [data]  — 请求体，可以是 Map、List、FormData 等
  ///
  /// ```dart
  /// final res = await HttpClient.instance.post(
  ///   '/notes',
  ///   data: {'title': '笔记标题', 'content': '内容'},
  /// );
  /// ```
  Future<ApiResponse<T>> post<T>(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
  }) async {
    return _request<T>(
      'POST',
      path,
      data: data,
      queryParameters: queryParameters,
      options: options,
      cancelToken: cancelToken,
    );
  }

  /// PUT 请求 — 常用于完整更新数据
  Future<ApiResponse<T>> put<T>(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
  }) async {
    return _request<T>(
      'PUT',
      path,
      data: data,
      queryParameters: queryParameters,
      options: options,
      cancelToken: cancelToken,
    );
  }

  /// PATCH 请求 — 常用于部分更新数据
  Future<ApiResponse<T>> patch<T>(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
  }) async {
    return _request<T>(
      'PATCH',
      path,
      data: data,
      queryParameters: queryParameters,
      options: options,
      cancelToken: cancelToken,
    );
  }

  /// DELETE 请求 — 删除数据
  Future<ApiResponse<T>> delete<T>(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
  }) async {
    return _request<T>(
      'DELETE',
      path,
      data: data,
      queryParameters: queryParameters,
      options: options,
      cancelToken: cancelToken,
    );
  }

  // ──────────────────────────────────────────────
  //  核心请求处理（私有）
  //  所有对外方法最终都走到这里
  // ──────────────────────────────────────────────

  /// 核心请求方法 — 所有对外 HTTP 方法的最终出口
  ///
  /// 负责：① 合并配置 ② 发起真实请求 ③ 捕获异常并转为 ApiResponse
  Future<ApiResponse<T>> _request<T>(
    String method, // HTTP 方法：GET / POST / PUT / PATCH / DELETE
    String path, {
    dynamic data, // 请求体
    Map<String, dynamic>? queryParameters, // URL 查询参数
    Options? options, // 额外选项（可覆盖默认配置）
    CancelToken? cancelToken, // 取消令牌（用于手动取消请求）
  }) async {
    try {
      // 将外部传来的options的method覆盖为当前请求方法，确保正确发出请求
      final opts = (options ?? Options()).copyWith(method: method);

      // 发起真实请求
      final response = await _dio.request<dynamic>(
        path,
        data: data,
        queryParameters: queryParameters,
        options: opts,
        cancelToken: cancelToken,
      );

      // 成功 → 包装成 ApiResponse
      return _handleResponse<T>(response);
    } on DioException catch (e) {
      // Dio 自身抛出的异常（超时、网络错误、HTTP 错误码等）
      debugPrint('DioException: ${e.type} | ${e.message} | ${e.error}');
      return _handleDioError<T>(e);
    } catch (e) {
      // 其他未知异常（如 JSON 解析失败、空指针等）
      return ApiResponse.failure(message: '未知错误: $e');
    }
  }

  /// 处理成功响应 — 将 Dio 的 Response 转为 ApiResponse
  ///
  /// 由于设置了 responseType=ResponseType.plain，
  /// 返回的 data 是原始字符串，这里自动判断是 JSON 还是纯文本：
  ///   - 如果是 JSON → 提取 code / message / data 字段
  ///   - 如果是纯文本 → 直接放进 data 字段
  ApiResponse<T> _handleResponse<T>(Response<dynamic> response) {
    var data = response.data;
    debugPrint('原始响应数据: $data');

    // 尝试将原始字符串解析为 JSON
    if (data is String && data.trim().isNotEmpty) {
      try {
        data = json.decode(data);
      } catch (_) {
        // 解析失败说明不是 JSON，保留原始字符串
      }
    }

    if (data is Map<String, dynamic>) {
      // 标准 JSON 响应体：{ "code": 200, "message": "ok", "data": ... }
      return ApiResponse<T>(
        isSuccess: true,
        err: data['err'] as String?,
        code: data['code'] as int? ?? response.statusCode,
        message: data['message'] as String?,
        data: data['data'] as T?,
      );
    }
    // 非标准响应（纯文本或其他格式）→ 直接返回原始数据
    return ApiResponse<T>.success(data as T?);
  }

  /// 处理 Dio 异常 — 将 DioException 转为 ApiResponse
  ///
  /// 根据 Dio 的错误类型（超时、网络错误、HTTP 错误码等），
  /// 返回对应的中文提示消息，让 UI 层可以直接展示。
  ApiResponse<T> _handleDioError<T>(DioException e) {
    String message;
    int? statusCode;
    String? errCode;
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
        message = '连接超时'; // 客户端发出请求后，规定时间内没连上服务器
      case DioExceptionType.sendTimeout:
        message = '发送超时'; // 发送数据超时
      case DioExceptionType.receiveTimeout:
        message = '接收超时'; // 接收服务器响应超时
      case DioExceptionType.badResponse:
        // 服务器返回了 HTTP 错误码（4xx / 5xx）
        statusCode = e.response?.statusCode;
        final bodyMap = _decodeBodyMap(e.response?.data);
        if (bodyMap != null) {
          // 如果后端返回了 JSON 错误体，优先取其中的 message 字段
          message =
              bodyMap['message'] as String? ?? _httpStatusMessage(statusCode);
          errCode = bodyMap['err'] as String? ?? '';
        } else {
          message = _httpStatusMessage(statusCode);
          errCode = '';
        }
      case DioExceptionType.cancel:
        message = '请求已取消'; // 主动调用了 cancelToken.cancel()
      case DioExceptionType.connectionError:
        message = '网络连接失败，请检查网络'; // DNS 解析失败、无法连接等
      case DioExceptionType.badCertificate:
        message = '证书验证失败'; // HTTPS 证书校验不通过
      default:
        message = '网络异常'; // 兜底：未知错误类型
    }

    return ApiResponse<T>.failure(
      code: statusCode,
      message: message,
      err: errCode,
    );
  }

  /// 解析响应体为 Map：兼容 plain（字符串 JSON）与普通（Map）两种形态
  ///
  /// 本客户端 responseType=plain，错误响应的 body 是原始 JSON 字符串，
  /// 需先 decode 才能取出 err / message 字段。
  static Map<String, dynamic>? _decodeBodyMap(dynamic body) {
    if (body is Map<String, dynamic>) return body;
    if (body is String && body.trim().isNotEmpty) {
      try {
        final decoded = json.decode(body);
        if (decoded is Map<String, dynamic>) return decoded;
      } catch (_) {
        // 非 JSON 文本，忽略
      }
    }
    return null;
  }

  /// HTTP 状态码 → 中文说明
  ///
  /// 当服务器返回 4xx/5xx 但没有给 message 字段时，用这个映射生成提示。
  String _httpStatusMessage(int? statusCode) {
    switch (statusCode) {
      case 400:
        return '请求参数错误';
      case 401:
        return '未授权，请重新登录';
      case 403:
        return '拒绝访问';
      case 404:
        return '请求的资源不存在';
      case 405:
        return '请求方法不允许';
      case 408:
        return '请求超时';
      case 500:
        return '服务器内部错误';
      case 502:
        return '网关错误';
      case 503:
        return '服务不可用';
      case 504:
        return '网关超时';
      default:
        return '请求失败 ($statusCode)';
    }
  }

  // ──────────────────────────────────────────────
  //  文件上传 / 下载
  // ──────────────────────────────────────────────

  /// 下载文件到本地
  ///
  /// [url]       — 文件下载地址（完整 URL）
  /// [savePath]  — 保存到本地的路径，如 '/storage/emulated/0/Download/a.jpg'
  /// [onReceiveProgress] — 下载进度回调，(已接收, 总大小)
  ///
  /// ```dart
  /// final res = await HttpClient.instance.download(
  ///   'https://example.com/file.zip',
  ///   '/data/user/0/.../file.zip',
  ///   onReceiveProgress: (received, total) {
  ///     debugPrint('${received / total * 100}%');
  ///   },
  /// );
  /// ```
  Future<ApiResponse<String>> download(
    String url,
    String savePath, {
    Map<String, dynamic>? queryParameters,
    CancelToken? cancelToken,
    void Function(int received, int total)? onReceiveProgress,
  }) async {
    try {
      final response = await _dio.download(
        url,
        savePath,
        queryParameters: queryParameters,
        cancelToken: cancelToken,
        onReceiveProgress: onReceiveProgress,
      );
      return ApiResponse<String>.success(savePath, code: response.statusCode);
    } on DioException catch (e) {
      return _handleDioError<String>(e);
    } catch (e) {
      return ApiResponse.failure(message: '下载失败: $e');
    }
  }

  /// 上传文件（以 FormData 格式）
  ///
  /// [path]     — 上传接口路径，如 '/upload'
  /// [formData] — 要上传的文件数据，用 Dio 的 FormData 构造
  /// [onSendProgress] — 上传进度回调
  ///
  /// ```dart
  /// final formData = FormData.fromMap({
  ///   'file': await MultipartFile.fromFile('/path/to/image.jpg'),
  /// });
  /// final res = await HttpClient.instance.upload(
  ///   '/upload',
  ///   formData: formData,
  ///   onSendProgress: (sent, total) => debugPrint('$sent / $total'),
  /// );
  /// ```
  Future<ApiResponse<T>> upload<T>(
    String path, {
    required FormData formData,
    Map<String, dynamic>? queryParameters,
    CancelToken? cancelToken,
    void Function(int sent, int total)? onSendProgress,
  }) async {
    return _request<T>(
      'POST',
      path,
      data: formData,
      queryParameters: queryParameters,
      cancelToken: cancelToken,
      // 上传文件需要指定 multipart/form-data 内容类型
      options: Options(contentType: 'multipart/form-data'),
    );
  }
}

// ════════════════════════════════════════════════════════════════════════════
//  拦截器 — 在请求/响应的不同阶段插入自定义逻辑
//  按添加顺序执行：请求阶段按序执行，响应/错误阶段反向执行
// ════════════════════════════════════════════════════════════════════════════

/// 日志拦截器
///
/// 在控制台打印每次请求和响应的信息，方便调试。
/// 执行时机：
///   - onRequest：  请求发出前
///   - onResponse： 收到响应后
///   - onError：    发生错误时
class _LogInterceptor extends Interceptor {
  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    // 打印请求方法 + 完整 URL
    debugPrint('🌐 [HTTP] --> ${options.method} ${options.uri}');
    if (options.data != null) {
      // 如果有请求体，也打印出来
      debugPrint('📦 [HTTP] Body: ${options.data}');
    }
    // 放行，让请求继续往下走
    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    // 打印响应状态码 + URL
    debugPrint(
      '🌐 [HTTP] <-- ${response.statusCode} ${response.requestOptions.uri}',
    );
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    // 打印错误类型和详情
    debugPrint('❌ [HTTP] ERROR: type=${err.type} | message=${err.message}');
    handler.next(err);
  }
}

/// 鉴权白名单路径（逻辑对齐后端网关 GlobalJwtFilter 的 WHITE_LIST）
///
/// 这些接口在用户**无凭证阶段**调用（登录 / 注册 / 刷新 / 验证码）：
/// - 不注入 Authorization 头；
/// - 收到 401 也不触发自动刷新（否则 refresh 自身 401 会形成死循环）。
const Set<String> kAuthFreePaths = <String>{
  '/api/auth/user/login',
  '/api/auth/user/register',
  '/api/auth/user/refresh',
  '/api/auth/user/send-email-code',
  '/api/auth/user/email-login',
  '/api/auth/captcha',
};

/// Token 拦截器 — 自动注入 Authorization + 401 无感刷新重试
///
/// 请求发出前，从 [TokenProvider] 获取 accessToken 注入请求头。
/// 收到 401 时按后端 `Result.err` 分流（见 [AuthErrorCodes]）：
/// - `EXPIRED_NEED_REFRESH`：调用 [TokenProvider.refreshToken] 换新双 token，
///   成功后用新 accessToken **自动重发原请求**（用户无感，仅重试一次）；
/// - 其他 401（会话失效 / 账号锁定 / 凭证非法）：触发
///   [TokenProvider.onForcedLogout] 强制登出，错误继续抛给调用方。
///
/// 并发防护：
/// - **单飞锁**：多个请求同时 401 时只发一次 refresh，其余复用同一 Future；
/// - **防重放**：请求发出后若 token 已被其他请求换新（发出的 Authorization
///   ≠ 当前 getToken），直接用新 token 重发而不再刷新 —— 后端 refreshToken
///   是旋转式的，旧 token 刷新一次即失效，重复使用会触发
///   REFRESH_TOKEN_REPLAYED 销毁整个会话。
class _TokenInterceptor extends Interceptor {
  /// 重试标记：防止刷新后的重发请求再次 401 时无限循环
  static const _retriedExtra = '_auth_retried_';

  final TokenProvider? _tokenProvider;

  /// 用于重发原请求
  final Dio _dio;

  /// 进行中的刷新 Future（单飞锁）
  Future<String?>? _refreshing;

  _TokenInterceptor(this._tokenProvider, this._dio);

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    if (!kAuthFreePaths.contains(options.path)) {
      // 从外部获取当前 Token
      final token = _tokenProvider?.getToken();
      if (token != null && token.isNotEmpty) {
        // 注入 Authorization: Bearer xxx
        options.headers['Authorization'] = 'Bearer $token';
      }
    }
    handler.next(options);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) async {
    final options = err.requestOptions;
    final is401 = err.response?.statusCode == 401;

    // 非目标场景直接放行：已重试过 / 非 401 / 白名单接口（含 refresh 自身）
    if (options.extra[_retriedExtra] == true ||
        !is401 ||
        kAuthFreePaths.contains(options.path)) {
      handler.next(err);
      return;
    }

    final errCode =
        HttpClient._decodeBodyMap(err.response?.data)?['err'] as String?;

    if (errCode != AuthErrorCodes.expiredNeedRefresh) {
      // 不可恢复的 401 → 强制登出（清凭证、回登录页由外部实现）
      _tokenProvider?.onForcedLogout?.call(errCode);
      handler.next(err);
      return;
    }

    // access 过期 → 无感刷新后重发原请求
    final sentToken = _bearerTokenOf(options.headers['Authorization']);
    final currentToken = _tokenProvider?.getToken();
    final String? tokenToUse;
    if (sentToken != null &&
        currentToken != null &&
        sentToken != currentToken) {
      // 其他请求已完成刷新 → 直接复用新 token，严禁再次刷新（防重放）
      tokenToUse = currentToken;
    } else {
      tokenToUse = await _refreshOnce();
    }

    if (tokenToUse == null || tokenToUse.isEmpty) {
      // 刷新失败：不踢登录 —— refresh 确认失效时由刷新实现方（UserStore）
      // 自行清理凭证；暂态失败（网络抖动）应保留登录态。此处仅透传原错误。
      handler.next(err);
      return;
    }

    // 用新 token 重发原请求（只重试一次）
    try {
      // FormData 发送时已 finalize，不可二次消费，重发前必须 clone
      // （dio 5.x FormData.clone() 专为重试场景设计）
      final data = options.data;
      if (data is FormData) options.data = data.clone();
      final response = await _dio.fetch<dynamic>(
        options
          ..headers['Authorization'] = 'Bearer $tokenToUse'
          ..extra[_retriedExtra] = true,
      );
      handler.resolve(response);
    } on DioException catch (e) {
      handler.next(e);
    } catch (_) {
      handler.next(err);
    }
  }

  /// 单飞锁：并发多个 401 时只触发一次刷新，全部复用同一结果
  Future<String?> _refreshOnce() {
    final pending = _refreshing;
    if (pending != null) return pending;
    final future =
        (_tokenProvider?.refreshToken?.call() ?? Future<String?>.value(null))
            .whenComplete(() => _refreshing = null);
    _refreshing = future;
    return future;
  }

  static String? _bearerTokenOf(dynamic header) {
    if (header is String && header.startsWith('Bearer ')) {
      return header.substring('Bearer '.length);
    }
    return null;
  }
}

/// 错误拦截器 — 统一处理常见网络异常
///
/// 主要用于连接类错误的兜底处理（如弹出全局提示）。
/// 实际错误消息的返回由 [_handleDioError] 处理。
class _ErrorInterceptor extends Interceptor {
  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    // 网络连接类错误（断网、超时等）— 可在此触发全局 Toast
    if (err.type == DioExceptionType.connectionError ||
        err.type == DioExceptionType.connectionTimeout ||
        err.type == DioExceptionType.receiveTimeout) {
      debugPrint('⚠️ [HTTP] 网络异常: ${err.message}');
    }
    handler.next(err);
  }
}

// ════════════════════════════════════════════════════════════════════════════
//  TokenProvider — Token 存取接口
//  具体怎么存（SharedPreferences、本地文件、内存变量等）由外部实现
// ════════════════════════════════════════════════════════════════════════════

/// Token 提供者接口
///
/// 由外部实现具体的 Token 存取逻辑，例如用 shared_preferences 保存 Token。
///
/// ```dart
/// HttpClient.init(
///   tokenProvider: TokenProvider(
///     getToken: () => store.accessToken,
///     refreshToken: () => store.refreshTokens(),
///     onForcedLogout: (err) => store.forceLogout(err),
///   ),
/// );
/// ```
class TokenProvider {
  /// 获取当前 accessToken（每次请求前自动调用）
  ///
  /// 返回 null 或空字符串时不注入 Authorization 头。
  final String? Function() getToken;

  /// 刷新 Token（收到 401 + EXPIRED_NEED_REFRESH 时自动触发）
  ///
  /// 应调用后端 refresh 接口换新双 token 并持久化：
  /// - 成功 → 返回新的 accessToken；
  /// - 失败 → 返回 null。refresh **确认失效**（401）时的凭证清理与 UI 通知
  ///   由实现方自行完成（如 UserStore 内部调 forceLogout）；暂态失败
  ///   （网络抖动）应保留凭证。拦截器对 null 仅透传原请求错误，不踢登录。
  final Future<String?> Function()? refreshToken;

  /// 强制登出回调（拦截器收到不可恢复 401 时触发：
  /// 会话失效 / 账号锁定 / 凭证非法等，非 EXPIRED_NEED_REFRESH 的全部情况）
  ///
  /// err 为后端下发的机器可读错误码（见 [AuthErrorCodes]），可为 null。
  final void Function(String? err)? onForcedLogout;

  const TokenProvider({
    required this.getToken,
    this.refreshToken,
    this.onForcedLogout,
  });
}
