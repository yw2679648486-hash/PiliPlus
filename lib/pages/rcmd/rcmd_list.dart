import 'package:PiliPlus/models/model_video.dart';

abstract final class RcmdList {
  static Object? _key(Object? item) => switch (item) {
    BaseVideoItemModel(:final bvid?) => bvid,
    BaseVideoItemModel(:final aid?) => aid,
    _ => null,
  };

  /// The items of [list] that are neither in [shown] nor twice in [list].
  static List<T> unseen<T>(List<T> list, List shown) {
    final keys = {for (final item in shown) ?_key(item)};
    return [
      for (final item in list)
        if (_key(item) case final key)
          if (key == null || keys.add(key)) item,
    ];
  }
}
