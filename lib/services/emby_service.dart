import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/search_result.dart';
import 'user_data_service.dart';

typedef EmbyLibrarySource = ({String key, String name});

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

  static Future<List<SearchResult>> detail(
    String source,
    String id, {
    String? mediaType,
  }) async {
    final data = await get('/api/detail', query: {'source': source, 'id': id});
    final json = data as Map<String, dynamic>;
    return [
      SearchResult.fromJson({
        ...json,
        'source_name': _sourceLabel(json['source_name']?.toString() ?? ''),
        if (mediaType != null) 'mediaType': mediaType,
      }),
    ];
  }

  static String _sourceLabel(String name) => name.isEmpty
      ? 'Emby'
      : (name == 'Emby' || name.startsWith('Emby · ') ? name : 'Emby · $name');

  static Future<List<EmbyLibrarySource>> libraries() async {
    final data = await get('/api/emby/sources');
    final sources = (data['sources'] as List?)?.whereType<Map>() ?? const [];
    final keys = <String>{};
    return [
      for (final source in sources)
        if (source['key'] is String &&
            (source['key'] as String).isNotEmpty &&
            keys.add(source['key'] as String))
          (
            key: source['key'] as String,
            name: source['name']?.toString() ?? '',
          ),
    ];
  }

  static Future<List<SearchResult>> libraryItems(
    EmbyLibrarySource source, {
    String keyword = '',
    String? parentId,
  }) async {
    final query = keyword.trim();
    final isSearch = query.isNotEmpty;
    final response =
        await get(isSearch ? '/api/emby/search' : '/api/emby/list', query: {
      'embyKey': source.key,
      if (parentId != null) 'parentId': parentId,
      if (isSearch) 'keyword': query,
      if (!isSearch) ...{
        'page': '1',
        'pageSize': '40',
        'sortBy': 'SortName',
        'sortOrder': 'Ascending',
      },
    });
    final videos =
        (response[isSearch ? 'videos' : 'list'] as List).whereType<Map>();
    final results = <SearchResult>[];
    for (final video in videos) {
      final id = video['id']?.toString() ?? '';
      final title = video['title']?.toString() ?? '';
      if (id.isEmpty || title.trim().isEmpty) continue;
      results.add(SearchResult(
        id: id,
        title: title,
        poster: video['poster']?.toString() ?? '',
        year: video['year']?.toString() ?? '',
        source: 'emby_${source.key}',
        sourceName: _sourceLabel(source.name),
        desc: video['overview']?.toString(),
        mediaType: video['mediaType']?.toString(),
        episodes: const [],
        episodesTitles: const [],
      ));
    }
    return results;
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

    final sources = await libraries();
    var failedSources = 0;
    final matches = await Future.wait(sources.map((source) async {
      try {
        return await libraryItems(source, keyword: query);
      } catch (_) {
        failedSources++;
        return const <SearchResult>[];
      }
    }));
    return (
      results: matches.expand((items) => items).toList(),
      failedSources: failedSources
    );
  }

  static Future<List<SearchResult>> playbackMatches(
    String title, {
    String? year,
    String? mediaType,
  }) async {
    final matches = await search(title);
    return matches.results
        .where((result) =>
            result.matchesPlayback(title, year: year, mediaType: mediaType))
        .toList();
  }

  static Future<SearchResult> resolvePlaybackSource(
      SearchResult candidate) async {
    final result = isSource(candidate.source) && candidate.episodes.isEmpty
        ? (await detail(candidate.source, candidate.id,
                mediaType: candidate.mediaType))
            .single
        : candidate;
    if (result.episodes.isEmpty ||
        result.source != candidate.source ||
        result.id != candidate.id) {
      throw StateError('片源无可播放内容');
    }
    return result;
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
