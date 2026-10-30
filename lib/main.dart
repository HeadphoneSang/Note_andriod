import 'package:flutter/material.dart';
import 'app/app.dart';
import 'core/network/http_client.dart';
import 'core/store/user_store.dart';

void main() {
  HttpClient.init(
    baseUrl: 'http://47.104.25.40',
    // baseUrl: 'http://localhost',
    tokenProvider: TokenProvider(getToken: UserStore.provideToken),
  );
  runApp(const App());
}
