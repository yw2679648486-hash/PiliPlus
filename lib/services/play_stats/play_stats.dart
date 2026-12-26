import 'dart:convert';
import 'dart:io';

import 'package:PiliPlus/services/play_stats/play_session.dart';
import 'package:PiliPlus/utils/path_utils.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

/// Keeps the last sessions in a file, one per line.
class PlayStats {
  PlayStats(this._directory, {this.maxBytes = 512 * 1024});

  static final instance = PlayStats(appSupportDirPath);

  final String _directory;

  /// The older half is dropped beyond that.
  final int maxBytes;

  late final _file = File(path.join(_directory, 'play_stats.jsonl'));

  /// The one that is still going on, in case the app is closed.
  late final _pending = File(path.join(_directory, 'play_stats_pending.json'));
  bool _hasPending = false;

  /// One after another.
  Future<void> _last = Future.value();

  Future<T> _run<T>(Future<T> Function() action, T fallback) {
    final result = _last.then((_) async {
      try {
        return await action();
      } catch (e) {
        if (kDebugMode) debugPrint('PlayStats: $e');
        return fallback;
      }
    });
    _last = result;
    return result;
  }

  Future<void> checkpoint(PlaySession session) {
    if (session.isEmpty) return Future.value();
    final line = jsonEncode(session.toJson());
    return _run(() async {
      await _pending.writeAsString(line);
      _hasPending = true;
    }, null);
  }

  Future<void> add(PlaySession session) {
    final line = session.isEmpty ? null : jsonEncode(session.toJson());
    return _run(() async {
      if (_hasPending) {
        // It is of the same session.
        _hasPending = false;
        await _pending.delete();
      }
      if (line != null) await _append(line);
    }, null);
  }

  Future<void> _append(String line) async {
    await _file.writeAsString('$line\n', mode: .append);
    if (await _file.length() <= maxBytes) return;
    final lines = await _file.readAsLines();
    await _file.writeAsString(
      '${lines.skip(lines.length ~/ 2).join('\n')}\n',
    );
  }

  Future<List<Map<String, dynamic>>> read() => _run(() async {
    if (!_hasPending && await _pending.exists()) {
      // The app was closed meanwhile.
      final line = await _pending.readAsString();
      await _pending.delete();
      await _append(line);
    }
    if (!await _file.exists()) return [];
    final sessions = <Map<String, dynamic>>[];
    for (final line in await _file.readAsLines()) {
      try {
        sessions.add(jsonDecode(line) as Map<String, dynamic>);
      } catch (_) {
        // Not written completely.
      }
    }
    return sessions;
  }, []);

  Future<void> clear() => _run(() async {
    _hasPending = false;
    for (final file in [_file, _pending]) {
      if (await file.exists()) await file.delete();
    }
  }, null);
}
