import 'dart:convert' show jsonDecode, jsonEncode;

import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/models/common/rcmd_source.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;

/// The first page of the recommendations, to have something to show at the next
/// start right away.
abstract final class RcmdCache {
  static const _maxAge = Duration(days: 7);

  /// What the models and the filters read.
  static const _keys = {
    // app
    'ad_info',
    'args',
    'bvid',
    'can_play',
    'card_goto',
    'card_type',
    'cover',
    'cover_left_text_1',
    'cover_left_text_2',
    'cover_right_text',
    'desc',
    'desc_button',
    'param',
    'player_args',
    'rcmd_reason',
    'talk_back',
    'three_point_v2',
    'title',
    'uri',
    // web
    'cid',
    'duration',
    'goto',
    'id',
    'is_followed',
    'owner',
    'pic',
    'pubdate',
    'stat',
  };

  /// The addresses of a video in it are long, and expire.
  static final _preload = RegExp('player_preload=[^&]*&?');

  static Map<String, dynamic> slim(Map item) => {
    for (final MapEntry(:key, :value) in item.entries)
      if (_keys.contains(key))
        key as String: key == 'uri' && value is String
            ? value.replaceFirst(_preload, '')
            : value,
  };

  static String encode(RcmdSource source, int mid, List items, DateTime now) =>
      jsonEncode({
        'source': source.name,
        'mid': mid,
        'time': now.millisecondsSinceEpoch,
        'items': [for (final item in items) slim(item as Map)],
      });

  /// The items, if they are from the same [source] and account, and not old.
  static List? decode(
    String data,
    RcmdSource source,
    int mid,
    DateTime now,
  ) {
    if (jsonDecode(data)
        case {
          'source': final String name,
          'mid': final int savedMid,
          'time': final int time,
          'items': final List items,
        }
        when name == source.name && savedMid == mid) {
      final age = now.millisecondsSinceEpoch - time;
      if (age >= 0 && age < _maxAge.inMilliseconds) return items;
    }
    return null;
  }

  static int get _mid => Accounts.get(.recommend).mid;

  static List? read(RcmdSource source) {
    try {
      final data = GStorage.localCache.get(LocalCacheKey.rcmdList);
      if (data is! String) return null;
      final items = decode(data, source, _mid, DateTime.now());
      if (items == null) return null;
      return source == RcmdSource.app
          ? VideoHttp.parseAppRcmd(items)
          : VideoHttp.parseWebRcmd(items);
    } catch (e) {
      if (kDebugMode) debugPrint('$e');
      return null;
    }
  }

  static void write(RcmdSource source, List items) {
    if (items.isEmpty) return;
    try {
      GStorage.localCache.put(
        LocalCacheKey.rcmdList,
        encode(source, _mid, items, DateTime.now()),
      );
    } catch (e) {
      if (kDebugMode) debugPrint('$e');
    }
  }
}
