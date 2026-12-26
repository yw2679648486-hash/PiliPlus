import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:PiliPlus/plugin/system_player/hls_server.dart';
import 'package:PiliPlus/utils/video_utils.dart' show playerHeaders;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

@immutable
class SystemPlayerState {
  const SystemPlayerState({
    this.isReady = false,
    this.isPlaying = false,
    this.isBuffering = true,
    this.isEnded = false,
    this.isInPip = false,
    this.duration = Duration.zero,
    this.width = 0,
    this.height = 0,
    this.error,
  });

  final bool isReady;

  /// Or about to, once enough is loaded.
  final bool isPlaying;
  final bool isBuffering;
  final bool isEnded;
  final bool isInPip;
  final Duration duration;
  final int width;
  final int height;
  final String? error;
}

/// AVPlayer, implemented in `ios/Runner/SystemPlayerPlugin.swift`.
///
/// Decoding, scaling and showing the picture are up to the system. There is
/// only one at a time.
class SystemPlayer {
  SystemPlayer() : _id = ++_lastId {
    _current = this;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onEvent') _current?._onEvent(call.arguments as Map);
    });
  }

  static const viewType = 'com.example.piliplus/system_player';
  static const _channel = MethodChannel(viewType);
  static int _lastId = 0;
  static SystemPlayer? _current;

  final int _id;
  HlsServer? _server;
  int _request = 0;
  bool _isDisposed = false;

  final state = ValueNotifier(const SystemPlayerState());

  /// Changes about 10 times a second.
  final position = ValueNotifier(Duration.zero);

  /// Whatever was opened before is closed.
  Future<void> open({
    required DashTrack video,
    required DashTrack? audio,
    Duration position = Duration.zero,
    double rate = 1,
    bool autoPip = false,
  }) async {
    final (userAgent, referer) = playerHeaders(false);
    // Whoever leaves before it plays, or because it can't, goes on from here.
    this.position.value = position;
    state.value = SystemPlayerState(isInPip: state.value.isInPip);
    final request = ++_request;
    try {
      final server = await HlsServer.start(
        video: video,
        audio: audio,
        read: (url, length) => _readStart(url, length, userAgent, referer),
      );
      if (_isDisposed || request != _request) {
        server.close().ignore();
        return;
      }
      _server?.close().ignore();
      _server = server;
      await _channel.invokeMethod('open', {
        'id': _id,
        'url': server.url,
        'headers': {'User-Agent': userAgent, 'Referer': ?referer},
        'position': position.inMilliseconds,
        'autoPip': autoPip,
      });
      if (rate != 1) await setRate(rate);
      await play();
    } catch (e) {
      if (!_isDisposed && request == _request) {
        state.value = SystemPlayerState(error: '$e');
      }
    }
  }

  static Future<Uint8List> _readStart(
    String url,
    int length,
    String userAgent,
    String? referer,
  ) async {
    final client = HttpClient()
      ..userAgent = userAgent
      ..connectionTimeout = const Duration(seconds: 8);
    try {
      return await () async {
        final request = await client.getUrl(Uri.parse(url));
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-${length - 1}');
        if (referer != null) {
          request.headers.set(HttpHeaders.refererHeader, referer);
        }
        final response = await request.close();
        // Not the whole file.
        if (response.statusCode != HttpStatus.partialContent) {
          throw HttpException('HTTP ${response.statusCode}');
        }
        final builder = BytesBuilder(copy: false);
        await response.forEach(builder.add);
        return builder.takeBytes();
      }().timeout(const Duration(seconds: 15));
    } finally {
      client.close(force: true);
    }
  }

  void _onEvent(Map event) {
    if (event['id'] != _id || _isDisposed) return;
    if (event['position'] case final int ms) {
      // It is 0 until then, wherever it is going to start.
      if (state.value.isReady) position.value = Duration(milliseconds: ms);
      return;
    }
    final old = state.value;
    state.value = SystemPlayerState(
      isReady: event['ready'] as bool? ?? old.isReady,
      isPlaying: event['playing'] as bool? ?? old.isPlaying,
      isBuffering: event['buffering'] as bool? ?? old.isBuffering,
      // Until it goes on, e.g. after seeking.
      isEnded:
          event['ended'] as bool? ?? (old.isEnded && event['playing'] != true),
      duration: switch (event['duration']) {
        final int ms => Duration(milliseconds: ms),
        _ => old.duration,
      },
      isInPip: event['pip'] as bool? ?? old.isInPip,
      width: event['width'] as int? ?? old.width,
      height: event['height'] as int? ?? old.height,
      error: event['error'] as String? ?? old.error,
    );
  }

  Future<void> _invoke(String method, [Map<String, Object?>? args]) async {
    if (!_isDisposed) await _channel.invokeMethod<void>(method, args);
  }

  Future<void> play() async {
    if (state.value.isEnded) await seek(Duration.zero);
    await _invoke('play');
  }

  Future<void> pause() => _invoke('pause');

  Future<void> setRate(double rate) => _invoke('setRate', {'rate': rate});

  Future<void> seek(Duration position) {
    this.position.value = position;
    return _invoke('seek', {'position': position.inMilliseconds});
  }

  /// Shows it in a small window above other apps, or not any more.
  Future<void> togglePip() => _invoke('pip');

  /// What the system tells about playback.
  Future<Map?> info() async =>
      _isDisposed ? null : await _channel.invokeMethod<Map>('info');

  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    if (_current == this) _current = null;
    _channel.invokeMethod<void>('close', {'id': _id}).ignore();
    _server?.close().ignore();
    state.dispose();
    position.dispose();
  }
}
