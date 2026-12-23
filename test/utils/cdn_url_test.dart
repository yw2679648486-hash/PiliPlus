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

  test('a relay is preferred over Akamai', () {
    final url = VideoUtils.getCdnUrl([akamai, mcdn]);
    expect(Uri.parse(url).queryParameters['url'], mcdn);
  });

  test('Akamai is kept intact when there is nothing else', () {
    for (final service in CDNService.values) {
      expect(
        VideoUtils.getCdnUrl([akamai], defaultCDNService: service),
        akamai,
      );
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
    expect(CDNService.describe(cosov), CDNService.cosov.desc);
    expect(CDNService.describe(mcdn), 'example');
    expect(CDNService.describe(''), '未知');
  });
}
