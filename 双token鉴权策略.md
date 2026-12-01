# 职责归属
- `refresh` 的职责应该是归属于网络模块，而不属于业务模块。即，当发生 **access token** 过期需要刷新时，应该是网络模块去处理以下流程：
    1. 请求返回了错误响应
    2. 检查是否是以下情况，如果是就直接将错误响应包装成业务层的响应数据类型返回给业务代码：
        ```text
        1. 发生异常响应的请求就是轮换后重发的请求（防止循环刷新）
        2. 非 401 错误的响应
        3. 非强需要鉴权的[请求path]
        ```
    3. 解析 **response.data** 的 **errCode**，如果是非 **expiredNeedRefresh** 响应，就判断为普通鉴权异常响应，使用 `UserStore` 清除内存和持久化的登陆凭证和用户信息。返回应用代码的异常响应体。
    4. 解析 **response.data** 的 **errCode**，如果是 **expiredNeedRefresh** 响应。执行无感的 **刷新双token流程** :
        - 先获取当前内存中的 **access token** 和当前错误响应对应的请求的请求头的 **access token**，比较两者是否相等。如果相等，就是已经有其他的请求完成了 **token轮换** 。<u>相等直接跳出第4步，如果不相等继续执行。</u>
        - 为了防止出现：`已经有请求发生了access token过期的双token轮换请求，但是还没有收到响应，此时新的请求发生了，也会判断为access token过期，导致同一个过期的session携带同一个refresh token重复请求轮换，被后端错误识别为重放攻击`。需要进行单飞锁处理，即所有的刷新操作共享一个future对象，当需要刷新的时候发现future对象已经被幅值了，说明已经有刷新任务已经在外面飞了，等待这个结果即可，因为同一个应用属于同一个session。
        - 单飞任务拿到轮换后的响应，首先将结果存储到内存共享对象 **UserStore** 和持久化存储中，然后将 **access Token** 返回给**Token拦截器** ，拦截器拿到新的 **access token** 后，将之前的错误请求的请求头的 **Authorization** 替换上新的 **access token** 重新向后端发一次请求。
        - 重发的请求如果成功，就把成功的结果resolve到业务代码，实现一次无感的 **双token轮换**。如果重发的请求也异常了，并且被DioException捕获了，说明是非轮换异常，直接返回异常。
- `initUserInfo` 即应用启动的时候，恢复用户登录状态的逻辑。职责由用户内存存储对象**UserStore** 负责。主要的逻辑如下：
    1. 在本地化存储中读取`accessToken | refreshToken | sessionId | userInfo |` 到当前内存中。
    2. 向后端`/api/auth/user/token/validate`发起`GET`请求，如果成功响应，保存用户的最新信息到内存，同时将登陆状态变量`_isLoggedIn`改为 **true** 。通知根State更新结构树。