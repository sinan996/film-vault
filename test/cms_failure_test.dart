import 'dart:convert';

import 'package:film_vault/core/cms_api.dart';
import 'package:film_vault/core/models.dart';
import 'package:film_vault/core/source_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;

/// CMS 失败分类与有限重试（2026-12-08，5 站复核后加）。
///
/// 复核结论对照：非凡是间歇性 403（重试可恢复）；金蝉/789 是确定性断连
/// （重试 3 次后报连接失败）；小绵阳是 404 门户页；卧龙是 200 返回停放页。
/// 测试用 MockClient 按这些真实响应形状模拟，不碰真实网络。
const _listJson = '''
{"code":1,"msg":"数据列表","page":1,"pagecount":2,"total":40,
 "class":[{"type_id":"1","type_name":"电影"}],
 "list":[{"vod_id":"7","vod_name":"测试片","vod_pic":"","vod_remarks":"完结"}]}
''';

const _parkedHtml = '''
<!-- 123456 -->
<!DOCTYPE html><html><head><meta charset="utf-8"></head><body>
<div><h1>This domain is for sale</h1></div>
</body></html>
''';

const _portalHtml = '''
<!doctype html><html lang="zh-CN"><head><meta charset="utf-8" />
<title>品牌优选 · 值得信赖</title></head><body><h1>品牌优选 · 值得信赖</h1>
</body></html>
''';

SiteConfig site(String key, String name) =>
    SiteConfig(key: key, name: name, type: 1, api: 'http://cms.example.com/api.php/provide/vod/');

void main() {
  group('CmsClient 请求头', () {
    test('带 UA / Accept / Accept-Language / Referer', () async {
      Map<String, String>? seen;
      final mock = http_testing.MockClient((req) async {
        seen = Map.of(req.headers);
        return http.Response.bytes(utf8.encode(_listJson), 200);
      });
      final classes = await CmsClient(site('a', '站A'), mock).classes();
      expect(classes.single.name, '电影');
      expect(seen!['User-Agent'], contains('Chrome/120'));
      expect(seen!['Accept'], contains('application/json'));
      expect(seen!['Accept-Language'], contains('zh-CN'));
      expect(seen!['Referer'], 'http://cms.example.com/');
    });
  });

  group('有限重试', () {
    test('403 一次后恢复：重试 1 次即成功', () async {
      var count = 0;
      final mock = http_testing.MockClient((req) async {
        count++;
        if (count == 1) return http.Response('Forbidden', 403);
        return http.Response.bytes(utf8.encode(_listJson), 200);
      });
      final classes = await CmsClient(site('feifan', '非凡'), mock).classes();
      expect(classes.single.name, '电影');
      expect(count, 2);
    });

    test('500 一次后恢复：重试 1 次即成功', () async {
      var count = 0;
      final mock = http_testing.MockClient((req) async {
        count++;
        if (count == 1) return http.Response('error', 500);
        return http.Response.bytes(utf8.encode(_listJson), 200);
      });
      final page = await CmsClient(site('a', '站A'), mock).videolist();
      expect(page.items.single.name, '测试片');
      expect(count, 2);
    });

    test('断开一次后恢复：重试 1 次即成功', () async {
      var count = 0;
      final mock = http_testing.MockClient((req) async {
        count++;
        if (count == 1) {
          throw http.ClientException('Connection closed before full header');
        }
        return http.Response.bytes(utf8.encode(_listJson), 200);
      });
      final page = await CmsClient(site('a', '站A'), mock).videolist();
      expect(page.items.single.name, '测试片');
      expect(count, 2);
    });

    test('一直断开：3 次后报连接失败，不再重试', () async {
      var count = 0;
      final mock = http_testing.MockClient((req) async {
        count++;
        throw http.ClientException('Connection closed before full header');
      });
      try {
        await CmsClient(site('jinchan', '金蝉'), mock).classes();
        fail('应抛 CmsFailure');
      } on CmsFailure catch (e) {
        expect(e.kind, CmsFailureKind.unavailable);
        expect(e.shortLabel, '连接失败');
        expect(e.toString(), contains('金蝉'));
      }
      expect(count, 3);
    });

    test('一直 403：3 次后报被拦截', () async {
      var count = 0;
      final mock = http_testing.MockClient((req) async {
        count++;
        return http.Response('Forbidden', 403);
      });
      try {
        await CmsClient(site('a', '站A'), mock).classes();
        fail('应抛 CmsFailure');
      } on CmsFailure catch (e) {
        expect(e.kind, CmsFailureKind.blocked);
      }
      expect(count, 3);
    });
  });

  group('失败分类（不重试的确定性失败）', () {
    test('404 只请求 1 次，报接口不存在', () async {
      var count = 0;
      final mock = http_testing.MockClient((req) async {
        count++;
        return http.Response.bytes(utf8.encode(_portalHtml), 404);
      });
      try {
        await CmsClient(site('xmy', '小绵阳'), mock).classes();
        fail('应抛 CmsFailure');
      } on CmsFailure catch (e) {
        expect(e.kind, CmsFailureKind.notFound);
        expect(e.statusCode, 404);
      }
      expect(count, 1);
    });

    test('200 返回停放页 HTML：报返回异常，带页面提示', () async {
      var count = 0;
      final mock = http_testing.MockClient((req) async {
        count++;
        return http.Response(_parkedHtml, 200);
      });
      try {
        await CmsClient(site('wolong', '卧龙'), mock).classes();
        fail('应抛 CmsFailure');
      } on CmsFailure catch (e) {
        expect(e.kind, CmsFailureKind.badResponse);
        expect(e.message, contains('This domain is for sale'));
      }
      expect(count, 1);
    });

    test('200 返回门户页 HTML：报返回异常，带 <title> 提示', () async {
      final mock = http_testing.MockClient((req) async {
        return http.Response.bytes(utf8.encode(_portalHtml), 200);
      });
      try {
        await CmsClient(site('xmy', '小绵阳'), mock).classes();
        fail('应抛 CmsFailure');
      } on CmsFailure catch (e) {
        expect(e.kind, CmsFailureKind.badResponse);
        expect(e.message, contains('品牌优选'));
      }
    });

    test('非 JSON 文本：报返回异常，带开头预览', () async {
      final mock = http_testing.MockClient((req) async {
        return http.Response('not json at all', 200);
      });
      try {
        await CmsClient(site('a', '站A'), mock).classes();
        fail('应抛 CmsFailure');
      } on CmsFailure catch (e) {
        expect(e.kind, CmsFailureKind.badResponse);
        expect(e.message, contains('不是有效 JSON'));
      }
    });

    test('code != 1：报接口错误并带 msg，不再当成空列表', () async {
      final mock = http_testing.MockClient((req) async {
        return http.Response.bytes(
            utf8.encode('{"code":0,"msg":"接口维护中","list":[]}'), 200);
      });
      try {
        await CmsClient(site('a', '站A'), mock).classes();
        fail('应抛 CmsFailure');
      } on CmsFailure catch (e) {
        expect(e.kind, CmsFailureKind.badResponse);
        expect(e.message, contains('接口维护中'));
      }
    });

    test('XML 站返回非法 XML：报返回异常', () async {
      const xmlSite = SiteConfig(
        key: 'xml1',
        name: 'XML站',
        type: 0,
        api: 'http://cms.example.com/api.php/provide/vod/',
      );
      final mock = http_testing.MockClient((req) async {
        return http.Response('<rss><broken', 200);
      });
      try {
        await CmsClient(xmlSite, mock).classes();
        fail('应抛 CmsFailure');
      } on CmsFailure catch (e) {
        expect(e.kind, CmsFailureKind.badResponse);
      }
    });
  });

  group('五站复核（按 2026-12-08 实测响应模拟）', () {
    test('非凡 403 一次后通；其余 4 站分类失败', () async {
      http_testing.MockClient clientFor(String key) {
        var count = 0;
        return http_testing.MockClient((req) async {
          count++;
          switch (key) {
            case 'feifan':
              if (count == 1) return http.Response('Forbidden', 403);
              return http.Response.bytes(utf8.encode(_listJson), 200);
            case 'jinchan':
            case 's789':
              throw http.ClientException('Remote end closed connection');
            case 'xmy':
              return http.Response.bytes(utf8.encode(_portalHtml), 404);
            case 'wolong':
              return http.Response(_parkedHtml, 200);
            default:
              return http.Response.bytes(utf8.encode(_listJson), 200);
          }
        });
      }

      final feifan =
          await CmsClient(site('feifan', '非凡'), clientFor('feifan'))
              .classes();
      expect(feifan.single.name, '电影');

      for (final entry in {
        'jinchan': CmsFailureKind.unavailable,
        's789': CmsFailureKind.unavailable,
        'xmy': CmsFailureKind.notFound,
        'wolong': CmsFailureKind.badResponse,
      }.entries) {
        try {
          await CmsClient(site(entry.key, entry.key), clientFor(entry.key))
              .classes();
          fail('${entry.key} 应抛 CmsFailure');
        } on CmsFailure catch (e) {
          expect(e.kind, entry.value, reason: entry.key);
        }
      }
    });
  });

  group('SourceEngine.searchAllDetailed', () {
    test('好站出结果、坏站进 failures，searchAll 仍只返回命中', () async {
      final mock = http_testing.MockClient((req) async {
        if (req.url.host == 'good.example.com') {
          return http.Response.bytes(utf8.encode(_listJson), 200);
        }
        return http.Response('not found', 404);
      });
      const good = SiteConfig(
        key: 'good',
        name: '好站',
        type: 1,
        api: 'http://good.example.com/api.php/provide/vod/',
      );
      const bad = SiteConfig(
        key: 'bad',
        name: '坏站',
        type: 1,
        api: 'http://bad.example.com/api.php/provide/vod/',
      );
      final engine = SourceEngine([good, bad], httpClient: mock);
      final outcome = await engine.searchAllDetailed('测试');
      expect(outcome.hits.single.item.name, '测试片');
      expect(outcome.failures.length, 1);
      expect(outcome.failures.single.site.key, 'bad');
      expect(outcome.failures.single.message, contains('坏站'));
      expect((outcome.failures.single.error as CmsFailure).kind,
          CmsFailureKind.notFound);
      expect((await engine.searchAll('测试')).length, 1);
    });
  });
}
