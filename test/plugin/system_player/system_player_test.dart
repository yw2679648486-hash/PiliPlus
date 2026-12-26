import 'dart:io';

import 'package:PiliPlus/plugin/system_player/hls_server.dart';
import 'package:PiliPlus/plugin/system_player/system_player.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel(SystemPlayer.viewType);
  late List<MethodCall> calls;

  setUp(() {
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  });

  Future<void> send(Map<String, Object?> event) =>
      messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall('onEvent', event)),
        (_) {},
      );

  Future<int> idOf(SystemPlayer player) async {
    // Told to the native side when it is closed.
    player.dispose();
    await Future<void>.delayed(Duration.zero);
    return (calls.removeLast().arguments as Map)['id'] as int;
  }

  test('takes events of its own only, and none once it is closed', () async {
    final last = await idOf(SystemPlayer());
    final old = SystemPlayer(), player = SystemPlayer();
    final id = last + 2;

    await send({'id': id - 1, 'ready': true});
    await send({'id': id - 1, 'position': 500});
    expect(old.position.value, Duration.zero);
    expect(player.position.value, Duration.zero);

    await send({
      'id': id,
      'ready': true,
      'playing': true,
      'buffering': false,
      'width': 1920,
      'height': 1080,
      'duration': 60000,
    });
    expect(player.state.value.isReady, isTrue);
    expect(player.state.value.width, 1920);
    expect(player.state.value.duration, const Duration(minutes: 1));

    await send({'id': id, 'position': 1500});
    expect(player.position.value, const Duration(milliseconds: 1500));

    old.dispose();
    await send({'id': id, 'position': 2000});
    expect(player.position.value, const Duration(seconds: 2));

    player.dispose();
    await send({'id': id, 'position': 3000});
  });

  test('starts again after the end', () async {
    final id = await idOf(SystemPlayer()) + 1;
    final player = SystemPlayer();
    addTearDown(player.dispose);
    await send({'id': id, 'ready': true, 'playing': true, 'buffering': false});
    await send({'id': id, 'ended': true});
    // Reported right after the end.
    await send({'id': id, 'ready': true, 'playing': false});
    expect(player.state.value.isEnded, isTrue);

    await player.play();
    expect([for (final call in calls) call.method], ['seek', 'play']);
    expect((calls.first.arguments as Map)['position'], 0);
    await send({'id': id, 'playing': true});
    expect(player.state.value.isEnded, isFalse);
  });

  test('tells if the video can not be loaded', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) {
        request.response.statusCode = HttpStatus.forbidden;
        request.response.close();
      });
      final player = SystemPlayer();
      addTearDown(player.dispose);
      await player.open(
        video: DashTrack(
          url: 'http://127.0.0.1:${server.port}/a.m4s',
          codecs: 'avc1.640032',
          bandwidth: 1,
          initEnd: 10,
          indexEnd: 20,
        ),
        audio: null,
        position: const Duration(minutes: 5),
      );
      expect(player.state.value.error, contains('403'));
      expect(calls, isEmpty);
      // The other player goes on from there.
      expect(player.position.value, const Duration(minutes: 5));
    }, _RealHttp());
  });

  test('keeps the start until it is ready', () async {
    final id = await idOf(SystemPlayer()) + 1;
    final player = SystemPlayer();
    addTearDown(player.dispose);
    player.position.value = const Duration(minutes: 5);
    await send({'id': id, 'position': 0});
    expect(player.position.value, const Duration(minutes: 5));

    await send({'id': id, 'ready': true});
    await send({'id': id, 'position': 300100});
    expect(player.position.value, const Duration(milliseconds: 300100));

    // Broke off.
    await send({'id': id, 'ready': false, 'error': 'x'});
    await send({'id': id, 'position': 0});
    expect(player.position.value, const Duration(milliseconds: 300100));
  });
}

/// The test framework answers every request itself otherwise.
class _RealHttp extends HttpOverrides {}
