import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:selene/models/aggregated_search_result.dart';
import 'package:selene/services/emby_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
      'home search queries authenticated Emby sources even with local search enabled',
      () async {
    SharedPreferences.setMockInitialValues({
      'server_url': 'https://tv.example/',
      'cookies': 'session=value',
      'local_search': true,
    });
    final requests = <Uri>[];
    final response = await http.runWithClient(
      () => EmbyService.search(' 星球 & 太空 '),
      () => MockClient((request) async {
        expect(request.url.host, 'tv.example');
        expect(request.headers['cookie'], 'session=value');
        requests.add(request.url);
        if (request.url.path == '/api/emby/sources') {
          return http.Response(
              '''{"sources":[{"key":"main / 中文","name":"客厅"},
            {"key":"backup","name":"备份"},{"key":"broken","name":"故障"}]}''',
              200,
              headers: {'content-type': 'application/json; charset=utf-8'});
        }
        expect(request.url.path, '/api/emby/search');
        expect(request.url.queryParameters['keyword'], '星球 & 太空');
        final key = request.url.queryParameters['embyKey'];
        if (key == 'broken') return http.Response('{"error":"offline"}', 500);
        return http.Response(
            jsonEncode({
              'videos': [
                {'id': 42, 'title': '星球', 'year': 2026, 'mediaType': 'tv'},
                {'title': 'missing ID'},
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }),
    );
    expect(requests.skip(1).map((uri) => uri.queryParameters['embyKey']),
        unorderedEquals(['main / 中文', 'backup', 'broken']));
    expect(response.failedSources, 1);
    expect(response.results.map((result) => result.source),
        unorderedEquals(['emby_main / 中文', 'emby_backup']));
    final result = response.results
        .firstWhere((result) => result.source == 'emby_main / 中文');
    expect(result.id, '42');
    expect(result.title, '星球');
    expect(result.sourceName, 'Emby · 客厅');
    expect(result.episodes, isEmpty);
    expect(result.playbackType, 'tv');
    expect(AggregatedSearchResult.generateKey(result), '星球_2026_tv');
  });

  test('local mode and signed-out searches do not call Emby', () async {
    await http.runWithClient(() async {
      SharedPreferences.setMockInitialValues(
          {'is_local_mode': true, 'cookies': 'session=value'});
      expect((await EmbyService.search('test')).results, isEmpty);
      SharedPreferences.setMockInitialValues({});
      expect((await EmbyService.search('test')).results, isEmpty);
    }, () => MockClient((_) async => throw StateError('Unexpected request')));
  });

  test('list query preserves source key and parent independently of pageSize',
      () {
    final uri = EmbyService.apiUri('https://tv.example/', '/api/emby/list', {
      'page': '1',
      'pageSize': '40',
      'sortOrder': 'Ascending',
      'embyKey': 'source /?&中文',
      'parentId': 'library&1',
    });
    expect(uri.queryParameters['sortOrder'], 'Ascending');
    expect(uri.queryParameters['embyKey'], 'source /?&中文');
    expect(uri.queryParameters['parentId'], 'library&1');
  });

  test(
      'player matches Emby candidates by title, year and type before loading details',
      () async {
    SharedPreferences.setMockInitialValues({'cookies': 'test=1'});
    final requestedPaths = <String>[];
    await http.runWithClient(() async {
      final candidates = await EmbyService.playbackMatches('星 球',
          year: '2026', mediaType: 'tv');
      final candidate = candidates.single;
      expect(candidate.id, 'right');
      expect(candidate.source, 'emby_room');
      expect(requestedPaths, ['/api/emby/sources', '/api/emby/search']);

      final playable = await EmbyService.resolvePlaybackSource(candidate);
      expect(playable.sourceName, 'Emby · 客厅');
      expect(playable.playbackType, 'tv');
      expect(playable.episodes.single, '/api/emby/play/token/file');
      expect(requestedPaths.last, '/api/detail');
    },
        () => MockClient((request) async {
              final uri = request.url;
              requestedPaths.add(uri.path);
              switch (uri.path) {
                case '/api/emby/sources':
                  return _json({
                    'sources': [
                      {'key': 'room', 'name': '客厅'}
                    ]
                  });
                case '/api/emby/search':
                  return _json({
                    'videos': [
                      {
                        'id': 'right',
                        'title': '星球',
                        'year': '2026',
                        'mediaType': 'tv'
                      },
                      {
                        'id': 'remake',
                        'title': '星球',
                        'year': '2023',
                        'mediaType': 'tv'
                      },
                      {
                        'id': 'film',
                        'title': '星球',
                        'year': '2026',
                        'mediaType': 'movie'
                      },
                      {
                        'id': 'sequel',
                        'title': '星球 2',
                        'year': '2026',
                        'mediaType': 'tv'
                      },
                    ]
                  });
                case '/api/detail':
                  expect(uri.queryParameters,
                      {'source': 'emby_room', 'id': 'right'});
                  return _json({
                    'source': 'emby_room',
                    'source_name': '客厅',
                    'id': 'right',
                    'title': '星球',
                    'episodes': ['/api/emby/play/token/file'],
                  });
                default:
                  throw StateError('Unexpected route: ${uri.path}');
              }
            }));
  });

  test('backend proxy is absolute and carries the login cookie', () {
    final request = EmbyService.mediaRequest('https://tv.example/',
        '/api/emby/play/proxy/video?itemId=1&embyKey=two', 'session=value');
    expect(request.url,
        'https://tv.example/api/emby/play/proxy/video?itemId=1&embyKey=two');
    expect(request.headers, {'Cookie': 'session=value'});
  });

  test('direct streams keep query auth but never receive LunaTV cookies', () {
    final request = EmbyService.mediaRequest(
        'https://tv.example',
        'https://emby.example/Videos/1/stream?api_key=TOKEN&static=true',
        'session=value');
    expect(Uri.parse(request.url).queryParameters['api_key'], 'TOKEN');
    expect(request.headers, isEmpty);
    expect(
        EmbyService.mediaRequest(
                'https://tv.example',
                'https://other.example/api/emby/play/proxy/video',
                'session=value')
            .headers,
        isEmpty);
  });

  test('200 error envelopes are surfaced rather than displayed as empty media',
      () {
    expect(
        () => EmbyService.decodeResponse(
            http.Response('{"error":"upstream failed","list":[]}', 200)),
        throwsA(predicate((e) => e.toString().contains('upstream failed'))));
  });

  test('non JSON and HTTP auth failures retain an actionable error', () {
    expect(
        () => EmbyService.decodeResponse(
            http.Response('<html>error</html>', 502)),
        throwsException);
    expect(
        () => EmbyService.decodeResponse(
            http.Response('{"error":"not logged in"}', 401)),
        throwsException);
  });

  test('only actual Emby source identities select the Emby detail route', () {
    expect(EmbyService.isSource('emby'), isTrue);
    expect(EmbyService.isSource('emby_second'), isTrue);
    expect(EmbyService.isSource('other_emby'), isFalse);
  });
}

http.Response _json(Object body) => http.Response(jsonEncode(body), 200,
    headers: {'content-type': 'application/json; charset=utf-8'});
