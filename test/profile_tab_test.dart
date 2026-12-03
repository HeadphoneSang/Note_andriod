import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:note_for_android/core/network/http_client.dart';
import 'package:note_for_android/core/store/user_store.dart';
import 'package:note_for_android/screens/home/tabs/profile_tab.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 「我的」页 UI 测试（010-profile-page）
///
/// ProfileTab 只读 UserStore（watch），不触发 init/刷新，无需后端脚本。
/// 覆盖：
/// - userInfo 各字段渲染（昵称/账号/性别/邮箱/手机号/ID）
/// - avatar 为空时显示 Icons.person 兜底图标
/// - user 为 null 时显示「未登录」
/// - 退出登录：点击弹出确认框，确认后清凭证回到「未登录」
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HttpClient.init(
      baseUrl: 'http://test',
      tokenProvider: TokenProvider(
        getToken: UserStore.provideToken,
        refreshToken: UserStore.refreshAccessToken,
        onForcedLogout: UserStore.forceLogout,
      ),
    );
    // logout 会尽力调后端销毁会话；恒 500 即可（logout 内部不因后端失败阻断本地清除）
    HttpClient.instance.dio.httpClientAdapter = _AlwaysFailAdapter();
  });

  UserStore makeStore() {
    final store = UserStore();
    // updateUser 仅改内存，不碰 SharedPreferences / 网络，适合纯 UI 测试
    store.updateUser(const UserInfo(
      id: 7,
      account: 'tester',
      gender: '男',
      nickname: '测试用户',
      email: 'test@example.com',
      phoneNumber: '13800000000',
    ));
    return store;
  }

  Future<void> pumpTab(WidgetTester tester, {UserStore? store}) async {
    // 默认 800x600 视口装不下整页（退出按钮 y≈706 在屏外无法命中），放大视口
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider<UserStore>.value(
        value: store ?? makeStore(),
        child: const MaterialApp(home: Scaffold(body: ProfileTab())),
      ),
    );
    await tester.pump();
  }

  testWidgets('渲染 userInfo 各字段与菜单/退出按钮', (tester) async {
    await pumpTab(tester);
    expect(find.text('测试用户'), findsOneWidget); // 昵称
    expect(find.text('tester'), findsOneWidget); // 账号
    expect(find.text('男'), findsOneWidget); // 性别 chip
    expect(find.text('test@example.com'), findsOneWidget); // 邮箱
    expect(find.text('13800000000'), findsOneWidget); // 手机号
    expect(find.text('7'), findsOneWidget); // 用户 ID
    expect(find.text('我的笔记'), findsOneWidget); // 菜单项
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('退出登录'), findsOneWidget);
  });

  testWidgets('avatar 为空显示 Icons.person 兜底图标', (tester) async {
    await pumpTab(tester);
    expect(find.byIcon(Icons.person), findsOneWidget);
  });

  testWidgets('user 为 null 显示「未登录」', (tester) async {
    final store = UserStore(); // 不注入 user
    await pumpTab(tester, store: store);
    expect(find.text('未登录'), findsOneWidget);
  });

  testWidgets('点击退出登录弹出确认框，取消不登出', (tester) async {
    final store = makeStore();
    await pumpTab(tester, store: store);
    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    expect(find.text('确定要退出当前账号吗？'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('确定要退出当前账号吗？'), findsNothing);
    expect(store.isLoggedIn, isFalse); // updateUser 不改登录态，未点确认仍未登录
    expect(store.user, isNotNull); // 凭证未被清除
  });

  testWidgets('确认后调 logout 清凭证，页面回到「未登录」', (tester) async {
    final store = makeStore();
    await pumpTab(tester, store: store);
    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('退出'));
    await tester.pumpAndSettle();
    expect(store.isLoggedIn, isFalse);
    expect(store.user, isNull);
    expect(find.text('未登录'), findsOneWidget);
  });
}

/// 恒返回 500 的假适配器（logout 后端请求失败被内部 catch，不影响本地清除）
class _AlwaysFailAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<dynamic>? requestStream, // dynamic 避开 typed_data import（同 ScriptedAdapter）
    Future? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      jsonEncode({'code': 500, 'message': 'mock failure'}),
      500,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
