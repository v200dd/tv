import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:selene/screens/emby_screen.dart';
import 'package:selene/services/user_data_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('fresh login defaults to domestic and preserves an explicit line',
      () async {
    SharedPreferences.setMockInitialValues({});
    expect(await UserDataService.getServerUrl(), 'https://tv.v200dd.top');
    await UserDataService.saveServerUrl(UserDataService.cloudflareServerUrl);
    expect(await UserDataService.getServerUrl(),
        UserDataService.cloudflareServerUrl);
    await UserDataService.saveServerUrl('');
    expect(await UserDataService.getServerUrl(),
        UserDataService.domesticServerUrl);
  });

  testWidgets(
      'Emby tab searches within the selected library and clears back to browsing',
      (tester) async {
    SharedPreferences.setMockInitialValues({'cookies': 'test=1'});
    final searches = <Uri>[];
    await http.runWithClient(() async {
      await tester
          .pumpWidget(const MaterialApp(home: Scaffold(body: EmbyScreen())));
      await tester.pumpAndSettle();
      expect(find.text('浏览影片'), findsOneWidget);

      await tester.tap(find.text('电影库'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), ' 星球 & 太空 ');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      expect(searches.single.queryParameters, {
        'keyword': '星球 & 太空',
        'embyKey': 'room',
        'parentId': 'films',
      });
      expect(find.text('搜索影片'), findsOneWidget);
      expect(find.text('浏览影片'), findsNothing);

      await tester.tap(find.byTooltip('清空搜索'));
      await tester.pumpAndSettle();
      expect(find.text('浏览影片'), findsOneWidget);
      expect(find.text('搜索影片'), findsNothing);
    },
        () => MockClient((request) async {
              switch (request.url.path) {
                case '/api/emby/sources':
                  return _json({
                    'sources': [
                      {'key': 'room', 'name': '客厅'}
                    ]
                  });
                case '/api/emby/views':
                  return _json({
                    'views': [
                      {'id': 'films', 'name': '电影库'}
                    ]
                  });
                case '/api/emby/list':
                  return _json({
                    'list': [
                      {'id': 'index', 'title': '浏览影片'}
                    ]
                  });
                case '/api/emby/search':
                  searches.add(request.url);
                  return _json({
                    'videos': [
                      {'id': 'result', 'title': '搜索影片'}
                    ]
                  });
                default:
                  throw StateError('Unexpected route: ${request.url.path}');
              }
            }));
  });
}

http.Response _json(Object body) => http.Response(jsonEncode(body), 200,
    headers: {'content-type': 'application/json; charset=utf-8'});
