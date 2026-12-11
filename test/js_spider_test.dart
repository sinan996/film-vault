import 'dart:convert';

import 'package:film_vault/core/js_spider.dart';
import 'package:film_vault/core/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 假引擎：按方法名返回预置结果，模拟 spider 脚本的返回值。
class FakeEngine implements JsEngine {
  final Map<String, Object?> results;
  final List<String> calls = [];
  FakeEngine(this.results);

  @override
  Future<void> load(String code) async {
    calls.add('load');
  }

  @override
  Future<Object?> call(String fn, List<Object?> args) async {
    calls.add('$fn:${jsonEncode(args)}');
    return results[fn];
  }

  @override
  void dispose() {}
}

JsSpiderClient clientWith(FakeEngine engine) {
  final site = SiteConfig(
    key: 'sp1',
    name: 'JS站',
    type: 3,
    api: 'http://x/spider.js',
    ext: 'cfg',
  );
  final mockHttp = MockClient((req) async {
    return http.Response('var spider = {};', 200);
  });
  return JsSpiderClient(
    site,
    httpClient: mockHttp,
    engineFactory: () => engine,
  );
}

void main() {
  group('JS Spider 客户端映射', () {
    test('home 提供分类，category/search 映射分页', () async {
      final engine = FakeEngine({
        'home': {
          'class': [
            {'type_id': '1', 'type_name': '电影'},
          ],
          'list': [
            {'vod_id': 'a', 'vod_name': '首页片'},
          ],
        },
        'category': {
          'list': [
            {'vod_id': 'b', 'vod_name': '分类片', 'vod_year': '2020'},
          ],
          'page': 2,
          'pagecount': 5,
          'total': 88,
        },
        'search': {
          'list': [
            {'vod_id': 'c', 'vod_name': '搜索片'},
          ],
        },
      });
      final client = clientWith(engine);

      final classes = await client.classes();
      expect(classes.single.name, '电影');

      final home = await client.videolist();
      expect(home.items.single.name, '首页片');

      final cat = await client.videolist(typeId: '1', page: 2);
      expect(cat.items.single.name, '分类片');
      expect(cat.pageCount, 5);
      expect(cat.total, 88);

      final found = await client.search('片');
      expect(found.items.single.name, '搜索片');
      // init 收到站点 ext
      expect(engine.calls.any((c) => c.startsWith('init:')), isTrue);
    });

    test('detail 解析线路， 非直链剧集经 play() 换址', () async {
      final engine = FakeEngine({
        'detail': {
          'list': [
            {
              'vod_id': 'a',
              'vod_name': '剧',
              'vod_content': '<p>简介</p>',
              'vod_play_from': '线路A',
              'vod_play_url': '第1集\$episode-id-1#第2集\$http://cdn/x.m3u8',
            },
          ],
        },
        'play': {'parse': 0, 'url': 'http://cdn/real.m3u8'},
      });
      final client = clientWith(engine);
      final detail = await client.detail('a');
      expect(detail, isNotNull);
      expect(detail!.content, '简介');
      final eps = detail.sources.single.episodes;
      expect(eps[0].url, 'http://cdn/real.m3u8'); // 经 play 换址
      expect(eps[1].url, 'http://cdn/x.m3u8'); // 直链不动
    });

    test('站点识别：type=3 + .js 是 JS Spider，.jar 不是', () {
      expect(
          const SiteConfig(key: 'a', name: 'a', type: 3, api: 'http://x/s.js')
              .isSupported,
          isTrue);
      expect(
          const SiteConfig(key: 'b', name: 'b', type: 3, api: 'http://x/s.jar')
              .isSupported,
          isFalse);
    });
  });
}
