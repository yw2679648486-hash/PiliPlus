import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:PiliPlus/tcp/live.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List _package(int operation, Object body) {
  final data = utf8.encode(jsonEncode(body));
  return Uint8List.fromList([
    ...PackageHeader(
      protocolVer: 0,
      operationCode: operation,
      seq: 1,
    ).toBytes(data.length),
    ...data,
  ]);
}

void main() {
  late HttpServer server;
  late List<WebSocket> sockets;
  late List<String> tokens;
  void Function(WebSocket socket, int count)? onAuth;

  setUp(() async {
    sockets = [];
    tokens = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.transform(WebSocketTransformer()).listen((socket) {
      sockets.add(socket);
      final count = sockets.length;
      socket.listen((data) {
        final body = jsonDecode(utf8.decode((data as List<int>).sublist(16)));
        tokens.add(body['key']);
        onAuth?.call(socket, count);
      });
    });
  });
  tearDown(() => server.close(force: true));

  LiveMessageStream create({
    Future<({String token, List<String> servers})?> Function()? onRefreshToken,
  }) => LiveMessageStream(
    streamToken: 'old',
    roomId: 1,
    uid: 0,
    servers: ['ws://127.0.0.1:${server.port}/sub'],
    onRefreshToken: onRefreshToken,
    reconnectDelay: const Duration(milliseconds: 10),
  );

  test('reconnects and keeps the listeners', () async {
    onAuth = (socket, count) {
      socket.add(_package(8, {'code': 0}));
      if (count == 1) {
        socket.close();
      } else {
        socket.add(_package(5, {'cmd': 'TEST'}));
      }
    };
    final received = Completer<dynamic>();
    final stream = create()
      ..addEventListener((obj) {
        if (obj['cmd'] == 'TEST') received.complete(obj);
      })
      ..init();
    expect(
      await received.future.timeout(const Duration(seconds: 5)),
      {'cmd': 'TEST'},
    );
    expect(sockets, hasLength(2));
    stream.close();
  });

  test('gets a new token when it is rejected again and again', () async {
    final accepted = Completer<void>();
    onAuth = (socket, count) {
      if (tokens.last == 'new') {
        accepted.complete();
      } else {
        socket.close();
      }
    };
    final stream = create(
      onRefreshToken: () async =>
          (token: 'new', servers: ['ws://127.0.0.1:${server.port}/sub']),
    )..init();
    await accepted.future.timeout(const Duration(seconds: 5));
    expect(tokens, ['old', 'old', 'old', 'new']);
    stream.close();
  });

  test('does not reconnect after being closed', () async {
    final authenticated = Completer<void>();
    onAuth = (_, _) => authenticated.complete();
    final stream = create()..init();
    await authenticated.future.timeout(const Duration(seconds: 5));
    stream.close();
    await Future.delayed(const Duration(milliseconds: 200));
    expect(sockets, hasLength(1));
  });

  test('a truncated package is not parsed', () {
    final header = PackageHeaderRes.fromBytesData(_package(5, {'a': 1}))!;
    expect(header.isWithin(header.totalSize), isTrue);
    expect(header.isWithin(header.totalSize - 1), isFalse);
    expect(PackageHeaderRes.fromBytesData(Uint8List(12)), isNull);
  });
}
