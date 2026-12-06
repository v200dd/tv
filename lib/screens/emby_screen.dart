import 'package:flutter/material.dart';

import '../models/search_result.dart';
import '../services/emby_service.dart';
import 'player_screen.dart';

class EmbyScreen extends StatefulWidget {
  const EmbyScreen({super.key});
  @override
  State<EmbyScreen> createState() => _EmbyScreenState();
}

class _EmbyScreenState extends State<EmbyScreen> {
  final _searchController = TextEditingController();
  bool _loading = true;
  String? _error;
  String? _source;
  String? _selectedView;
  String? _viewsSource;
  String _keyword = '';
  int _request = 0;
  List<EmbyLibrarySource> _sources = [];
  List<Map<String, dynamic>> _views = [];
  List<SearchResult> _items = [];

  Future<void> _load({bool refreshSources = false}) async {
    final request = ++_request;
    final keyword = _keyword;
    final requestedSource = _source;
    final requestedView = _selectedView;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final sources = refreshSources || _sources.isEmpty
          ? await EmbyService.libraries()
          : _sources;
      if (!mounted || request != _request) return;
      if (sources.isEmpty) {
        setState(() {
          _sources = [];
          _source = null;
          _viewsSource = null;
          _selectedView = null;
          _views = [];
          _items = [];
        });
        return;
      }
      final source = sources.firstWhere(
        (item) => item.key == requestedSource,
        orElse: () => sources.first,
      );
      var views = _views;
      if (refreshSources || _viewsSource != source.key) {
        try {
          final data = await EmbyService.get('/api/emby/views',
              query: {'embyKey': source.key});
          views = List<Map<String, dynamic>>.from(data['views'] ?? []);
        } catch (_) {
          views = _viewsSource == source.key ? _views : [];
        }
      }
      if (!mounted || request != _request) return;
      final view = source.key == requestedSource &&
              views.any((item) => item['id']?.toString() == requestedView)
          ? requestedView
          : null;
      setState(() {
        _sources = sources;
        _source = source.key;
        _selectedView = view;
        _views = views;
        _viewsSource = source.key;
      });
      final items = await EmbyService.libraryItems(
        source,
        keyword: keyword,
        parentId: view,
      );
      if (mounted && request == _request) setState(() => _items = items);
    } catch (e) {
      if (mounted && request == _request) {
        setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted && request == _request) setState(() => _loading = false);
    }
  }

  void _submitSearch(String value) {
    _keyword = value.trim();
    _load();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RefreshIndicator(
        onRefresh: () => _load(refreshSources: true),
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(child: _header()),
            SliverToBoxAdapter(child: _searchField()),
            if (_viewsSource == _source && _views.isNotEmpty)
              SliverToBoxAdapter(child: _categories()),
            if (_loading || _error != null || _items.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: _loading
                      ? const CircularProgressIndicator()
                      : Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(_error ??
                              (_keyword.isEmpty
                                  ? '暂无 Emby 内容'
                                  : '未找到匹配的 Emby 影片')),
                        ),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.all(12),
                sliver: SliverGrid(
                  delegate: SliverChildBuilderDelegate(
                    (context, index) => _card(_items[index]),
                    childCount: _items.length,
                  ),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 180,
                    childAspectRatio: .62,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 16,
                  ),
                ),
              ),
          ],
        ),
      );

  Widget _header() => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
        child: Row(
          children: [
            const Icon(Icons.video_library, color: Color(0xFF27ae60), size: 28),
            const SizedBox(width: 10),
            const Text(
              'Emby',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.w600),
            ),
            const Spacer(),
            if (_sources.length > 1)
              Flexible(
                  child: DropdownButton<String>(
                value: _source,
                isExpanded: true,
                items: _sources
                    .map(
                      (s) => DropdownMenuItem(
                        value: s.key,
                        child: Text(s.name.isEmpty ? 'Emby' : s.name,
                            overflow: TextOverflow.ellipsis),
                      ),
                    )
                    .toList(),
                onChanged: (v) {
                  if (v == _source) return;
                  _source = v;
                  _selectedView = null;
                  _load();
                },
              )),
          ],
        ),
      );

  Widget _searchField() => Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: TextField(
          controller: _searchController,
          textInputAction: TextInputAction.search,
          onSubmitted: _submitSearch,
          onChanged: (value) {
            if (value.trim().isEmpty && _keyword.isNotEmpty) {
              _submitSearch('');
            } else {
              setState(() {});
            }
          },
          decoration: InputDecoration(
            hintText: '搜索 Emby 影片',
            border: const OutlineInputBorder(),
            isDense: true,
            prefixIcon: const Icon(Icons.search),
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_searchController.text.isNotEmpty)
                  IconButton(
                    tooltip: '清空搜索',
                    icon: const Icon(Icons.clear),
                    onPressed: () {
                      _searchController.clear();
                      _submitSearch('');
                    },
                  ),
                TextButton(
                  onPressed: _searchController.text.trim().isEmpty
                      ? null
                      : () {
                          FocusScope.of(context).unfocus();
                          _submitSearch(_searchController.text);
                        },
                  child: const Text('搜索'),
                ),
              ],
            ),
          ),
        ),
      );

  Widget _categories() => SizedBox(
        height: 52,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          children: [
            _chip('全部', null),
            ..._views.map(
              (v) => _chip(v['name']?.toString() ?? '媒体库', v['id']?.toString()),
            ),
          ],
        ),
      );

  Widget _chip(String label, String? value) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        child: ChoiceChip(
          label: Text(label),
          selected: _selectedView == value,
          onSelected: (selected) {
            if (!selected) return;
            _selectedView = value;
            _load();
          },
        ),
      );

  Widget _card(SearchResult item) => InkWell(
        onTap: () {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => PlayerScreen(
                source: item.source,
                id: item.id,
                title: item.title,
                year: item.year,
                stype: item.mediaType,
              ),
            ),
          );
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.network(
                  item.poster,
                  width: double.infinity,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => Container(
                    color: Colors.grey.shade300,
                    child: const Icon(Icons.movie, size: 42),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              item.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w500),
            ),
            Text(
              item.year,
              style: TextStyle(color: Colors.grey.shade600, fontSize: 12),
            ),
          ],
        ),
      );
}
