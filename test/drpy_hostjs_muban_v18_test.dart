/// v18 G2：drpy 适配器 hostJs + muban 定向测试。
///
/// 真实执行走 Node harness（tool/drpy_hostjs_muban_check.mjs，
/// 本地夹具 23/23；32 条全量试跑见 tool/jar_drpy_trial.mjs）——
/// flutter test 里没有真实 QuickJS 引擎（既有 drpy_test.dart 同款做法，
/// 见其 FakeEngineForDrpy 注释）。这里覆盖 Dart 侧：
/// 适配脚本含新能力且不再含旧的“暂不支持”抛错、hostJs 规则加载失败时
/// Dart 侧按旧口径包成可读异常且不崩。
library;

import 'dart:convert';

import 'package:film_vault/core/drpy.dart';
import 'package:film_vault/core/drpy_adapter.dart';
import 'package:film_vault/core/js_spider.dart' show JsEngine;
import 'package:film_vault/core/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 假引擎：init 可配成抛错（模拟 hostJs 取站失败），其余方法返回预置结果。
class _FakeEngine implements JsEngine {
  final Map<String, Object?> results;
  final Object? initError;
  _FakeEngine(this.results, {this.initError});

  @override
  Future<void> load(String code) async {}

  @override
  Future<Object?> call(String fn, List<Object?> args) async {
    if (fn == 'init' && initError != null) throw initError!;
    return results[fn];
  }

  @override
  void dispose() {}
}

DrpySpiderClient _clientWith(_FakeEngine engine, String ruleText) {
  final site = SiteConfig(
    key: 'drpy1',
    name: 'drpy站',
    type: 3,
    api: 'https://cfg.example.com/lib/drpy2.min.js',
    ext: 'https://cfg.example.com/js/rule.js',
  );
  final mockHttp = MockClient(
    (req) async => http.Response.bytes(utf8.encode(ruleText), 200),
  );
  return DrpySpiderClient(
    site,
    httpClient: mockHttp,
    engineFactory: () => engine,
  );
}

void main() {
  group('drpy 适配脚本 hostJs / muban（v18 G2）', () {
    test('含 hostJs 执行器与 muban 模板字典', () {
      expect(drpyAdapterJs, contains('function __runHostJs'));
      expect(drpyAdapterJs, contains('var muban ='));
      expect(drpyAdapterJs, contains('function __mubanTemplates'));
      for (final name in ['首图', '首图2', 'mxone5', 'mxpro']) {
        expect(drpyAdapterJs, contains(name), reason: '缺模板 $name');
      }
      expect(drpyAdapterJs, contains("rule['模板']"));
    });

    test('不再把 hostJs / 模板当成不支持而抛错', () {
      expect(drpyAdapterJs, isNot(contains('规则使用了 hostJs，暂不支持')));
      expect(drpyAdapterJs, isNot(contains('规则使用了模板继承（rule.模板），暂不支持')));
      expect(drpyAdapterJs, contains('未内置的模板'));
      expect(drpyAdapterJs, contains('hostJs 未取到新 HOST'));
    });

    test('含 class_parse 解析与二级 tabs/lists 选择器串支持', () {
      expect(drpyAdapterJs, contains('function __parseClasses'));
      expect(drpyAdapterJs, contains('function __detailTabsLists'));
      expect(drpyAdapterJs, contains('tab_exclude'));
      expect(drpyAdapterJs, contains('tab_remove'));
    });

    test('选择器伪类支持负数 eq 与 gt/lt 连写', () {
      expect(drpyAdapterJs, contains('pseudos'));
      expect(drpyAdapterJs, contains('next.length + ps.n'));
    });

    test('hostJs 改写后的带路径 HOST 按目录拼 URL', () {
      expect(drpyAdapterJs, contains('var hostDir = HOST +'));
    });
  });

  group('DrpySpiderClient：hostJs 规则加载失败不崩 Dart 侧', () {
    const hostJsRule =
        'var rule = {title: "t", host: "https://x.example.com", '
        'hostJs: "HOST = request(HOST)", class_name: "电影", '
        'class_url: "1", url: "/x", 一级: "*"};';

    test('init 抛错（hostJs 取站失败）→ 包成可读异常', () async {
      final client = _clientWith(
        _FakeEngine({}, initError: Exception('请求失败 HTTP 404')),
        hostJsRule,
      );
      await expectLater(
        client.classes(),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('drpy 规则 drpy站 加载失败'),
          ),
        ),
      );
    });

    test('init 成功后映射与旧规则一致', () async {
      final client = _clientWith(
        _FakeEngine({
          'home': {
            'class': [
              {'type_id': '1', 'type_name': '电影'},
            ],
            'list': [],
          },
        }),
        hostJsRule,
      );
      final classes = await client.classes();
      expect(classes, hasLength(1));
      expect(classes.first.name, '电影');
    });
  });
}
