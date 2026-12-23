import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/services/logger.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class PackageHeader {
  final int protocolVer;
  final int operationCode;
  final int seq;

  @override
  String toString() {
    return 'PackageHeader{protocolVer: $protocolVer, operationCode: $operationCode, seq: $seq}';
  }

  const PackageHeader({
    required this.protocolVer,
    required this.operationCode,
    required this.seq,
  });

  Uint8List toBytes(int contentSize) {
    final bytes = ByteData(0x10)
      ..setInt32(0, 0x10 + contentSize, Endian.big)
      ..setInt16(4, 0x10, Endian.big)
      ..setInt16(6, protocolVer, Endian.big)
      ..setInt32(8, operationCode, Endian.big)
      ..setInt32(12, seq, Endian.big);
    return bytes.buffer.asUint8List();
  }
}

class PackageHeaderRes extends PackageHeader {
  PackageHeaderRes({
    required this.totalSize,
    required this.headerSize,
    required super.protocolVer,
    required super.operationCode,
    required super.seq,
  });
  final int totalSize;
  final int headerSize;

  /// Whether the package is complete in [length] bytes.
  bool isWithin(int length) =>
      headerSize > 0 && totalSize >= headerSize && totalSize <= length;

  static PackageHeaderRes? fromBytesData(Uint8List data) {
    if (data.length < 0x10) {
      logger.w('数据不足以解析PackageHeader');
      return null;
    }
    final byteData = ByteData.sublistView(data);

    final totalSize = byteData.getUint32(0, Endian.big);
    final headerSize = byteData.getUint16(4, Endian.big);
    final protocolVer = byteData.getUint16(6, Endian.big);
    final operationCode = byteData.getUint32(8, Endian.big);
    final seq = byteData.getUint32(12, Endian.big);

    return PackageHeaderRes(
      totalSize: totalSize,
      headerSize: headerSize,
      protocolVer: protocolVer,
      operationCode: operationCode,
      seq: seq,
    );
  }

  @override
  String toString() {
    return 'PackageHeaderRes{totalSize: $totalSize, headerSize: $headerSize, protocolVer: $protocolVer, operationCode: $operationCode, seq: $seq}';
  }
}

abstract class Message {
  String toJsonStr();
}

class AuthMessage implements Message {
  int roomid;
  int uid;
  int protover;
  String platform;
  int type;
  String key;

  AuthMessage({
    required this.roomid,
    required this.uid,
    required this.protover,
    required this.platform,
    required this.type,
    required this.key,
  });

  @override
  String toJsonStr() {
    final message = {
      'roomid': roomid,
      'uid': uid,
      'protover': protover,
      'platform': platform,
      'type': type,
      'key': key,
    };
    return jsonEncode(message);
  }
}

abstract class AbstractPackage<T> {
  PackageHeader header;
  T body;
  Uint8List marshal();
  AbstractPackage({required this.header, required this.body});
}

//认证包
class AuthPackage extends AbstractPackage<Message> {
  AuthPackage({required super.header, required super.body});

  @override
  Uint8List marshal() {
    final json = utf8.encode(body.toJsonStr());
    final buffer = BytesBuilder()
      ..add(header.toBytes(json.length))
      ..add(json);
    return buffer.toBytes();
  }
}

//心跳包
class HeartbeatPackage extends AbstractPackage<dynamic> {
  HeartbeatPackage({required super.header, super.body});

  @override
  Uint8List marshal() {
    return header.toBytes(0);
  }
}

class LiveMessageStream {
  String streamToken;
  int roomId, uid;
  List<String> servers;
  final List<void Function(dynamic obj)> _eventListeners = [];
  LiveMessageStream({
    required this.streamToken,
    required this.roomId,
    required this.uid,
    required this.servers,
    this.onRefreshToken,
    this.reconnectDelay = const Duration(seconds: 1),
  });

  /// Fetches a new token and server list after several failed attempts.
  final Future<({String token, List<String> servers})?> Function()?
  onRefreshToken;

  /// The delay before the first reconnection, doubled for each further one.
  final Duration reconnectDelay;
  static const _maxReconnectDelay = Duration(seconds: 30);
  static const _refreshTokenAfter = 3;

  /// Heartbeats are answered every 30s.
  static const _silenceTimeout = Duration(seconds: 75);

  static final _zlib = ZLibDecoder();

  bool _active = true;
  WebSocketChannel? _channel;
  StreamSubscription? _socketSubscription;
  Timer? _timer;
  Timer? _reconnectTimer;

  /// Connections in a row that failed or were closed before authentication.
  int _failures = 0;
  DateTime _lastReceived = DateTime.now();
  static const String logTag = "LiveStreamService";

  Future<void> init() async {
    final authPackage = AuthPackage(
      header: const PackageHeader(
        protocolVer: 1,
        operationCode: 7,
        seq: 1,
      ),
      body: AuthMessage(
        roomid: roomId,
        uid: uid,
        protover: 3,
        platform: 'web',
        type: 2,
        key: streamToken,
      ),
    );

    // final marshaledData = authPackage.marshal();
    // logger.d(marshaledData);
    try {
      Future<WebSocketChannel> getSocket() async {
        for (final server in servers) {
          try {
            final channel = WebSocketChannel.connect(Uri.parse(server));
            await channel.ready.timeout(const Duration(seconds: 10));
            return channel;
          } catch (_) {
            if (!_active) break;
          }
        }
        throw Exception("all servers connect failed");
      }

      final channel = await getSocket();
      if (!_active) {
        if (kDebugMode) logger.i("$logTag init inactive $hashCode");
        channel.sink.close();
        close();
        return;
      }
      _channel = channel;
      _lastReceived = DateTime.now();
      // logger
      //   ..d('$logTag ===> TCP连接建立')
      //   ..d('$logTag ===> 发送认证包');
      _socketSubscription = _channel?.stream.listen(
        onData,
        onDone: _reconnect,
        onError: (_) => _reconnect(),
      );
      _channel?.sink.add(authPackage.marshal());
    } catch (e) {
      if (!_active) return;
      if (_failures == 0) SmartDialog.showToast("弹幕连接失败，正在重试: $e");
      _reconnect();
    }
  }

  void _disconnect() {
    _timer?.cancel();
    _timer = null;
    _socketSubscription?.cancel();
    _socketSubscription = null;
    _channel?.sink.close();
    _channel = null;
  }

  void _reconnect() {
    if (!_active || _reconnectTimer != null) return;
    _disconnect();
    final delay = reconnectDelay * (1 << _failures.clamp(0, 5));
    _failures++;
    _reconnectTimer = Timer(
      delay > _maxReconnectDelay ? _maxReconnectDelay : delay,
      () async {
        if (_failures >= _refreshTokenAfter && onRefreshToken != null) {
          try {
            if (await onRefreshToken!() case final info?) {
              streamToken = info.token;
              servers = info.servers;
            }
          } catch (_) {}
        }
        _reconnectTimer = null;
        if (_active) init();
      },
    );
  }

  @pragma('vm:notify-debugger-on-exception')
  void _processingData(Uint8List data) {
    try {
      final subHeader = PackageHeaderRes.fromBytesData(data);
      if (subHeader != null && subHeader.isWithin(data.length)) {
        if (_eventListeners.isNotEmpty) {
          final msgBody = jsonDecode(
            utf8.decode(
              Uint8List.sublistView(
                data,
                subHeader.headerSize,
                subHeader.totalSize,
              ),
            ),
          );
          for (final f in _eventListeners) {
            f(msgBody);
          }
        }
        if (subHeader.totalSize < data.length) {
          _processingData(Uint8List.sublistView(data, subHeader.totalSize));
        }
      }
    } catch (_) {}
  }

  Future<void> _heartBeat() async {
    if (!_active) {
      if (kDebugMode) logger.i("$logTag init heartBeat inactive $hashCode");
      close();
      return;
    }
    if (kDebugMode) logger.i("$logTag 直播间信息流认证成功 $hashCode");
    _failures = 0;
    int heartBeatCount = 1;
    _timer ??= Timer.periodic(const Duration(seconds: 30), (timer) {
      if (!_active) {
        if (kDebugMode) logger.i("$logTag heartBeat inactive $hashCode");
        timer.cancel();
        close();
        return;
      }
      if (DateTime.now().difference(_lastReceived) > _silenceTimeout) {
        // The connection is gone, e.g. after the app has been suspended.
        _reconnect();
        return;
      }
      if (kDebugMode) logger.i("$logTag heartBeat $hashCode");
      final package = HeartbeatPackage(
        header: PackageHeader(
          protocolVer: 1,
          operationCode: 2,
          seq: heartBeatCount,
        ),
      );
      try {
        _channel?.sink.add(package.marshal());
      } catch (_) {
        timer.cancel();
      }
      heartBeatCount++;
    });
  }

  void addEventListener(void Function(dynamic) func) {
    _eventListeners.add(func);
  }

  @pragma('vm:notify-debugger-on-exception')
  void onData(dynamic data) {
    _lastReceived = DateTime.now();
    final header = PackageHeaderRes.fromBytesData(data as Uint8List);
    if (header != null) {
      //心跳包回复不用处理
      if (header.operationCode == 3) return;
      if (header.operationCode == 8) {
        _heartBeat();
      }
      final List<int> decompressedData;
      try {
        switch (header.protocolVer) {
          case 0:
          case 1:
            _processingData(data);
            return;
          case 2:
            decompressedData = _zlib.convert(Uint8List.sublistView(data, 0x10));
            break;
          case 3:
            decompressedData = Request.brotli.convert(
              Uint8List.sublistView(data, 0x10),
            );
          //debugPrint('Body: ${utf8.decode()}');
          default:
            return;
        }
        _processingData(
          decompressedData is Uint8List
              ? decompressedData
              : Uint8List.fromList(decompressedData),
        );
      } catch (_) {}
    }
  }

  void close() {
    _active = false;
    if (kDebugMode) logger.i("$logTag close $hashCode");
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _eventListeners.clear();
    _disconnect();
  }
}
