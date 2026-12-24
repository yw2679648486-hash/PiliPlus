import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:PiliPlus/utils/video_utils.dart';
import 'package:flutter/foundation.dart';

/// Lets the player use Akamai, which refuses requests for "everything from
/// here on", the only ones that mpv sends. This server on the device asks for
/// one part after the other instead.
class RangeRelay {
  RangeRelay({
    @visibleForTesting this.partSize = 4 * 1024 * 1024,
    @visibleForTesting this.timeout = const Duration(seconds: 8),
  });

  static final instance = RangeRelay();

  final int partSize;
  final Duration timeout;

  HttpServer? _server;
  int _port = 0;
  Future<bool>? _starting;
  final _client = HttpClient()
    ..autoUncompress = false
    ..connectionTimeout = const Duration(seconds: 8);

  /// Only these addresses can be asked for.
  final _urls = <String, ({Uri url, bool grpc})>{};
  final _random = math.Random.secure();

  static const _maxUrls = 200;
  static const _maxRetries = 3;

  static bool isRelayed(String url) =>
      Uri.tryParse(url)?.host == InternetAddress.loopbackIPv4.address;

  /// The address for the player, `null` if there is no server.
  ///
  /// [grpc] tells how to ask for it, see [playerHeaders].
  Future<String?> relay(String url, {bool grpc = false}) async {
    if (!await ensureRunning()) return null;
    final target = (url: Uri.parse(url), grpc: grpc);
    var id = _urls.entries.where((e) => e.value == target).firstOrNull?.key;
    if (id == null) {
      id = [
        for (var i = 0; i < 4; i++)
          _random.nextInt(1 << 32).toRadixString(16).padLeft(8, '0'),
      ].join();
      _urls[id] = target;
      if (_urls.length > _maxUrls) _urls.remove(_urls.keys.first);
    }
    final deadline = VideoUtils.getPlayUrlDeadline([url]);
    return Uri(
      scheme: 'http',
      host: InternetAddress.loopbackIPv4.address,
      port: _port,
      path: id,
      queryParameters: deadline == null
          ? null
          // So that it is known when it expires.
          : {'deadline': '${deadline.millisecondsSinceEpoch ~/ 1000}'},
    ).toString();
  }

  /// What [url] stands for if it is one of this server.
  String? originalOf(String url) => isRelayed(url)
      ? _urls[Uri.parse(url).pathSegments.firstOrNull]?.url.toString()
      : null;

  /// iOS takes the socket away while the app is suspended.
  Future<bool> ensureRunning() =>
      _starting ??= _ensureRunning().whenComplete(() => _starting = null);

  Future<bool> _ensureRunning() async {
    final old = _server;
    if (old != null) {
      try {
        final socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          _port,
          timeout: const Duration(milliseconds: 300),
        );
        socket.destroy();
        return true;
      } catch (_) {
        _server = null;
        unawaited(old.close(force: true).catchError((_) {}));
      }
    }
    // The same port if possible, the player may still be using it.
    for (final port in {_port, 0}) {
      try {
        final server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          port,
        );
        server.listen(_handle, onError: (_) {});
        _server = server;
        _port = server.port;
        return true;
      } catch (e) {
        if (kDebugMode) debugPrint('RangeRelay: $e');
      }
    }
    return false;
  }

  @visibleForTesting
  Future<void> close({bool keepPort = false}) async {
    await _server?.close(force: true);
    if (!keepPort) _server = null;
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response..bufferOutput = false;
    final target = _urls[request.uri.pathSegments.firstOrNull];
    final range = RegExp(
      r'^bytes=(\d+)-(\d*)$',
    ).firstMatch(request.headers.value(HttpHeaders.rangeHeader) ?? 'bytes=0-');
    if (target == null || range == null || request.method != 'GET') {
      response.statusCode = target == null
          ? HttpStatus.notFound
          : HttpStatus.badRequest;
      return response.close().then((_) {}, onError: (_) {});
    }

    final (userAgent, referer) = playerHeaders(target.grpc);
    var position = int.parse(range.group(1)!);
    final last = int.tryParse(range.group(2)!);
    int? end;
    var retries = 0;
    var isClosed = false;
    unawaited(
      response.done
          .then((_) {}, onError: (_) {})
          .whenComplete(
            () => isClosed = true,
          ),
    );

    while (!isClosed && (end == null || position <= end)) {
      try {
        final partEnd = [
          position + partSize - 1,
          ?last,
          ?end,
        ].reduce(math.min);
        final upstream = await _client.getUrl(target.url);
        upstream.headers
          ..set(HttpHeaders.userAgentHeader, userAgent)
          ..set(HttpHeaders.rangeHeader, 'bytes=$position-$partEnd');
        if (referer != null) {
          upstream.headers.set(HttpHeaders.refererHeader, referer);
        }
        final part = await upstream.close().timeout(timeout);
        final size = int.tryParse(
          part.headers.value(HttpHeaders.contentRangeHeader)?.split('/').last ??
              '',
        );
        if (part.statusCode != HttpStatus.partialContent || size == null) {
          await part.listen((_) {}).cancel();
          if (end != null) throw HttpException('${part.statusCode}');
          response.statusCode = part.statusCode ~/ 100 == 2
              ? HttpStatus.badGateway
              : part.statusCode;
          // Downloads tell from it whether they are complete.
          if (part.headers.value(HttpHeaders.contentRangeHeader)
              case final contentRange?) {
            response.headers.set(HttpHeaders.contentRangeHeader, contentRange);
          }
          await response.close();
          return;
        }
        if (end == null) {
          end = last == null ? size - 1 : math.min(last, size - 1);
          response
            ..statusCode = HttpStatus.partialContent
            ..contentLength = end - position + 1
            ..headers.contentType = ContentType('video', 'mp4')
            ..headers.set(HttpHeaders.acceptRangesHeader, 'bytes')
            ..headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $position-$end/$size',
            );
        }
        await for (final data in part.timeout(timeout)) {
          response.add(data);
          // Not faster than the player takes it.
          await response.flush();
          if (isClosed) return;
          position += data.length;
          retries = 0;
        }
      } catch (e) {
        if (isClosed) return;
        if (kDebugMode) debugPrint('RangeRelay: $e');
        if (++retries > _maxRetries) break;
        await Future.delayed(Duration(milliseconds: 200 * retries));
      }
    }

    if (isClosed) return;
    if (end == null) response.statusCode = HttpStatus.badGateway;
    // Fails if it isn't complete, which ends the connection.
    await response.close().then((_) {}, onError: (_) {});
  }
}
