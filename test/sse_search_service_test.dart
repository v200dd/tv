import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:selene/services/sse_search_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('listeners receive the first CMS result and completion', () async {
    SharedPreferences.setMockInitialValues({
      'server_url': 'https://tv.example',
      'cookies': 'dummy',
    });
    final service = SSESearchService();
    addTearDown(service.stopSearch);
    final firstResults = service.incrementalResultsStream.first;
    final finished =
        service.progressStream.firstWhere((item) => item.isComplete);

    await http.runWithClient(
      () => service.startSearch('星球'),
      () => MockClient((request) async {
        expect(request.url.path, '/api/search/ws');
        expect(request.url.queryParameters['q'], '星球');
        return http.Response(
            '''
data: {"type":"start","totalSources":1}

data: {"type":"source_result","source":"cms","results":[{"id":"42","title":"星球","source":"cms"}]}

data: {"type":"complete"}

''',
            200,
            headers: {'content-type': 'text/event-stream; charset=utf-8'});
      }),
    );

    expect((await firstResults).single.title, '星球');
    expect((await finished).completedSources, 1);
  });
}
