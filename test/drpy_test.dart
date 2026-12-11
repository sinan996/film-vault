import 'dart:convert';

import 'package:film_vault/core/drpy.dart';
import 'package:film_vault/core/drpy_adapter.dart';
import 'package:film_vault/core/js_spider.dart' show JsEngine;
import 'package:film_vault/core/models.dart';
import 'package:film_vault/core/source_engine.dart';
import 'package:film_vault/core/tvbox_config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 假引擎：按方法名返回预置结果。注意 DrpySpiderClient 真正的 JS 执行
/// （drpy_adapter.dart）由 Node harness 覆盖，这里只测 Dart 侧映射与分发。
class FakeEngineForDrpy implements JsEngine {
  final Map<String, Object?> results;
  final List<String> calls = [];
  String loadedCode = '';
  FakeEngineForDrpy(this.results);

  @override
  Future<void> load(String code) async {
    calls.add('load');
    loadedCode = code;
  }

  @override
  Future<Object?> call(String fn, List<Object?> args) async {
    calls.add('$fn:${jsonEncode(args)}');
    return results[fn];
  }

  @override
  void dispose() {}
}

// DrpySpiderClient 构造时需要一个 JsEngine 工厂，见上。
DrpySpiderClient drpyClientWith(FakeEngineForDrpy engine, {String ext = 'https://cfg.example.com/js/rule.js'}) {
  final site = SiteConfig(
    key: 'drpy1',
    name: 'drpy站',
    type: 3,
    api: 'https://cfg.example.com/lib/drpy2.min.js',
    ext: ext,
  );
  final mockHttp = MockClient((req) async {
    return http.Response('var rule = {title: "t", host: "https://x.example.com"};', 200);
  });
  return DrpySpiderClient(
    site,
    httpClient: mockHttp,
    engineFactory: () => engine,
  );
}

void main() {
  group('drpy 客户端映射', () {
    test('home/category/search 映射与 v1 一致，init 收到规则文本', () async {
      final engine = FakeEngineForDrpy({
        'home': {
          'class': [
            {'type_id': 'tv', 'type_name': '电视剧'},
          ],
          'list': [
            {'vod_id': 'a', 'vod_name': '首页片'},
          ],
        },
        'category': {
          'list': [
            {'vod_id': 'b', 'vod_name': '分类片', 'vod_year': '2020'},
          ],
          'page': 1,
          'pagecount': 3,
          'total': 60,
        },
        'search': {
          'list': [
            {'vod_id': 'c', 'vod_name': '搜索片'},
          ],
        },
      });
      final client = drpyClientWith(engine);

      final classes = await client.classes();
      expect(classes.single.name, '电视剧');
      // classes() 只要分类，不拉首页推荐：home(false)
      expect(engine.calls.any((c) => c == 'home:[false]'), isTrue);

      final home = await client.videolist();
      expect(home.items.single.name, '首页片');
      expect(engine.calls.any((c) => c == 'home:[true]'), isTrue);

      final cat = await client.videolist(typeId: 'tv', page: 1);
      expect(cat.items.single.name, '分类片');
      expect(cat.pageCount, 3);
      expect(cat.total, 60);

      final found = await client.search('片');
      expect(found.items.single.name, '搜索片');

      // 加载的是适配脚本，不是 drpy2；init 收到规则文本。
      expect(engine.loadedCode, contains('var spider ='));
      expect(engine.loadedCode, contains('__asyncify'));
      expect(engine.calls.any((c) => c.startsWith('init:')), isTrue);
    });

    test('detail 解析线路，非直链剧集经 play()（lazy）换址', () async {
      final engine = FakeEngineForDrpy({
        'detail': {
          'list': [
            {
              'vod_id': 'a',
              'vod_name': '剧',
              'vod_content': '<p>简介</p>',
              'vod_play_from': '线路A',
              'vod_play_url': '第1集\$ep-1#第2集\$http://cdn/x.m3u8',
            },
          ],
        },
        'play': {'parse': 0, 'url': 'http://cdn/real.m3u8', 'jx': 0},
      });
      final client = drpyClientWith(engine);
      final detail = await client.detail('a');
      expect(detail, isNotNull);
      expect(detail!.content, '简介');
      final eps = detail.sources.single.episodes;
      expect(eps[0].url, 'http://cdn/real.m3u8'); // 经 lazy 换址
      expect(eps[1].url, 'http://cdn/x.m3u8'); // 直链不动
    });

    test('规则地址缺失或相对路径时明确报错', () async {
      final noExt = drpyClientWith(FakeEngineForDrpy({}), ext: '');
      expect(noExt.classes(), throwsA(isA<Exception>()));

      final relative = drpyClientWith(
        FakeEngineForDrpy({}),
        ext: './js/rule.js',
      );
      await expectLater(
        relative.classes(),
        throwsA(predicate((e) =>
            e is Exception && e.toString().contains('相对路径'))),
      );
    });
  });

  group('drpy 站点识别', () {
    test('drpy2 api + 规则 ext 是 drpy 站；v1 spider 不是', () {
      const drpySite = SiteConfig(
        key: 'a',
        name: 'a',
        type: 3,
        api: 'https://raw.githubusercontent.com/qist/tvbox/master/lib/drpy2.min.js',
        ext: 'https://raw.githubusercontent.com/qist/tvbox/master/js/360影视.js',
      );
      expect(drpySite.isDrpy, isTrue);
      expect(drpySite.isSupported, isTrue);

      const relativeDrpy = SiteConfig(
        key: 'b',
        name: 'b',
        type: 3,
        api: './lib/drpy2.min.js',
        ext: './js/360影视.js',
      );
      expect(relativeDrpy.isDrpy, isTrue);

      const v1 = SiteConfig(
        key: 'c',
        name: 'c',
        type: 3,
        api: 'http://x/spider.js',
        ext: 'cfg',
      );
      expect(v1.isDrpy, isFalse);
      expect(v1.isJsSpider, isTrue);

      const jar = SiteConfig(
        key: 'd',
        name: 'd',
        type: 3,
        api: 'csp_AppTTGuard',
      );
      expect(jar.isDrpy, isFalse);
      expect(jar.isSupported, isFalse);
    });

    test('SourceEngine 把 drpy 站分发给 DrpySpiderClient', () {
      const site = SiteConfig(
        key: 'a',
        name: 'a',
        type: 3,
        api: './lib/drpy2.min.js',
        ext: './js/x.js',
      );
      final engine = SourceEngine([site]);
      expect(engine.clientFor('a'), isA<DrpySpiderClient>());
    });
  });

  group('相对路径按仓库地址展开', () {
    const raw = '''
{
  "spider": "./jar/spider.jar;md5;abc",
  "sites": [
    {"key": "d", "name": "drpy站", "type": 3, "api": "./lib/drpy2.min.js", "ext": "./js/360影视.js"},
    {"key": "c", "name": "csp站", "type": 3, "api": "csp_AppTTGuard"},
    {"key": "m", "name": "cms站", "type": 1, "api": "https://cms.example.com/api.php/provide/vod"}
  ],
  "lives": [{"name": "直播", "url": "./list.txt"}]
}
''';

    test('有 baseUrl 时相对 api/ext/lives 展开，csp 与绝对地址不动', () {
      final config = TvBoxConfigParser.parse(
        raw,
        baseUrl: 'https://raw.githubusercontent.com/qist/tvbox/master/jsm.json',
      );
      final drpy = config.sites.firstWhere((s) => s.key == 'd');
      expect(drpy.api,
          'https://raw.githubusercontent.com/qist/tvbox/master/lib/drpy2.min.js');
      // Uri.resolve 会把中文文件名 percent-encode（仍是同一有效地址，服务器会解码）。
      expect(drpy.ext,
          'https://raw.githubusercontent.com/qist/tvbox/master/js/360%E5%BD%B1%E8%A7%86.js');
      expect(drpy.baseUrl,
          'https://raw.githubusercontent.com/qist/tvbox/master/jsm.json');
      expect(drpy.isDrpy, isTrue);

      final csp = config.sites.firstWhere((s) => s.key == 'c');
      expect(csp.api, 'csp_AppTTGuard');

      final cms = config.sites.firstWhere((s) => s.key == 'm');
      expect(cms.api, 'https://cms.example.com/api.php/provide/vod');

      expect(config.lives.single.url,
          'https://raw.githubusercontent.com/qist/tvbox/master/list.txt');
    });

    test('无 baseUrl 时相对路径保持原样', () {
      final config = TvBoxConfigParser.parse(raw);
      final drpy = config.sites.firstWhere((s) => s.key == 'd');
      expect(drpy.api, './lib/drpy2.min.js');
      expect(drpy.ext, './js/360影视.js');
    });

    test('SiteConfig baseUrl 随存随取', () {
      const site = SiteConfig(
        key: 'a',
        name: 'a',
        type: 3,
        api: 'https://x/lib/drpy2.min.js',
        ext: 'https://x/js/r.js',
        baseUrl: 'https://x/jsm.json',
      );
      final back = SiteConfig.fromJson(site.toJson());
      expect(back.baseUrl, 'https://x/jsm.json');
      expect(back.isDrpy, isTrue);
    });
  });

  group('适配脚本常量', () {
    test('drpyAdapterJs 非空且含 spider 与关键能力', () {
      expect(drpyAdapterJs.length, greaterThan(10000));
      expect(drpyAdapterJs, contains('var spider ='));
      expect(drpyAdapterJs, contains('__asyncify'));
      expect(drpyAdapterJs, contains('__asyncifyFns'));
      expect(drpyAdapterJs, contains('function pdfa'));
      expect(drpyAdapterJs, contains('function pdfh'));
      // 2026-12-09 新增能力：MY_CATE、jsp 命名空间、选择器串列表、
      // 二级对象式、oheaders/stringify/encodeUrl、GBK 编码记录。
      expect(drpyAdapterJs, contains('MY_CATE'));
      expect(drpyAdapterJs, contains('var jsp ='));
      expect(drpyAdapterJs, contains('__parseSelectorList'));
      expect(drpyAdapterJs, contains('__pdfhFirst'));
      expect(drpyAdapterJs, contains('oheaders'));
      expect(drpyAdapterJs, contains('function stringify'));
      expect(drpyAdapterJs, contains('function encodeUrl'));
      expect(drpyAdapterJs, contains('__drpy_encoding'));
      // 2026-12-09：首段选择器也匹配上下文元素本身
      //（pdfa 取到的 li 自己就带 class/属性，好趣 data-player 靠这个）。
      expect(drpyAdapterJs, contains('__matchCompound(current[j], comp)'));
      // 适配脚本不加载 drpy2，也不含任何 qist 站点地址。
      expect(drpyAdapterJs, isNot(contains('drpy2.min.js')));
      expect(drpyAdapterJs, isNot(contains('qist')));
      expect(drpyAdapterJs, isNot(contains('360kan')));
      expect(drpyAdapterJs, isNot(contains('cupfox')));
    });
  });

  group('规则文件解码 decodeRuleText', () {
    test('普通规则文本原样返回', () {
      const text = 'var rule = {title:"t", host:"https://x.example.com"};';
      expect(DrpySpiderClient.decodeRuleText(text.codeUnits), text);
    });

    test('base64+gzip 压缩的规则解开', () {
      // python gzip.compress(b'var rule = {title:"t", host:"https://x.example.com"};', mtime=0)
      const b64 =
          'H4sIAAAAAAACAytLLFIoKs1JVbBVqC7JLMlJtVIqUdJRyMgvLrFSyigpKSi20tev0EutSMwtyEnVS87PVaq1BgA1GBfsNQAAAA==';
      final decoded =
          DrpySpiderClient.decodeRuleText(base64Decode(b64).toList());
      expect(decoded,
          'var rule = {title:"t", host:"https://x.example.com"};');
    });

    test('原始 gzip 字节直接解开', () {
      const b64 =
          'H4sIAAAAAAACAytLLFIoKs1JVbBVqC7JLMlJtVIqUdJRyMgvLrFSyigpKSi20tev0EutSMwtyEnVS87PVaq1BgA1GBfsNQAAAA==';
      final bytes = base64Decode(b64);
      final decoded = DrpySpiderClient.decodeRuleText(bytes);
      expect(decoded.contains('var rule'), isTrue);
    });

    test('base64 但不是 gzip 时原样返回', () {
      const b64 =
          'aGVsbG8gd29ybGQsIHRoaXMgaXMgYSBwbGFpbiB0ZXh0IHdpdGggbm8gbWFya2VyIGluc2lkZSBpdCBhdCBhbGwsIGp1c3QgZmlsbGVyIHdvcmRzIHRvIHBhc3Mgb25lIGh1bmRyZWQgY2hhcnMuLi4uLi4uLg==';
      final text = utf8.decode(base64Decode(b64));
      expect(text.contains('var rule'), isFalse);
      expect(DrpySpiderClient.decodeRuleText(base64Decode(b64)), text);
    });
  });

  group('parses 全量解析', () {
    const raw = '''
{
  "sites": [
    {"key": "a", "name": "360影视", "type": 3, "api": "./lib/drpy2.min.js", "ext": "./js/360.js"}
  ],
  "parses": [
    {"name": "聚合解析", "type": 3, "url": "Demo"},
    {"name": "星辰云解析", "type": 1, "url": "https://json.example.com/api/?key=1&url=", "ext": {"header": {"User-Agent": "okhttp/4.1.0"}, "flag": ["qiyi", "爱奇艺"]}},
    {"name": "Q1解析", "type": 1, "url": "http://150.158.175.250:88/parse/sign/abc?url=", "header": {"User-Agent": "Mozilla/5.0"}},
    {"name": "虾米嗅探", "type": 0, "url": "https://jx.xmflv.com/?url="},
    {"name": "无类型", "url": "https://notype.example.com/?url="}
  ]
}
''';

    test('parses 全字段解析，相对地址展开，站点随带副本', () {
      final config = TvBoxConfigParser.parse(raw,
          baseUrl: 'https://raw.githubusercontent.com/5ibm/TVBox-zyjk/main/tvbox.json');
      expect(config.parseNames,
          ['聚合解析', '星辰云解析', 'Q1解析', '虾米嗅探', '无类型']);
      expect(config.parses.length, 5);

      final star = config.parses[1];
      expect(star.name, '星辰云解析');
      expect(star.type, 1);
      expect(star.url, 'https://json.example.com/api/?key=1&url=');
      expect(star.headers['User-Agent'], 'okhttp/4.1.0');
      expect(star.flags, ['qiyi', '爱奇艺']);

      final q1 = config.parses[2];
      expect(q1.headers['User-Agent'], 'Mozilla/5.0');

      // 缺 type 默认按 1
      expect(config.parses[4].type, 1);
      // type 0/3 照常保留，由 ParseApi 跳过并记原因
      expect(config.parses[0].type, 3);
      expect(config.parses[3].type, 0);

      // 站点随带同一份 parses（播放管线经站点取接口）
      expect(config.sites.single.parses.length, 5);
      expect(config.sites.single.parses[1].name, '星辰云解析');
    });

    test('SavedWarehouse 存取往返保留 parses', () {
      final config = TvBoxConfigParser.parse(raw);
      final saved = SavedWarehouse(
          name: '仓', url: 'https://x/tvbox.json', config: config);
      final back = SavedWarehouse.fromJson(saved.toJson());
      expect(back.config.parses.length, 5);
      expect(back.config.parses[1].flags, ['qiyi', '爱奇艺']);
      expect(back.config.sites.single.parses.length, 5);
      expect(back.config.parseNames, config.parseNames);
    });

    test('无 parses 的旧配置解析不报错', () {
      final config = TvBoxConfigParser.parse('{"sites": []}');
      expect(config.parses, isEmpty);
      expect(config.parseNames, isEmpty);
    });
  });
}
