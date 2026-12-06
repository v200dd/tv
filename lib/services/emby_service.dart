import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/search_result.dart';
import 'user_data_service.dart';

/// Emby uses LunaTV's authenticated API, not the public CMS/local-search API.
class EmbyService {
  static bool isSource(String source) =>
      source == 'emby' || source.startsWith('emby_');

  static Uri apiUri(
    String base,
    String path, [
    Map<String, String> query = const {},
  ]) =>
      Uri.parse('${base.replaceAll(RegExp(r'/+$'), '')}$path')
          .replace(queryParameters: query.isEmpty ? null : query);

  static Future<dynamic> get(
    String path, {
    Map<String, String> query = const {},
  }) async {
    final base = await UserDataService.getServerUrl() ??
        UserDataService.defaultServerUrl;
    final cookies = await UserDataService.getCookies();
    final response = await http.get(
      apiUri(base, path, query),
      headers: {
        'Accept': 'application/json',
        if (cookies != null && cookies.isNotEmpty) 'Cookie': cookies,
      },
    ).timeout(const Duration(seconds: 30));
    return decodeResponse(response);
  }

  static dynamic decodeResponse(http.Response response) {
    dynamic data;
    try {
      data = jsonDecode(response.body);
    } on FormatException {
      throw Exception('Emby 接口返回非 JSON 内容 (${response.statusCode})');
    }
    // Older LunaTV list routes return HTTP 200 even when the upstream failed.
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        (data is Map && data['error'] != null)) {
      throw Exception(
        data is Map
            ? data['error']?.toString() ?? 'Emby 请求失败 (${response.statusCode})'
            : 'Emby 请求失败 (${response.statusCode})',
      );
    }
    return data;
  }

  static Future<List<SearchResult>> detail(String source, String id) async {
    final data = await get('/api/detail', query: {'source': source, 'id': id});
    return [SearchResult.fromJson(data as Map<String, dynamic>)];
  }

  static Future<({List<SearchResult> results, int failedSources})> search(
    String keyword,
  ) async {
    final query = keyword.trim();
    if (query.isEmpty ||
        await UserDataService.getIsLocalMode() ||
        !await UserDataService.isLoggedIn()) {
      return (results: <SearchResult>[], failedSources: 0);
    }

    final data = await get('/api/emby/sources');
    final sources = (data['sources'] as List?)?.whereType<Map>() ?? const [];
    final results = <SearchResult>[];
    final keys = <String>{};
    var failedSources = 0;
    await Future.wait(sources.map((source) async {
      final key = source['key']?.toString() ?? '';
      if (key.isEmpty || !keys.add(key)) return;
      try {
        final response = await get('/api/emby/search', query: {
          'keyword': query,
          'embyKey': key,
        });
        final videos = (response['videos'] as List).whereType<Map>();
        for (final video in videos) {
          final id = video['id']?.toString() ?? '';
          final title = video['title']?.toString() ?? '';
          if (id.isEmpty || title.trim().isEmpty) continue;
          results.add(SearchResult(
            id: id,
            title: title,
            poster: video['poster']?.toString() ?? '',
            year: video['year']?.toString() ?? '',
            source: 'emby_$key',
            sourceName: (source['name']?.toString() ?? '').isEmpty
                ? 'Emby'
                : 'Emby · ${source['name']}',
            desc: video['overview']?.toString(),
            mediaType: video['mediaType']?.toString(),
            episodes: const [],
            episodesTitles: const [],
          ));
        }
      } catch (_) {
        failedSources++;
      }
    }));
    return (results: results, failedSources: failedSources);
  }

  /// Resolve the backend's relative proxy URL; never send LunaTV cookies to
  /// an external Emby/CDN host. Direct Emby URLs already carry their api_key.
  static ({String url, Map<String, String> headers}) mediaRequest(
    String base,
    String url,
    String? cookies,
  ) {
    final baseUri = Uri.parse('${base.replaceAll(RegExp(r'/+$'), '')}/');
    final resolved = baseUri.resolve(url);
    final firstPartyProxy = resolved.origin == baseUri.origin &&
        resolved.path.startsWith('/api/emby/play/');
    return (
      url: resolved.toString(),
      headers: {
        if (firstPartyProxy && cookies != null && cookies.isNotEmpty)
          'Cookie': cookies,
      },
    );
  }
}
