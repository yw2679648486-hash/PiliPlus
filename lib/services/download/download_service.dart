import 'dart:async';
import 'dart:convert' show jsonDecode, jsonEncode, utf8;
import 'dart:io' show Directory, File, Platform;

import 'package:PiliPlus/grpc/dm.dart';
import 'package:PiliPlus/http/download.dart';
import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/sponsor_block.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/models/common/video/base_quality.dart';
import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/models_new/download/bili_download_media_file_info.dart';
import 'package:PiliPlus/models_new/pgc/pgc_info_model/episode.dart' as pgc;
import 'package:PiliPlus/models_new/pgc/pgc_info_model/result.dart';
import 'package:PiliPlus/models_new/video/video_detail/data.dart';
import 'package:PiliPlus/models_new/video/video_detail/episode.dart' as ugc;
import 'package:PiliPlus/models_new/video/video_detail/page.dart';
import 'package:PiliPlus/models_new/video/video_play_info/subtitle.dart';
import 'package:PiliPlus/services/download/download_manager.dart';
import 'package:PiliPlus/services/download/system_download.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/cache_manager.dart';
import 'package:PiliPlus/utils/connectivity_utils.dart';
import 'package:PiliPlus/utils/danmaku_utils.dart';
import 'package:PiliPlus/utils/extension/file_ext.dart';
import 'package:PiliPlus/utils/extension/string_ext.dart';
import 'package:PiliPlus/utils/id_utils.dart';
import 'package:PiliPlus/utils/path_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/subtitle_utils.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart'
    show kDebugMode, debugPrint, VoidCallback;
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as path;
import 'package:synchronized/synchronized.dart';

// ref https://github.com/10miaomiao/bilimiao2/blob/master/bilimiao-download/src/main/java/cn/a10miaomiao/bilimiao/download/DownloadService.kt

class DownloadService extends GetxService {
  static const _entryFile = 'entry.json';
  static const _indexFile = 'index.json';
  static const _maxDanmakuConcurrency = 4;
  static const _maxAttempts = 3;

  final _downloadLock = Lock();
  final _entryFileLock = Lock();

  /// Failed attempts by cid, cleared when the user starts the download.
  final _failures = <int, int>{};
  Timer? _nextTimer;

  final flagNotifier = SetNotifier();
  final waitDownloadQueue = RxList<BiliDownloadEntryInfo>();
  final downloadList = <BiliDownloadEntryInfo>[];

  int? _curCid;
  int? get curCid => _curCid;
  final curDownload = Rxn<BiliDownloadEntryInfo>();
  void _updateCurStatus(DownloadStatus status) {
    if (curDownload.value != null) {
      curDownload
        ..value!.status = status
        ..refresh();
    }
  }

  DownloadTask? _downloadManager;
  DownloadTask? _audioDownloadManager;

  /// The system goes on when the user leaves the app. The last attempt is made
  /// without it, in case it refuses something the app accepts.
  DownloadTask _download({
    required BiliDownloadEntryInfo entry,
    required String url,
    required String path,
    int? expectedSize,
    required void Function(int, int)? onReceiveProgress,
    required void Function([Object? error]) onDone,
  }) =>
      SystemDownload.canUse(url) &&
          (_failures[entry.cid] ?? 0) < _maxAttempts - 1
      ? SystemDownload(
          url: url,
          path: path,
          expectedSize: expectedSize,
          onReceiveProgress: onReceiveProgress,
          onDone: onDone,
        )
      : DownloadManager(
          url: url,
          path: path,
          expectedSize: expectedSize,
          onReceiveProgress: onReceiveProgress,
          onDone: onDone,
          prepare: Platform.isIOS ? () => SystemDownload.discard(path) : null,
        );

  /// Those that failed since the system stopped the app in the background.
  final _interrupted = <int>{};
  AppLifecycleListener? _lifecycleListener;
  bool _isInBackground = false;
  DateTime? _resumedAt;

  /// Connections that broke in the background are only noticed afterwards.
  bool get _hasJustResumed =>
      _resumedAt != null &&
      DateTime.now().difference(_resumedAt!).abs() < const Duration(seconds: 5);

  void _onPause() {
    _isInBackground = true;
    if (curDownload.value?.status.isDownloading == true) {
      SystemDownload.stayAwake();
    }
  }

  void _onResume() {
    if (!_isInBackground) return;
    _isInBackground = false;
    _resumedAt = DateTime.now();
    if (_interrupted.isEmpty) return;
    _interrupted
      ..forEach(_failures.remove)
      ..clear();
    if (curDownload.value?.status.isDownloading != true) {
      _scheduleNext(const Duration(seconds: 1));
    }
  }

  late Future<void> waitForInitialization;

  var cachePlayInfo = Pref.cachePlayInfo;
  void toggleCachePlayInfo() {
    cachePlayInfo = !cachePlayInfo;
    GStorage.setting.put(SettingBoxKey.cachePlayInfo, cachePlayInfo);
  }

  @override
  void onInit() {
    super.onInit();
    initDownloadList();
    if (Platform.isIOS) {
      _lifecycleListener = AppLifecycleListener(
        onPause: _onPause,
        onResume: _onResume,
      );
      waitForInitialization.then((_) => _continueInterrupted()).ignore();
    }
  }

  @override
  void onClose() {
    _lifecycleListener?.dispose();
    super.onClose();
  }

  /// Of what is being downloaded, until it is done, paused or given up.
  static int? get _activeCid =>
      GStorage.localCache.get(LocalCacheKey.activeDownload);
  static void _setActiveCid(int? cid) {
    if (cid != _activeCid) {
      GStorage.localCache.put(LocalCacheKey.activeDownload, cid);
    }
  }

  /// Goes on with what was interrupted when the app ended. The system may have
  /// done some of it meanwhile.
  static void continueInterrupted() {
    if (Platform.isIOS && _activeCid != null) Get.find<DownloadService>();
  }

  void _continueInterrupted() {
    final cid = _activeCid;
    if (cid == null || curDownload.value != null) return;
    final entry = waitDownloadQueue.firstWhereOrNull((e) => e.cid == cid);
    if (entry != null) {
      queueDownload(entry);
    } else {
      // It was the last thing to be noted that it is done.
      nextDownload();
    }
  }

  void initDownloadList() {
    waitForInitialization = _readDownloadList();
  }

  Future<void> _readDownloadList() async {
    downloadList.clear();
    final downloadDir = Directory(await _getDownloadPath());
    await for (final dir in downloadDir.list()) {
      if (dir is Directory) {
        downloadList.addAll(await _readDownloadDirectory(dir));
      }
    }
    downloadList.sort((a, b) => b.timeUpdateStamp.compareTo(a.timeUpdateStamp));
  }

  @pragma('vm:notify-debugger-on-exception')
  Future<List<BiliDownloadEntryInfo>> _readDownloadDirectory(
    Directory pageDir,
  ) async {
    final result = <BiliDownloadEntryInfo>[];

    if (!pageDir.existsSync()) {
      return result;
    }

    await for (final entryDir in pageDir.list()) {
      if (entryDir is Directory) {
        final entryDirPath = entryDir.path;
        final entryFile = File(path.join(entryDirPath, _entryFile));
        if (entryFile.existsSync()) {
          try {
            final entryJson = await entryFile.readAsString();
            final entry =
                BiliDownloadEntryInfo.fromJson(
                    jsonDecode(entryJson),
                    entryDirPath,
                  )
                  ..pageDirPath = pageDir.path
                  ..entryDirPath = entryDirPath;
            if (entry.isCompleted) {
              result.add(entry);
            } else {
              waitDownloadQueue.add(entry..status = DownloadStatus.wait);
            }
          } catch (_) {
            if (kDebugMode) rethrow;
          }
        }
      }
    }

    return result;
  }

  void downloadVideo({
    required Part page,
    VideoDetailData? videoDetail,
    ugc.EpisodeItem? videoArc,
    required VideoQuality videoQuality,
    AudioQuality? audioQuality,
    SeasonInfo? seasonInfo,
  }) {
    final cid = page.cid!;
    if (downloadList.indexWhere((e) => e.cid == cid) != -1) {
      return;
    }
    if (waitDownloadQueue.indexWhere((e) => e.cid == cid) != -1) {
      return;
    }
    final pageData = PageInfo(
      cid: cid,
      page: page.page!,
      from: page.from,
      part: page.part,
      vid: page.vid,
      hasAlias: false,
      tid: 0,
      width: 0,
      height: 0,
      rotate: 0,
      downloadTitle: '视频已缓存完成',
      downloadSubtitle: videoDetail?.title ?? videoArc!.title,
    );
    final currentTime = DateTime.now().millisecondsSinceEpoch;
    final entry = BiliDownloadEntryInfo(
      mediaType: 2,
      hasDashAudio: false,
      isCompleted: false,
      totalBytes: 0,
      downloadedBytes: 0,
      title: videoDetail?.title ?? videoArc!.title!,
      typeTag: videoQuality.code.toString(),
      cover: (videoDetail?.pic ?? videoArc!.cover!).http2https,
      preferedVideoQuality: videoQuality.code,
      preferedAudioQuality: audioQuality?.code,
      qualityPithyDescription: videoQuality.desc,
      guessedTotalBytes: 0,
      totalTimeMilli: (page.duration ?? 0) * 1000,
      danmakuCount:
          videoDetail?.stat?.danmaku ?? videoArc?.arc?.stat?.danmaku ?? 0,
      timeUpdateStamp: currentTime,
      timeCreateStamp: currentTime,
      canPlayInAdvance: true,
      interruptTransformTempFile: false,
      avid: videoDetail?.aid ?? videoArc!.aid!,
      spid: 0,
      seasonId: null,
      ep: null,
      source: null,
      bvid: videoDetail?.bvid ?? videoArc!.bvid!,
      ownerId: videoDetail?.owner?.mid ?? videoArc?.arc?.author?.mid,
      ownerName: videoDetail?.owner?.name ?? videoArc?.arc?.author?.name,
      pageData: pageData,
      seasonInfo: seasonInfo,
    );
    _createDownload(entry);
  }

  void downloadBangumi({
    required int index,
    required PgcInfoModel pgcItem,
    required pgc.EpisodeItem episode,
    required VideoQuality quality,
    AudioQuality? audioQuality,
  }) {
    final cid = episode.cid!;
    if (downloadList.indexWhere((e) => e.cid == cid) != -1) {
      return;
    }
    if (waitDownloadQueue.indexWhere((e) => e.cid == cid) != -1) {
      return;
    }
    final currentTime = DateTime.now().millisecondsSinceEpoch;
    final source = SourceInfo(
      avId: episode.aid!,
      cid: cid,
    );
    final ep = EpInfo(
      avId: source.avId,
      page: index,
      danmaku: source.cid,
      cover: episode.cover!,
      episodeId: episode.id!,
      index: episode.title!,
      indexTitle: episode.longTitle ?? '',
      showTitle: episode.showTitle,
      from: episode.from ?? 'bangumi',
      seasonType: pgcItem.type ?? (episode.from == 'pugv' ? -1 : 0),
      width: 0,
      height: 0,
      rotate: 0,
      link: episode.link ?? '',
      bvid: episode.bvid ?? IdUtils.av2bv(source.avId),
      sortIndex: index,
    );
    final entry = BiliDownloadEntryInfo(
      mediaType: 2,
      hasDashAudio: false,
      isCompleted: false,
      totalBytes: 0,
      downloadedBytes: 0,
      title: pgcItem.seasonTitle ?? pgcItem.title ?? '',
      typeTag: quality.code.toString(),
      cover: episode.cover!,
      preferedVideoQuality: quality.code,
      preferedAudioQuality: audioQuality?.code,
      qualityPithyDescription: quality.desc,
      guessedTotalBytes: 0,
      totalTimeMilli:
          (episode.duration ?? 0) *
          (episode.from == 'pugv' ? 1000 : 1), // pgc millisec,, pugv sec
      danmakuCount: pgcItem.stat?.danmaku ?? 0,
      timeUpdateStamp: currentTime,
      timeCreateStamp: currentTime,
      canPlayInAdvance: true,
      interruptTransformTempFile: false,
      spid: 0,
      seasonId: pgcItem.seasonId!.toString(),
      bvid: episode.bvid ?? IdUtils.av2bv(source.avId),
      avid: source.avId,
      ep: ep,
      source: source,
      ownerId: pgcItem.upInfo?.mid,
      ownerName: pgcItem.upInfo?.uname,
      pageData: null,
    );
    _createDownload(entry);
  }

  Future<void> _createDownload(BiliDownloadEntryInfo entry) async {
    final entryDir = await _getDownloadEntryDir(entry);
    final entryDirPath = entryDir.path;
    entry
      ..pageDirPath = entryDir.parent.path
      ..entryDirPath = entryDirPath
      ..status = DownloadStatus.wait;
    await _updateBiliDownloadEntryJson(entry);
    waitDownloadQueue.add(entry);
    if (curDownload.value?.status.isDownloading != true) {
      queueDownload(entry);
    }
  }

  Future<Directory> _getDownloadEntryDir(BiliDownloadEntryInfo entry) async {
    late final String dirName;
    late final String pageDirName;
    if (entry.ep case final ep?) {
      dirName = 's_${entry.seasonId}';
      pageDirName = ep.episodeId.toString();
    } else if (entry.pageData case final page?) {
      dirName = entry.avid.toString();
      pageDirName = 'c_${page.cid}';
    }
    final pageDir = Directory(
      path.join(await _getDownloadPath(), dirName, pageDirName),
    );
    if (!pageDir.existsSync()) {
      await pageDir.create(recursive: true);
    }
    return pageDir;
  }

  static Future<String> _getDownloadPath() async {
    final dir = Directory(downloadPath);
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    return dir.path;
  }

  Future<void> queueDownload(BiliDownloadEntryInfo entry) {
    _failures.remove(entry.cid);
    return _queueDownload(entry);
  }

  Future<void> _queueDownload(BiliDownloadEntryInfo entry) {
    _nextTimer?.cancel();
    _nextTimer = null;
    return _downloadLock.synchronized(() => _prepareDownload(entry));
  }

  Future<void> _prepareDownload(BiliDownloadEntryInfo entry) async {
    final curEntry = curDownload.value;
    final wasDownloading = curEntry?.status.isDownloading ?? false;
    await _downloadManager?.cancel(isDelete: false);
    await _audioDownloadManager?.cancel(isDelete: false);
    _downloadManager = null;
    _audioDownloadManager = null;
    if (wasDownloading && curDownload.value == curEntry) {
      // Goes on after this one, unlike those paused by the user.
      curEntry!.status = .wait;
    }

    _setActiveCid(entry.cid);
    _curCid = entry.cid;
    curDownload.value = entry..status = .getPlayUrl;
    waitDownloadQueue.refresh();
    await _startDownload(entry);
  }

  Future<bool> downloadDanmaku({
    required BiliDownloadEntryInfo entry,
    bool isUpdate = false,
    bool updateStatus = true,
  }) async {
    final cid = entry.pageData?.cid ?? entry.source?.cid;
    if (cid == null) return false;
    final danmakuFile = File(
      path.join(entry.entryDirPath, PathUtils.danmakuName),
    );
    if (isUpdate || !danmakuFile.existsSync()) {
      try {
        if (!isUpdate && updateStatus) {
          _updateCurStatus(DownloadStatus.getDanmaku);
        }
        final seg = (entry.totalTimeMilli / DmUtils.segLength).ceil();
        if (seg <= 0) {
          throw StateError('Invalid danmaku segment count: $seg');
        }

        final danmaku = (await DmGrpc.dmSegMobile(
          cid: cid,
          segmentIndex: 1,
        )).data;
        for (var start = 2; start <= seg; start += _maxDanmakuConcurrency) {
          final end = start + _maxDanmakuConcurrency - 1;
          final responses = await Future.wait([
            for (var index = start; index <= seg && index <= end; index++)
              DmGrpc.dmSegMobile(cid: cid, segmentIndex: index),
          ]);
          for (final response in responses) {
            danmaku.elems.addAll(response.data.elems);
          }
          responses.clear();
        }
        await danmakuFile.writeAtomically(danmaku.writeToBuffer());

        return true;
      } catch (e) {
        if (kDebugMode) SmartDialog.showToast(e.toString());
        return false;
      }
    }
    return true;
  }

  Future<bool> _downloadCover({
    required BiliDownloadEntryInfo entry,
  }) async {
    try {
      final filePath = path.join(entry.entryDirPath, PathUtils.coverName);
      if (File(filePath).existsSync()) {
        return true;
      }
      final file = (await CacheManager.manager.getFileFromCache(
        entry.cover,
      ))?.file;
      if (file != null) {
        await file.copy(filePath);
      } else {
        await Request.dio.download(entry.cover, filePath);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> updateSegments(BiliDownloadEntryInfo entry) {
    if (entry.pageData != null) {
      return updateUgcSegments(entry);
    } else {
      return updatePgcSegmentsAndVolume(entry);
    }
  }

  Future<bool> updateUgcSegments(BiliDownloadEntryInfo entry) async {
    final res = await SponsorBlock.getSkipSegments(
      bvid: entry.bvid,
      cid: entry.pageData!.cid,
    );
    if (res case Success(:final response)) {
      if (response.isNotEmpty) {
        entry.segments = response;
        await _updateBiliDownloadEntryJson(entry);
      }
      return true;
    }
    return false;
  }

  Future<bool> updatePgcSegmentsAndVolume(BiliDownloadEntryInfo entry) async {
    final ep = entry.ep;
    if (ep == null) return false;
    final res = await VideoHttp.videoUrl(
      avid: entry.avid,
      bvid: entry.bvid,
      cid: entry.cid,
      seasonId: entry.seasonId,
      epid: ep.episodeId,
      qn: entry.preferedVideoQuality,
      tryLook: false,
      videoType: switch (ep.from) {
        'pugv' => .pugv,
        _ => .pgc,
      },
      voiceBalance: true,
    );
    if (res case Success(:final response)) {
      bool needsUpdate = false;

      final clipInfoList = response.clipInfoList;
      if (clipInfoList != null && clipInfoList.isNotEmpty) {
        entry.segments = clipInfoList;
        needsUpdate = true;
      }

      final volume = response.volume;
      if (volume != null) {
        entry.volume = volume;
        needsUpdate = true;
      }

      if (needsUpdate) {
        await _updateBiliDownloadEntryJson(entry);
      }
      return true;
    }
    return false;
  }

  Future<bool> updatePlayInfo(BiliDownloadEntryInfo entry) async {
    try {
      final pageData = entry.pageData;
      if (pageData == null) return true;
      final res = await VideoHttp.playInfo(
        bvid: entry.bvid,
        cid: pageData.cid,
      );
      if (res case Success(:final response)) {
        bool needsUpdate = false;

        final viewPoints = response.viewPoints;
        if (viewPoints != null && viewPoints.isNotEmpty) {
          entry.viewPoints = viewPoints;
          needsUpdate = true;
        }

        final subtitles =
            response.subtitle?.subtitles ??
            (!Accounts.main.isLogin
                ? DmGrpc.dmViewToSubtitle(
                    (await DmGrpc.dmView(
                      entry.avid,
                      pageData.cid,
                    )).dataOrNull,
                  )
                : null);

        if (subtitles != null && subtitles.isNotEmpty) {
          entry.subtitles = subtitles
              .map((e) => e.toLocal(entry.entryDirPath))
              .toList();
          needsUpdate = true;
          Future.wait(subtitles.map((sub) => _downloadSubtitle(entry, sub)));
        }

        if (needsUpdate) {
          await _updateBiliDownloadEntryJson(entry);
        }

        return true;
      }
      return false;
    } catch (e, s) {
      if (kDebugMode) debugPrint('$e\n\n$s');
      return false;
    }
  }

  Future<void> _downloadSubtitle(
    BiliDownloadEntryInfo entry,
    Subtitle sub,
  ) async {
    try {
      final bytes = await SubtitleUtils.getSubtitle(sub.subtitleUrl!);
      if (bytes == null) return;
      final file = File(sub.toPath(entry.entryDirPath));
      if (!file.existsSync()) await file.create(recursive: true);
      file.writeAsBytes(bytes);
    } catch (e, s) {
      if (kDebugMode) debugPrint('$e\n\n$s');
    }
  }

  Future<bool> updateVolume(BiliDownloadEntryInfo entry) {
    if (entry.pageData != null) {
      return updateUgcVolume(entry);
    } else {
      return updatePgcSegmentsAndVolume(entry);
    }
  }

  Future<bool> updateUgcVolume(BiliDownloadEntryInfo entry) async {
    assert(entry.ep == null);
    final res = await VideoHttp.videoUrl(
      avid: entry.avid,
      bvid: entry.bvid,
      cid: entry.cid,
      qn: entry.preferedVideoQuality,
      tryLook: false,
      videoType: .ugc,
      voiceBalance: true,
    );
    if (res case Success(:final response)) {
      final volume = response.volume;
      if (volume != null) {
        entry.volume = volume;
        await _updateBiliDownloadEntryJson(entry);
      }
      return true;
    }
    return false;
  }

  Future<bool> updateSeasonInfo(
    BiliDownloadEntryInfo entry, {
    bool refresh = false,
  }) {
    if (entry.pageData != null) {
      return updateUgcSeasonInfo(entry, refresh: refresh);
    } else {
      return Future.syncValue(true);
    }
  }

  void refreshIfUpdated(bool isSuccess) {
    if (isSuccess) flagNotifier.refresh();
  }

  Future<bool> updateUgcSeasonInfo(
    BiliDownloadEntryInfo entry, {
    bool refresh = false,
  }) async {
    assert(entry.ep == null);
    try {
      final bvid = entry.bvid;
      final res = await VideoHttp.videoIntro(bvid: bvid);
      if (res case Success(:final response)) {
        if (response.hasSeason) {
          int indexInSeason = 0;
          for (final section in response.ugcSeason!.sections!) {
            for (final episode in section.episodes!) {
              if (episode.bvid == bvid) {
                entry.seasonInfo = response.seasonInfo(indexInSeason);
                await _updateBiliDownloadEntryJson(entry);
                if (refresh) flagNotifier.refresh();
                return true;
              }
              indexInSeason++;
            }
          }
        }
        return true;
      }
    } catch (_) {
      if (kDebugMode) rethrow;
    }
    return false;
  }

  bool _isActive(BiliDownloadEntryInfo entry) =>
      curDownload.value == entry && entry.status.isDownloading;

  Future<void> _startDownload(BiliDownloadEntryInfo entry) async {
    SystemDownload.stayAwake();
    try {
      // Tried again after the video if it fails.
      await downloadDanmaku(entry: entry);
      if (!_isActive(entry)) return;

      // ugc segments
      if (entry.pageData != null && Pref.enableSponsorBlock) {
        updateUgcSegments(entry);
      }

      _updateCurStatus(DownloadStatus.getPlayUrl);

      final noSegmentBefore = entry.segments == null;
      final noVolumeBefore = entry.volume == null;

      final qaBefore = entry.preferedVideoQuality;
      final mediaFileInfo = await DownloadHttp.getVideoUrl(
        entry: entry,
        retry: (_failures[entry.cid] ?? 0) > 0,
        ep: entry.ep,
        source: entry.source,
        pageData: entry.pageData,
      );
      if (qaBefore != entry.preferedVideoQuality) waitDownloadQueue.refresh();

      // pgc segments, volume
      if ((noSegmentBefore && entry.segments != null) ||
          (noVolumeBefore && entry.volume != null)) {
        await _updateBiliDownloadEntryJson(entry);
      }

      final videoDir = Directory(path.join(entry.entryDirPath, entry.typeTag));
      if (!videoDir.existsSync()) {
        await videoDir.create(recursive: true);
      }

      final mediaJsonFile = File(path.join(videoDir.path, _indexFile));
      await Future.wait([
        mediaJsonFile.writeAtomically(
          utf8.encode(jsonEncode(mediaFileInfo.toJson())),
        ),
        _downloadCover(entry: entry),
        if (cachePlayInfo) updatePlayInfo(entry),
      ]);

      if (!_isActive(entry)) return;

      switch (mediaFileInfo) {
        case Type1 mediaFileInfo:
          final first = mediaFileInfo.segmentList.first;
          _downloadManager = _download(
            entry: entry,
            url: first.url,
            path: path.join(videoDir.path, PathUtils.videoNameType1),
            expectedSize: entry.totalBytes,
            onReceiveProgress: _onReceive,
            onDone: _onDone,
          );
          break;
        case Type2 mediaFileInfo:
          _downloadManager = _download(
            entry: entry,
            url: mediaFileInfo.video.first.baseUrl,
            path: path.join(videoDir.path, PathUtils.videoNameType2),
            expectedSize: entry.totalBytes,
            onReceiveProgress: _onReceive,
            onDone: _onDone,
          );
          final audio = mediaFileInfo.audio;
          if (audio != null && audio.isNotEmpty) {
            _audioDownloadManager = _download(
              entry: entry,
              url: audio.first.baseUrl,
              path: path.join(videoDir.path, PathUtils.audioNameType2),
              onReceiveProgress: null,
              onDone: _onAudioDone,
            );
          }
          late final first = mediaFileInfo.video.first;
          entry.pageData
            ?..width = first.width
            ..height = first.height;
          entry.ep
            ?..width = first.width
            ..height = first.height;
          _updateBiliDownloadEntryJson(entry);
          break;
        default:
          break;
      }
    } catch (e, s) {
      if (_isActive(entry)) {
        _updateCurStatus(DownloadStatus.failPlayUrl);
        _onFailed(entry);
      }
      if (kDebugMode) {
        debugPrint('get download url error: $e\n\n$s');
      }
    }
  }

  Future<void> _updateBiliDownloadEntryJson(BiliDownloadEntryInfo entry) {
    final entryJsonFile = File(path.join(entry.entryDirPath, _entryFile));
    return _entryFileLock.synchronized(
      () => entryJsonFile.writeAtomically(
        utf8.encode(jsonEncode(entry.toJson())),
      ),
    );
  }

  /// Goes on with the next download, or retries this one if none is left.
  void _onFailed(BiliDownloadEntryInfo entry) {
    if (_hasJustResumed && !_isInBackground) {
      return _scheduleNext(const Duration(seconds: 1));
    }
    if (_isInBackground) _interrupted.add(entry.cid);
    final count = _failures[entry.cid] = (_failures[entry.cid] ?? 0) + 1;
    _scheduleNext(Duration(seconds: 3 * count));
  }

  void _scheduleNext(Duration delay) {
    _nextTimer?.cancel();
    _nextTimer = Timer(delay, () async {
      final timer = _nextTimer;
      final isOnline = await ConnectivityUtils.isOnline;
      // Something else has been started or scheduled.
      if (timer != _nextTimer) return;
      if (curDownload.value?.status.isDownloading == true) return;
      if (isOnline) {
        nextDownload();
      } else {
        _scheduleNext(const Duration(seconds: 15));
      }
    });
  }

  void _onReceive(int progress, int total) {
    if (curDownload.value case final entry?) {
      if (progress == 0 && total != 0) {
        _updateBiliDownloadEntryJson(entry..totalBytes = total);
      }
      entry
        ..downloadedBytes = progress
        ..status = DownloadStatus.downloading;
      curDownload.refresh();
    }
  }

  void _onDone([Object? error]) {
    if (error != null) {
      final manager = _downloadManager;
      _updateCurStatus(manager?.status ?? DownloadStatus.pause);
      if (curDownload.value case final entry?
          when manager != null &&
              !manager.isCancelled &&
              manager.status == DownloadStatus.failDownload) {
        _onFailed(entry);
      }
      return;
    }

    final status = switch (_audioDownloadManager?.status) {
      DownloadStatus.downloading => DownloadStatus.audioDownloading,
      DownloadStatus.failDownload => DownloadStatus.failDownloadAudio,
      _ => _downloadManager?.status ?? DownloadStatus.pause,
    };
    _updateCurStatus(status);

    if (curDownload.value case final curEntryInfo?) {
      curEntryInfo.downloadedBytes = curEntryInfo.totalBytes;
      if (status == DownloadStatus.completed) {
        _completeDownload();
      } else {
        _updateBiliDownloadEntryJson(curEntryInfo);
        if (status == DownloadStatus.failDownloadAudio) {
          _onFailed(curEntryInfo);
        }
      }
    }
  }

  void _onAudioDone([Object? error]) {
    if (_downloadManager?.status == DownloadStatus.completed) {
      if (error == null) {
        _completeDownload();
      } else {
        final manager = _audioDownloadManager;
        final status = manager?.status ?? DownloadStatus.pause;
        _updateCurStatus(
          status == DownloadStatus.failDownload
              ? DownloadStatus.failDownloadAudio
              : status,
        );
        if (curDownload.value case final entry?
            when manager != null &&
                !manager.isCancelled &&
                status == DownloadStatus.failDownload) {
          _onFailed(entry);
        }
      }
    }
  }

  Future<void> _completeDownload() async {
    final entry = curDownload.value;
    if (entry == null) {
      return;
    }
    entry
      ..downloadedBytes = entry.totalBytes
      ..isCompleted = true;
    await _updateBiliDownloadEntryJson(entry);
    waitDownloadQueue.remove(entry);
    downloadList.insert(0, entry);
    flagNotifier.refresh();
    _curCid = null;
    curDownload.value = null;
    _downloadManager = null;
    _audioDownloadManager = null;
    _failures.remove(entry.cid);
    // Only does something if it has failed before.
    downloadDanmaku(entry: entry, isUpdate: false, updateStatus: false);
    nextDownload();
  }

  void nextDownload() {
    final next =
        waitDownloadQueue.firstWhereOrNull(
          (e) => e.status == DownloadStatus.wait,
        ) ??
        waitDownloadQueue.firstWhereOrNull(
          (e) => e.status.isFailed && (_failures[e.cid] ?? 0) < _maxAttempts,
        );
    if (next != null) {
      _queueDownload(next);
    } else if (_interrupted.isEmpty) {
      _setActiveCid(null);
    }
  }

  Future<void> deleteDownload({
    required BiliDownloadEntryInfo entry,
    bool removeList = false,
    bool removeQueue = false,
    bool refresh = true,
    bool downloadNext = true,
  }) async {
    if (removeList) {
      downloadList.remove(entry);
    }
    if (removeQueue) {
      waitDownloadQueue.remove(entry);
    }
    if (curDownload.value?.cid == entry.cid) {
      await cancelDownload(
        isDelete: true,
        downloadNext: downloadNext,
      );
    }
    final downloadDir = Directory(entry.pageDirPath);
    if (downloadDir.existsSync()) {
      if (!await downloadDir.lengthGte(2)) {
        await downloadDir.tryDel(recursive: true);
      } else {
        final entryDir = Directory(entry.entryDirPath);
        if (entryDir.existsSync()) {
          await entryDir.tryDel(recursive: true);
        }
      }
    }
    if (refresh) {
      flagNotifier.refresh();
    }
  }

  Future<void> deletePage({
    required String pageDirPath,
    bool refresh = true,
  }) async {
    await Directory(pageDirPath).tryDel(recursive: true);
    downloadList.removeWhere((e) => e.pageDirPath == pageDirPath);
    if (refresh) {
      flagNotifier.refresh();
    }
  }

  Future<void> cancelDownload({
    required bool isDelete,
    bool downloadNext = true,
  }) async {
    _setActiveCid(null);
    await _downloadManager?.cancel(isDelete: isDelete);
    await _audioDownloadManager?.cancel(isDelete: isDelete);
    _downloadManager = null;
    _audioDownloadManager = null;
    if (!isDelete) {
      final entry = curDownload.value;
      if (entry != null) {
        await _updateBiliDownloadEntryJson(entry);
      }
    }
    if (isDelete) {
      _curCid = null;
      curDownload.value = null;
    } else {
      _nextTimer?.cancel();
      _nextTimer = null;
      _updateCurStatus(DownloadStatus.pause);
    }
    if (downloadNext) {
      nextDownload();
    }
  }
}

typedef SetNotifier = Set<VoidCallback>;

extension SetNotifierExt on SetNotifier {
  void refresh() {
    for (final i in this) {
      i();
    }
  }
}
