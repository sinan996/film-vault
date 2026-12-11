// 纯 Dart 核心逻辑自检（不依赖 Flutter），与 test/core_test.dart 同一组用例。
// 用法：dart run tool/core_check.dart
import '../lib/core/adblock.dart';
import '../lib/core/m3u8_filter.dart';
import '../lib/core/tvbox_config.dart';

int _passed = 0;

void check(bool cond, String name) {
  if (!cond) {
    throw StateError('FAILED: $name');
  }
  _passed++;
  print('ok - $name');
}

void main() {
  // AdBlocker
  final b = AdBlocker(const []);
  check(b.isBlockedUrl('https://www.googlesyndication.com/x.js'),
      'adblock builtin subdomain');
  check(!b.isBlockedUrl('https://cdn.example.com/movie.ts'),
      'adblock normal host passes');
  final b2 = AdBlocker(const ['ads.example.cn']);
  check(b2.isBlockedUrl('https://sub.ads.example.cn/a'), 'adblock config ads');

  // TvBoxConfigParser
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
  check(cfg.sites.length == 2, 'tvbox sites count');
  check(cfg.cmsSites.length == 1, 'tvbox cms sites');
  check(cfg.cmsSites.first.name == '站A', 'tvbox cms name');
  check(cfg.sites[1].ext.contains('token'), 'tvbox ext object serialized');
  check(cfg.parseNames.length == 1 && cfg.parseNames.first == '解析1',
      'tvbox parses');
  check(cfg.liveCount == 1, 'tvbox lives');
  check(cfg.ads.length == 1 && cfg.ads.first == 'ads.example.cn', 'tvbox ads');

  // M3u8Filter
  final base = Uri.parse('https://cdn.example.com/vod/movie/index.m3u8');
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
  final f = M3u8Filter(adBlocker: AdBlocker(const []));
  final r = f.clean(src, base);
  check(r.totalSegments == 5, 'm3u8 total segments');
  check(r.removedSegments == 2, 'm3u8 removed ad segments');
  check(r.content.contains('https://cdn.example.com/vod/movie/seg_0001.ts'),
      'm3u8 relative to absolute');
  check(!r.content.contains('ads.example.cn'), 'm3u8 ad host gone');
  check(r.content.contains('seg_0003.ts'), 'm3u8 tail segment kept');
  check(r.content.trim().endsWith('#EXT-X-ENDLIST'), 'm3u8 endlist last');

  const src2 = '''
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
  final r2 = f.clean(src2, base);
  check(r2.removedSegments == 1, 'm3u8 discontinuity foreign block removed');
  check(!r2.content.contains('other.example.net'), 'm3u8 foreign host gone');

  const master = '''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=800000
low/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2000000
hi/index.m3u8
''';
  final r3 = f.clean(master, base);
  check(r3.isMaster, 'm3u8 master detected');
  check(r3.content.contains('https://cdn.example.com/vod/movie/low/index.m3u8'),
      'm3u8 master rewritten');

  const plain = '''
#EXTM3U
#EXT-X-TARGETDURATION:10
#EXTINF:10.0,
seg_1.ts
#EXTINF:10.0,
seg_2.ts
#EXT-X-ENDLIST
''';
  final r4 = f.clean(plain, base);
  check(r4.removedSegments == 0 && r4.totalSegments == 2,
      'm3u8 clean list untouched');

  print('ALL $_passed CHECKS PASSED');
}
