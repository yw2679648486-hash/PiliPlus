import 'dart:async';

import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/models/common/rcmd_source.dart';
import 'package:PiliPlus/pages/common/common_controller.dart'
    show RefreshImplMixin;
import 'package:PiliPlus/pages/common/common_list_controller.dart';
import 'package:PiliPlus/pages/rcmd/rcmd_cache.dart';
import 'package:PiliPlus/pages/rcmd/rcmd_list.dart';
import 'package:PiliPlus/utils/extension/scroll_controller_ext.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:get/get.dart';

class RcmdController extends CommonListController with RefreshImplMixin {
  late bool enableSaveLastData = Pref.enableSaveLastData;

  /// 可在设置页切换后立即生效，无需重启
  RcmdSource rcmdSource = Pref.rcmdSource;

  int? lastRefreshAt;
  late bool savedRcmdTip = Pref.savedRcmdTip;

  /// More is loaded when less than this many screens are left.
  static const _preloadScreens = 2;

  /// So many pages without anything new to show are skipped in a row.
  static const _maxEmptyPages = 4;

  static const _retryDelays = [Duration(seconds: 1), Duration(seconds: 3)];

  /// Loading more failed and has to be started by the user.
  final RxBool loadMoreFailed = false.obs;

  /// Changes with every refresh. The results of older requests are dropped.
  int _generation = 0;
  Future<void>? _refreshing;

  /// The page to request next. [page] only counts those that were shown.
  int _nextIndex = 0;

  @override
  bool get isEnd => false;

  @override
  void onInit() {
    super.onInit();
    page = 0;
    scrollController.addListener(_onScroll);
    _restore();
    queryData();
  }

  /// Shows the list of the last time until the new one is there.
  void _restore() {
    final list = RcmdCache.read(rcmdSource);
    if (list != null && list.isNotEmpty) loadingState.value = Success(list);
  }

  void _onScroll() {
    if (isLoading || loadMoreFailed.value || !scrollController.hasClients) {
      return;
    }
    final position = scrollController.positions.last;
    if (position.hasContentDimensions &&
        position.extentAfter < _preloadScreens * position.viewportDimension) {
      onLoadMore();
    }
  }

  @override
  Future<LoadingState> customGetData() {
    final index = _nextIndex;
    final first = index == 0;
    void onItems(List items) {
      if (first) RcmdCache.write(rcmdSource, items);
    }

    return switch (rcmdSource) {
      RcmdSource.app => VideoHttp.rcmdVideoListApp(
        freshIdx: index,
        onItems: onItems,
      ),
      // 桌面端：与官方 Windows 客户端一致，每次请求 30 条
      RcmdSource.desktop => VideoHttp.rcmdVideoList(
        freshIdx: index,
        ps: 30,
        desktop: true,
        onItems: onItems,
      ),
      RcmdSource.web => VideoHttp.rcmdVideoList(
        freshIdx: index,
        ps: 20,
        onItems: onItems,
      ),
    };
  }

  @visibleForTesting
  Future<void> wait(Duration duration) => Future.delayed(duration);

  /// The next page with something that is not in [shown]. Is `null` if a
  /// refresh was started meanwhile.
  Future<LoadingState?> _load(
    int generation,
    List shown, {
    required bool retry,
  }) async {
    var retries = 0;
    var emptyPages = 0;
    while (true) {
      LoadingState result;
      try {
        result = await customGetData();
      } catch (e) {
        result = Error(e.toString());
      }
      if (generation != _generation) return null;
      if (result case Success(:final response)) {
        _nextIndex++;
        final list = RcmdList.unseen(response as List, shown);
        if (list.isNotEmpty || ++emptyPages >= _maxEmptyPages) {
          return Success(list);
        }
      } else {
        if (!retry || retries >= _retryDelays.length) return result;
        await wait(_retryDelays[retries++]);
        if (generation != _generation) return null;
      }
    }
  }

  @override
  Future<void> queryData([bool isRefresh = true]) {
    if (isRefresh) {
      return _refreshing ??= _refresh();
    }
    return isLoading ? Future.value() : _loadMore();
  }

  Future<void> _refresh() async {
    final generation = ++_generation;
    isLoading = true;
    loadMoreFailed.value = false;
    page = _nextIndex = 0;
    try {
      final result = await _load(generation, const [], retry: false);
      if (result == null) return;
      if (result case Success(:final response)) {
        final list = response as List;
        final old = switch (loadingState.value) {
          Success(:final response?) => response,
          _ => const [],
        };
        if (list.isEmpty && old.isNotEmpty) return;
        _showRefreshed(list, old);
        page++;
      } else if (loadingState.value.dataOrNull?.isNotEmpty != true ||
          !enableSaveLastData) {
        loadingState.value = result as Error;
      }
    } finally {
      if (generation == _generation) {
        isLoading = false;
        _refreshing = null;
      }
    }
  }

  void _showRefreshed(List list, List old) {
    if (!enableSaveLastData || old.isEmpty) {
      lastRefreshAt = null;
      loadingState.value = Success(list);
      return;
    }
    // Only the list of the last start is there while the user scrolls already.
    if (_isScrolled) {
      loadingState.value = Success([
        ...old,
        ...RcmdList.unseen(list, old),
      ]);
      return;
    }
    if (savedRcmdTip) lastRefreshAt = list.length;
    loadingState.value = Success([
      ...list,
      ...RcmdList.unseen(
        old.length > 200 ? old.sublist(0, 50) : old,
        list,
      ),
    ]);
  }

  bool get _isScrolled =>
      scrollController.hasClients && scrollController.positions.last.pixels > 0;

  Future<void> _loadMore() async {
    final list = loadingState.value.dataOrNull;
    if (list == null) return;
    final generation = _generation;
    isLoading = true;
    try {
      // This is called while building the list.
      await null;
      if (generation != _generation) return;
      loadMoreFailed.value = false;
      final result = await _load(generation, list, retry: true);
      if (result == null) return;
      if (result case Success(:final response) when response.isNotEmpty) {
        // Videos may have been removed from the list meanwhile.
        loadingState.value.dataOrNull?.addAll(response);
        loadingState.refresh();
        page++;
      } else {
        loadMoreFailed.value = true;
      }
    } finally {
      if (generation == _generation) isLoading = false;
    }
  }

  void onRemove(int index) {
    final list = loadingState.value.dataOrNull;
    if (list == null || index >= list.length) return;
    if (lastRefreshAt case final at? when index < at) lastRefreshAt = at - 1;
    list.removeAt(index);
    loadingState.refresh();
  }

  @override
  Future<void> onRefresh() => queryData();

  /// Also used after the source was changed, so a running request is dropped.
  @override
  Future<void> onReload() {
    _refreshing = null;
    return super.onReload();
  }

  void toTopAndRefresh() {
    scrollController.jumpToTop();
    showRefresh();
  }
}
