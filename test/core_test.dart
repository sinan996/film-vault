import 'package:film_vault/core/adblock.dart';
import 'package:film_vault/core/m3u8_filter.dart';
import 'package:film_vault/core/tvbox_config.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AdBlocker', () {
    test('命中内置广告域名及其子域名', () {
      final b = AdBlocker(const []);
      expect(b.isBlockedUrl('https://www.googlesyndication.com/x.js'), isTrue);
      expect(b.isBlockedUrl('https://cdn.example.com/movie.ts'), isFalse);
    });

    test('命中配置自带 ads', () {
      final b = AdBlocker(const ['ads.example.cn']);
      expect(b.isBlockedUrl('https://sub.ads.example.cn/a'), isTrue);
    });
  });

  group('TvBoxConfigParser', () {
    test('解析 sites/ads/parses，容忍注释与 ext 对象', () {
      const raw = '''
      {
        // 注释行
        "spider": "https://x/spider.jar",
        "sites": [
          {"key":"a","name":"站A","type":1,"api":"https://a/api.php/provide/vod/"},
          {"key":"b","name":"站B","type":3,"api":"csp_X","ext":{"token":"1"}}
        ],
        "parses": [{"name":"解析1","url":"https://p/?url="}],
        "lives": [{"name":"直播","url":"https://l/m.m3u"}],
        "ads": ["ads.example.cn"]
      }
      ''';
      final cfg = TvBoxConfigParser.parse(raw);
      expect(cfg.sites.length, 2);
      expect(cfg.cmsSites.length, 1);
      expect(cfg.cmsSites.first.name, '站A');
      expect(cfg.sites[1].ext, contains('token'));
      expect(cfg.parseNames, ['解析1']);
      expect(cfg.liveCount, 1);
      expect(cfg.ads, ['ads.example.cn']);
    });
  });

  group('M3u8Filter', () {
    final base = Uri.parse('https://cdn.example.com/vod/movie/index.m3u8');

    test('剔除广告域名分片与贴片短区块，相对地址转绝对', () {
      const src = '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:10
#EXT-X-MEDIA-SEQUENCE:0
#EXTINF:8.0,
seg_0001.ts
#EXTINF:8.0,
seg_0002.ts
#EXT-X-DISCONTINUITY
#EXTINF:5.0,
https://ads.example.cn/ad/promo_01.ts
#EXTINF:5.0,
https://ads.example.cn/ad/promo_02.ts
#EXT-X-DISCONTINUITY
#EXTINF:8.0,
seg_0003.ts
#EXT-X-ENDLIST
''';
      final filter = M3u8Filter(adBlocker: AdBlocker(const []));
      final r = filter.clean(src, base);
      expect(r.totalSegments, 5);
      expect(r.removedSegments, 2);
      expect(r.content, contains('https://cdn.example.com/vod/movie/seg_0001.ts'));
      expect(r.content, isNot(contains('ads.example.cn')));
      expect(r.content, contains('seg_0003.ts'));
      expect(r.content.trim().endsWith('#EXT-X-ENDLIST'), isTrue);
    });

    test('DISCONTINUITY 圈出的异域名短区块整块剔除', () {
      const src = '''
#EXTM3U
#EXT-X-TARGETDURATION:10
#EXTINF:9.0,
https://main.example.com/v/seg_1.ts
#EXTINF:9.0,
https://main.example.com/v/seg_2.ts
#EXT-X-DISCONTINUITY
#EXTINF:6.0,
https://other.example.net/x/piece_1.ts
#EXT-X-DISCONTINUITY
#EXTINF:9.0,
https://main.example.com/v/seg_3.ts
#EXT-X-ENDLIST
''';
      final filter = M3u8Filter(adBlocker: AdBlocker(const []));
      final r = filter.clean(src, base);
      expect(r.removedSegments, 1);
      expect(r.content, isNot(contains('other.example.net')));
    });

    test('主列表只改写地址不清洗', () {
      const src = '''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=800000
low/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2000000
hi/index.m3u8
''';
      final filter = M3u8Filter(adBlocker: AdBlocker(const []));
      final r = filter.clean(src, base);
      expect(r.isMaster, isTrue);
      expect(r.content,
          contains('https://cdn.example.com/vod/movie/low/index.m3u8'));
    });

    test('正常列表不误删', () {
      const src = '''
#EXTM3U
#EXT-X-TARGETDURATION:10
#EXTINF:10.0,
seg_1.ts
#EXTINF:10.0,
seg_2.ts
#EXT-X-ENDLIST
''';
      final filter = M3u8Filter(adBlocker: AdBlocker(const []));
      final r = filter.clean(src, base);
      expect(r.removedSegments, 0);
      expect(r.totalSegments, 2);
    });
  });
}
