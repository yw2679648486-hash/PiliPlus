import 'dart:io';

import 'package:PiliPlus/utils/global_data.dart';
import 'package:PiliPlus/utils/image_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('piliplus-image-');
    Hive.init(dir.path);
    GStorage.setting = await Hive.openBox('setting');
    GStorage.localCache = await Hive.openBox('localCache');
  });
  setUp(() => GlobalData().imgQuality = 10);
  tearDownAll(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  const src = 'http://i0.hdslb.com/bfs/archive/a.jpg';

  test('without a size as before', () {
    expect(
      ImageUtils.thumbnailUrl(src),
      'https://i0.hdslb.com/bfs/archive/a.jpg@10q.webp',
    );
    expect(
      ImageUtils.thumbnailUrl(src, quality: 60, width: double.infinity),
      'https://i0.hdslb.com/bfs/archive/a.jpg@60q.webp',
    );
  });

  test('no larger than needed, and sharp enough', () {
    expect(
      ImageUtils.thumbnailUrl(src, width: 480, height: 300),
      'https://i0.hdslb.com/bfs/archive/a.jpg@480w_300h_1e_75q.webp',
    );
    expect(
      ImageUtils.thumbnailUrl(src, width: 481, height: 300.6),
      'https://i0.hdslb.com/bfs/archive/a.jpg@480w_300h_1e_75q.webp',
    );
    expect(
      ImageUtils.thumbnailUrl(src, width: 500),
      'https://i0.hdslb.com/bfs/archive/a.jpg@600w_75q.webp',
    );
    GlobalData().imgQuality = 90;
    expect(
      ImageUtils.thumbnailUrl(src, width: 100, height: 100),
      'https://i0.hdslb.com/bfs/archive/a.jpg@144w_144h_1e_90q.webp',
    );
  });

  test('the original size where nothing can be saved', () {
    expect(
      ImageUtils.thumbnailUrl(src, width: 2000, height: 100),
      endsWith('a.jpg@10q.webp'),
    );
    expect(
      ImageUtils.thumbnailUrl('$src@300w', width: 100, height: 100),
      endsWith('a.jpg@300w_10q.webp'),
    );
    expect(
      ImageUtils.thumbnailUrl(
        src.replaceAll('jpg', 'gif'),
        width: 100,
        height: 100,
      ),
      endsWith('a.gif@10q.webp'),
    );
    expect(
      ImageUtils.thumbnailUrl(src, quality: 100, width: 100, height: 100),
      'https://i0.hdslb.com/bfs/archive/a.jpg',
    );
  });

  test('the one shown last is known', () {
    final url = ImageUtils.thumbnailUrl('$src?1', width: 480, height: 300);
    expect(ImageUtils.shownUrl('$src?1'), url);
    expect(ImageUtils.shownUrl('$src?2'), isNull);
  });
}
