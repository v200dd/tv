import 'dart:convert';
import 'dart:async';
import 'package:http/http.dart' as http;
import '../models/search_result.dart';
import '../models/search_resource.dart';
import 'user_data_service.dart';
import 'api_service.dart';
import 'downstream_service.dart';
import 'local_mode_storage_service.dart';

/// SSE 搜索服务
class SSESearchService {
  http.Client? _client;
  StreamSubscription<String>? _subscription;
  StreamController<List<SearchResult>>? _incrementalResultsController =
      StreamController<List<SearchResult>>.broadcast();
  StreamController<String>? _errorController =
      StreamController<String>.broadcast();
  StreamController<SearchProgress>? _progressController =
      StreamController<SearchProgress>.broadcast();

  bool _isConnected = false;
  String? _currentQuery;
  final Map<String, String> _sourceErrors = {};
  int _completedSources = 0; // 跟踪完成的源数量
  int _totalSources = 0; // 总源数量
  Timer? _timeoutTimer; // 超时定时器

  /// 获取增量结果流
  Stream<List<SearchResult>> get incrementalResultsStream =>
      _incrementalResultsController?.stream ?? const Stream.empty();

  /// 获取错误流
  Stream<String> get errorStream =>
      _errorController?.stream ?? const Stream.empty();

  /// 获取进度流
  Stream<SearchProgress> get progressStream =>
      _progressController?.stream ?? const Stream.empty();

  /// 是否已连接
  bool get isConnected => _isConnected;

  /// 当前搜索查询
  String? get currentQuery => _currentQuery;

  /// 本地搜索
  Future<void> localSearch(String query) async {
    try {
      // 检查是否是本地模式
      final isLocalMode = await UserDataService.getIsLocalMode();

      // 获取搜索资源列表
      final allResources = isLocalMode
          ? await LocalModeStorageService.getSearchSources()
          : await ApiService.getSearchResources();
      if (!_isConnected) return;

      // 过滤掉被禁用的资源
      final resources =
          allResources.where((resource) => !resource.disabled).toList();

      if (resources.isEmpty) {
        _errorController?.add('没有可用的搜索资源');
        _closeConnection();
        return;
      }

      _totalSources = resources.length;
      _completedSources = 0;

      _progressController?.add(SearchProgress(
        totalSources: _totalSources,
        completedSources: 0,
        currentSource: null,
        isComplete: false,
      ));

      // 并发调用所有资源的搜索，每个调用增加 20 秒超时
      final searchFutures = resources.map((resource) {
        return _searchSingleResource(resource, query);
      }).toList();

      // 等待所有搜索完成
      await Future.wait(searchFutures);
      if (!_isConnected) return;

      // 发送完成事件
      _progressController?.add(SearchProgress(
        totalSources: _totalSources,
        completedSources: _totalSources,
        currentSource: null,
        isComplete: true,
      ));

      _closeConnection();
    } catch (e) {
      _errorController?.add('本地搜索异常: ${e.toString()}');
      _closeConnection();
    }
  }

  /// 搜索单个资源
  Future<void> _searchSingleResource(
      SearchResource resource, String query) async {
    try {
      // 调用 searchFromApi 并设置 20 秒超时
      final results = await DownstreamService.searchFromApi(resource, query)
          .timeout(const Duration(seconds: 20));
      if (!_isConnected) return;

      // 增加完成计数
      _completedSources++;

      // 发送结果事件
      if (results.isNotEmpty) {
        _incrementalResultsController?.add(results);
      }

      // 发送进度更新
      _progressController?.add(SearchProgress(
        totalSources: _totalSources,
        completedSources: _completedSources,
        currentSource: resource.name,
        isComplete: false,
      ));
    } on TimeoutException {
      if (!_isConnected) return;
      // 超时处理
      _completedSources++;
      _sourceErrors[resource.key] = '搜索超时（20秒）';

      // 发送错误进度更新
      _progressController?.add(SearchProgress(
        totalSources: _totalSources,
        completedSources: _completedSources,
        currentSource: resource.name,
        isComplete: false,
        error: '搜索超时（20秒）',
      ));
    } catch (e) {
      if (!_isConnected) return;
      // 其他错误处理
      _completedSources++;
      _sourceErrors[resource.key] = e.toString();

      // 发送错误进度更新
      _progressController?.add(SearchProgress(
        totalSources: _totalSources,
        completedSources: _completedSources,
        currentSource: resource.name,
        isComplete: false,
        error: e.toString(),
      ));
    }
  }

  /// 开始搜索
  Future<void> startSearch(String query) async {
    if (query.trim().isEmpty) {
      throw Exception('搜索查询不能为空');
    }

    if (_currentQuery != null || _progressController == null) {
      throw StateError('每次搜索需要新的会话');
    }

    _currentQuery = query.trim();
    _sourceErrors.clear();
    _completedSources = 0;

    _isConnected = true;

    // 设置15秒超时定时器
    _timeoutTimer = Timer(const Duration(seconds: 15), () {
      if (_isConnected) {
        _handleTimeout();
      }
    });

    // 检查是否启用本地搜索或本地模式
    final isLocalMode = await UserDataService.getIsLocalMode();
    if (!_isConnected) return;
    if (isLocalMode) {
      localSearch(query);
      return;
    }

    final isLocalSearch = await UserDataService.getLocalSearch();
    if (!_isConnected) return;
    if (isLocalSearch) {
      localSearch(query);
      return;
    }

    try {
      // 获取服务器地址和认证信息
      final baseUrl = await UserDataService.getServerUrl();
      final cookies = await UserDataService.getCookies();
      if (!_isConnected) return;

      if (baseUrl == null) {
        throw Exception('服务器地址未配置，请先登录');
      }

      if (cookies == null) {
        throw Exception('用户未登录');
      }

      // 构建 SSE URL
      final baseUri = Uri.parse(baseUrl);
      final sseUri = baseUri.replace(
        path: '/api/search/ws',
        queryParameters: {
          'q': _currentQuery!,
        },
      );

      // 创建 HTTP 客户端并开始 SSE 连接
      _client = http.Client();
      final request = http.Request('GET', sseUri);
      request.headers.addAll({
        'Accept': 'text/event-stream',
        'Cache-Control': 'no-cache',
        'Cookie': cookies,
      });

      final response = await _client!.send(request);
      if (_isConnected) _handleSSEResponse(response);
    } catch (e) {
      if (_isConnected) _handleError(e);
    }
  }

  /// 处理 SSE 响应
  void _handleSSEResponse(http.StreamedResponse response) {
    if (response.statusCode != 200) {
      _errorController?.add('SSE 连接失败: ${response.statusCode}');
      _closeConnection();
      return;
    }

    _subscription = response.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
      (line) {
        if (_isConnected && line.startsWith('data: ')) {
          _handleSSEData(line.substring(6));
        }
      },
      onError: _handleError,
      onDone: () {
        if (_isConnected) _finishSearch();
      },
    );
  }

  /// 处理 SSE 数据
  void _handleSSEData(String jsonStr) {
    try {
      final data = json.decode(jsonStr);

      final event = SearchEvent.fromJson(data as Map<String, dynamic>);

      switch (event.type) {
        case SearchEventType.start:
          _handleStartEvent(event as SearchStartEvent);
          break;
        case SearchEventType.sourceResult:
          _handleSourceResultEvent(event as SearchSourceResultEvent);
          break;
        case SearchEventType.sourceError:
          _handleSourceErrorEvent(event as SearchSourceErrorEvent);
          break;
        case SearchEventType.complete:
          _finishSearch();
          break;
      }
    } catch (e) {
      _errorController?.add('消息解析失败: ${e.toString()}');
    }
  }

  /// 处理开始事件
  void _handleStartEvent(SearchStartEvent event) {
    _totalSources = event.totalSources;
    _progressController?.add(SearchProgress(
      totalSources: event.totalSources,
      completedSources: 0,
      currentSource: null,
      isComplete: false,
    ));
  }

  /// 处理搜索结果事件
  void _handleSourceResultEvent(SearchSourceResultEvent event) {
    _completedSources++;

    // 只发送增量结果更新，避免全量重渲染
    if (event.results.isNotEmpty) {
      _incrementalResultsController?.add(List.from(event.results));
    }

    // 更新进度（无论是否有结果都要更新）
    _progressController?.add(SearchProgress(
      totalSources: _totalSources,
      completedSources: _completedSources,
      currentSource: event.sourceName,
      isComplete: false,
    ));
  }

  /// 处理搜索错误事件
  void _handleSourceErrorEvent(SearchSourceErrorEvent event) {
    _sourceErrors[event.source] = event.error;

    // 错误也算源完成，累计进度
    _completedSources++;

    // 更新进度
    _progressController?.add(SearchProgress(
      totalSources: _totalSources,
      completedSources: _completedSources,
      currentSource: event.sourceName,
      isComplete: false,
      error: event.error,
    ));
  }

  /// 处理完成事件
  void _finishSearch() {
    // 如果完成源数小于总源数，说明有些源没有发送结果事件
    // 将完成源数设置为总源数
    if (_completedSources < _totalSources) {
      _completedSources = _totalSources;
    }

    // 发送最终完成状态
    _progressController?.add(SearchProgress(
      totalSources: _totalSources,
      completedSources: _completedSources,
      currentSource: null,
      isComplete: true,
    ));

    // 搜索完成，关闭连接
    _closeConnection();
  }

  /// 处理超时
  void _handleTimeout() {
    // 如果完成源数小于总源数，说明有些源没有发送结果事件
    // 将完成源数设置为总源数
    if (_completedSources < _totalSources) {
      _completedSources = _totalSources;
    }

    // 发送超时状态
    _progressController?.add(SearchProgress(
      totalSources: _totalSources,
      completedSources: _completedSources,
      currentSource: null,
      isComplete: true,
    ));

    _errorController?.add('搜索超时（15秒）');
    _closeConnection();
  }

  /// 关闭连接
  void _closeConnection() {
    _isConnected = false;
    _timeoutTimer?.cancel();
    _timeoutTimer = null;
    _client?.close();
    _client = null;
  }

  /// 处理 SSE 错误
  void _handleError(error) {
    if (!_isConnected) return;
    _errorController?.add('SSE 错误: ${error.toString()}');
    _finishSearch();
  }

  /// 停止搜索
  Future<void> stopSearch() async {
    final subscription = _subscription;
    _subscription = null;
    _closeConnection();
    _currentQuery = null;
    final results = _incrementalResultsController;
    final errors = _errorController;
    final progress = _progressController;
    _incrementalResultsController = null;
    _errorController = null;
    _progressController = null;

    await subscription?.cancel();
    await results?.close();
    await errors?.close();
    await progress?.close();
  }

  /// 获取源错误信息
  Map<String, String> get sourceErrors => Map.from(_sourceErrors);

  /// 释放资源
  void dispose() {
    stopSearch();
  }
}

/// 搜索进度信息
class SearchProgress {
  final int totalSources;
  final int completedSources;
  final String? currentSource;
  final bool isComplete;
  final String? error;

  SearchProgress({
    required this.totalSources,
    required this.completedSources,
    this.currentSource,
    required this.isComplete,
    this.error,
  });

  /// 获取完成百分比
  double get progressPercentage {
    if (totalSources <= 0) return 0.0;
    return (completedSources / totalSources).clamp(0.0, 1.0);
  }

  /// 是否有错误
  bool get hasError => error != null;

  /// 获取进度描述
  String get progressDescription {
    if (isComplete) {
      return '搜索完成';
    } else if (currentSource != null) {
      return '正在搜索: $currentSource';
    } else {
      return '准备搜索...';
    }
  }
}
