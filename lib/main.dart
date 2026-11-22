import 'package:flutter/material.dart';
import 'app/app.dart';
import 'core/network/http_client.dart';
import 'core/store/user_store.dart';

void main() {
  HttpClient.init(
    // baseUrl: 'http://47.104.25.40',
    // baseUrl: 'http://192.144.229.116:80',
    baseUrl: 'http://localhost:8080',
    tokenProvider: TokenProvider(
      getToken: UserStore.provideToken,
      refreshToken: UserStore.refreshAccessToken,
      onForcedLogout: UserStore.forceLogout,
    ),
  );
  runApp(const App());
}
