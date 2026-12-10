import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gemsnote/core/api/api2_client.dart';
import 'package:gemsnote/core/api/api_exception.dart';
import 'package:gemsnote/l10n/app_strings.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  for (final message in [
    'wrongUsernameOrPassword',
    'Wrong username or password',
    '用户名或密码错误',
    '用户名或密码有误',
  ]) {
    test('login credentials are localized: $message', () async {
      final api = Api2Client(
        httpClient: MockClient(
          (request) async => http.Response(
            jsonEncode({'Ok': false, 'Msg': message}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        ),
      );
      try {
        await api.login(
          server: Uri.parse('https://example.test/'),
          identity: 'user',
          password: 'incorrect',
        );
        fail('login succeeded');
      } on ApiException catch (error) {
        expect(
          const AppStrings(Locale('zh')).errorMessage(error),
          '用户名、邮箱或密码不正确。',
        );
        expect(
          const AppStrings(Locale('en')).errorMessage(error),
          'The username, email or password is incorrect.',
        );
      }
    });
  }
  test('rate limiting has a specific localized message', () {
    for (final code in [
      'tooManyAttempts',
      '登录失败次数过多，请稍后再试',
      'Too many failed sign-in attempts. Try again later.',
    ]) {
      expect(
        const AppStrings(Locale('zh'))
            .errorMessage(ApiException(code, statusCode: 429)),
        contains('登录失败次数过多'),
      );
      expect(
        const AppStrings(Locale('en'))
            .errorMessage(ApiException(code, statusCode: 429)),
        contains('Too many failed sign-in attempts'),
      );
    }
    expect(
      const AppStrings(Locale('zh'))
          .errorMessage(const ApiException('unknown', statusCode: 429)),
      contains('请求过于频繁'),
    );
  });
}
