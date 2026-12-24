import 'package:PiliPlus/models/common/video/cdn_type.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const cosov =
      'https://upos-sz-mirrorcosov.bilivideo.com/upgcxcode/01/video.m4s'
      '?os=cosovbv&upsig=cosov-signature';
  const akamai =
      'https://upos-hz-mirrorakam.akamaized.net/upgcxcode/01/video.m4s'
      '?os=akam&upsig=akamai-signature&hdnts=exp%3D123~hmac%3Dabc&x=one%2btwo';
  const mcdn = 'https://example.mcdn.bilivideo.cn:4483/v1/resource/video.m4s';

  setUp(() {
    VideoUtils.cdnService = CDNService.akamai;
    VideoUtils.disableAudioCDN = false;
  });

  test('Akamai is avoided whatever the setting and the order', () {
    for (final service in CDNService.values) {
      for (final urls in [
        [akamai, cosov],
        [cosov, akamai],
      ]) {
        for (final isAudio in [false, true]) {
          final url = VideoUtils.getCdnUrl(
            urls,
            defaultCDNService: service,
            isAudio: isAudio,
          );
          expect(url, isNot(contains('akam')), reason: '$service $urls');
          expect(url, contains('upsig=cosov-signature'));
        }
      }
    }
  });

  test('Akamai setting plays the other mirror without changing it', () {
    expect(VideoUtils.getCdnUrl([akamai, cosov]), cosov);
    expect(VideoUtils.getCdnUrl([mcdn, akamai, cosov]), cosov);
  });

  test('Akamai is moved to a mirror rather than using other hosts', () {
    final uri = Uri.parse(VideoUtils.getCdnUrl([mcdn, akamai]));
    expect(uri.host, CDNService.cosov.host);
    expect(uri.queryParameters['upsig'], 'akamai-signature');
  });

  test('the port of the original host is not kept', () {
    final uri = Uri.parse(
      VideoUtils.getCdnUrl([
        'http://xy1x2x3x4xy.mcdn.bilivideo.cn:4483/upgcxcode/01/v.m4s?os=mcdn',
      ], defaultCDNService: CDNService.cosov),
    );
    expect(uri.origin, 'https://${CDNService.cosov.host}');
  });

  test('Akamai is replaced even when there is nothing else', () {
    final original = Uri.parse(akamai);
    for (final service in CDNService.values) {
      final uri = Uri.parse(
        VideoUtils.getCdnUrl([akamai], defaultCDNService: service),
      );
      expect(uri.host, isNot(original.host));
      expect(
        uri.host,
        service == CDNService.akamai || service.host == null
            ? CDNService.cosov.host
            : service.host,
      );
      expect(uri.path, original.path);
      expect(uri.queryParameters, original.queryParameters);
    }
  });

  test('disabled audio CDN keeps the original audio mirror', () {
    VideoUtils.disableAudioCDN = true;
    expect(
      VideoUtils.getCdnUrl(
        [akamai, cosov],
        defaultCDNService: CDNService.ali,
        isAudio: true,
      ),
      cosov,
    );
  });

  test('base and backup selection retain their existing behavior', () {
    expect(
      VideoUtils.getCdnUrl([
        mcdn,
        cosov,
        akamai,
      ], defaultCDNService: CDNService.baseUrl),
      mcdn,
    );
    expect(
      VideoUtils.getCdnUrl([
        mcdn,
        cosov,
        akamai,
      ], defaultCDNService: CDNService.backupUrl),
      cosov,
    );
  });

  test('other configured mirrors retain their existing behavior', () {
    expect(
      VideoUtils.getCdnUrl([cosov, akamai], defaultCDNService: CDNService.ali),
      Uri.parse(cosov).replace(host: CDNService.ali.host).toString(),
    );
  });

  test('Akamai hostname must match exactly', () {
    const lookalike =
        'https://upos-hz-mirrorakam.akamaized.net.example.com/video.m4s';
    expect(VideoUtils.getCdnUrl([lookalike]), lookalike);
    expect(VideoUtils.getCdnUrl([lookalike, cosov]), cosov);
  });

  test('the automatic choice falls back to the URL of Bilibili', () {
    expect(
      VideoUtils.getCdnUrl(
        [akamai, cosov],
        defaultCDNService: CDNService.auto,
      ),
      cosov,
    );
  });

  test('names the line of a URL', () {
    for (final (url, description, label, name) in [
      (cosov, '腾讯云海外 cosov', '腾讯云海外 cosov', 'cosov'),
      (
        cosov.replaceFirst('cosov', '08h'),
        '华为云 08h',
        '华为云 08h',
        '08h',
      ),
      (akamai, 'Akamai海外', 'Akamai海外', 'akamai'),
      ('http://127.0.0.1:1/x', 'Akamai海外（本机中转）', 'Akamai海外', 'akamai'),
      (mcdn, 'B站就近节点（mcdn.bilivideo.cn）', 'B站就近节点', 'example'),
      (
        'https://b-baaa9.edge.example.cn/v',
        'B站就近节点（edge.example.cn）',
        'B站就近节点',
        'b-baaa9',
      ),
      (
        'https://cn-hk-eq-01-02.bilivideo.com/v',
        'B站就近节点（cn-hk-eq-01-02）',
        'B站就近节点',
        'cn-hk-eq-01-02',
      ),
      ('https://1.2.3.4:480/v', 'B站就近节点（1.2.3.4）', 'B站就近节点', '1'),
      ('', '未知', '未知', '未知'),
    ]) {
      expect(CDNService.describe(url), description);
      expect(CDNService.labelOf(url), label);
      expect(CDNService.shortNameOf(url), name);
    }
  });
}
