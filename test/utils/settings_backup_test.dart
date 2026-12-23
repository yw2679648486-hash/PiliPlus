import 'dart:convert';
import 'dart:io';

import 'package:PiliPlus/utils/json_file_handler.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

void main() {
  late Directory dir;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('piliplus-settings-');
    Hive.init(dir.path);
    GStorage.setting = await Hive.openBox('setting');
    GStorage.video = await Hive.openBox('video');
  });
  setUp(() async {
    await GStorage.setting.clear();
    await GStorage.video.clear();
    await GStorage.setting.putAll({'a': 1, 'b': 2, 'webdavPassword': 'secret'});
    await GStorage.video.putAll({'v': 1});
  });
  tearDownAll(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test(
    'the export has no password, the import keeps the current one',
    () async {
      final data = GStorage.exportAllSettings();
      expect(data, isNot(contains('secret')));
      await GStorage.setting.put('a', 5);
      await GStorage.setting.put('c', 3);
      await GStorage.importAllSettings(data);
      expect(GStorage.setting.toMap(), {
        'a': 1,
        'b': 2,
        'webdavPassword': 'secret',
      });
    },
  );

  test('a password in an old backup is still restored', () async {
    await GStorage.importAllJsonSettings({
      'setting': {'webdavPassword': 'old'},
      'video': {},
    });
    expect(GStorage.setting.toMap(), {'webdavPassword': 'old'});
    expect(GStorage.video.toMap(), isEmpty);
  });

  test('invalid data changes nothing', () async {
    final before = GStorage.setting.toMap();
    for (final data in [
      <String, dynamic>{},
      {'setting': {}, 'video': null},
      {
        'setting': {'a': Object()},
        'video': {},
      },
    ]) {
      await expectLater(
        GStorage.importAllJsonSettings(data),
        throwsA(anything),
      );
      expect(GStorage.setting.toMap(), before);
      expect(GStorage.video.toMap(), {'v': 1});
    }
  });

  test('trimming the log keeps the latest complete lines', () async {
    final file = File('${dir.path}/log.json');
    final lines = [
      for (var i = 0; i < 100; i++) jsonEncode({'i': i}),
    ];
    file.writeAsStringSync('${lines.join('\n')}\n');
    var raf = await file.open(mode: FileMode.writeOnlyAppend);
    raf = await JsonFileHandler.trimLog(raf, keep: 95);
    await raf.writeString('${jsonEncode({'i': 100})}\n');
    await raf.close();
    final kept = file.readAsLinesSync().map((e) => jsonDecode(e)['i']).toList();
    expect(kept.last, 100);
    expect(kept.length, inInclusiveRange(8, 11));
    expect(kept, [for (var i = 101 - kept.length; i <= 100; i++) i]);
  });
}
