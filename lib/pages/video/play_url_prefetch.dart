import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/models/common/account_type.dart';
import 'package:PiliPlus/models/common/audio_normalization.dart';
import 'package:PiliPlus/models/common/video/base_quality.dart';
import 'package:PiliPlus/models/video/play/url.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

typedef PlayUrlResult = Future<LoadingState<PlayUrlModel>>;

/// Asks for the addresses of a video while its page is still being opened.
class PlayUrlPrefetch {
  PlayUrlPrefetch({
    @visibleForTesting this.fetch = _fetch,
    @visibleForTesting this.now = DateTime.now,
    @visibleForTesting this.account = _account,
  });

  static final instance = PlayUrlPrefetch();

  /// The position where the user stopped the last time is part of the answer.
  static const _maxAge = Duration(seconds: 20);

  final PlayUrlResult Function(String bvid, int cid) fetch;
  final DateTime Function() now;
  final Object Function() account;

  ({Object key, DateTime time, PlayUrlResult result})? _entry;

  static Object _account() => Accounts.get(AccountType.video);

  static PlayUrlResult _fetch(String bvid, int cid) => VideoHttp.videoUrl(
    cid: cid,
    bvid: bvid,
    qn: VideoQuality.hdrVivid.code,
    tryLook: PlPlayerController.shouldTryLook,
    videoType: .ugc,
    voiceBalance: AudioNormalizationMixin.isEnabled,
  );

  Object _key(String bvid, int cid) => (bvid, cid, account());

  bool _has(Object key) {
    final entry = _entry;
    return entry != null &&
        entry.key == key &&
        now().difference(entry.time).abs() < _maxAge;
  }

  void start(String bvid, int cid) {
    final key = _key(bvid, cid);
    if (_has(key)) return;
    final result = fetch(bvid, cid);
    _entry = (key: key, time: now(), result: result);
    // It may never be used.
    result.ignore();
  }

  /// The answer for this video if there is one, that can only be used once.
  PlayUrlResult? take(String bvid, int cid) {
    final result = _has(_key(bvid, cid)) ? _entry!.result : null;
    _entry = null;
    return result;
  }
}
