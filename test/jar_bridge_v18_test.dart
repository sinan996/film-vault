/// v18 G2：JAR 真桥测试。
///
/// 覆盖：开关状态机（describeJarSupport）、风险提示文案、非 Android 分支
/// 抛 UnsupportedError、Dart 侧 channel 假实现（成功/失败/无插件/参数校验）、
/// 设置页开关行为（开前弹风险确认框、取消不开、确认才开、非 Android 置灰）。
/// 未覆盖：原生 Kotlin 执行（沙箱无 Android SDK、无真机，见回传未验证清单）、
/// 真实 dex JAR 加载（需真机 + 真实 TVBox csp JAR）。
library;

import 'package:film_vault/core/jar_bridge.dart';
import 'package:film_vault/core/store.dart';
import 'package:film_vault/ui/settings_tab.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('describeJarSupport（开关状态机）', () {
    test('Android + 已开 → 可用', () {
      final d = describeJarSupport(
        platform: TargetPlatform.android,
        enabled: true,
      );
      expect(d.support, JarSupport.available);
      expect(d.reason, isEmpty);
    });

    test('Android + 未开 → 需开启', () {
      final d = describeJarSupport(
        platform: TargetPlatform.android,
        enabled: false,
      );
      expect(d.support, JarSupport.disabled);
      expect(d.reason, contains('未开启'));
    });

    test('iOS / Web / 桌面 → 不支持并写明原因', () {
      for (final p in [
        TargetPlatform.iOS,
        TargetPlatform.windows,
        TargetPlatform.macOS,
        TargetPlatform.linux,
      ]) {
        final d = describeJarSupport(platform: p, enabled: true);
        expect(d.support, JarSupport.unsupportedPlatform, reason: '$p');
        expect(d.reason, contains('仅 Android 可用'), reason: '$p');
      }
    });
  });

  group('JarBridge.riskNotice（风险提示文案）', () {
    test('含 v17 原文案要点并加码', () {
      const notice = JarBridge.riskNotice;
      expect(notice, contains('仅 Android 可用'));
      expect(notice, contains('来源不可控'));
      expect(notice, contains('恶意代码'));
      expect(notice, contains('耗电'));
      expect(notice, contains('发热'));
      expect(notice, contains('版本升级后可能失效'));
      expect(notice, contains('不会内置 JAR'));
      expect(notice, contains('不会自动下载执行'));
      expect(notice, contains('自行承担'));
    });
  });

  group('JarBridge（假 MethodChannel，Android）', () {
    const channelName = 'film-vault/jar';
    late TestDefaultBinaryMessenger messenger;

    setUp(() {
      messenger = TestDefaultBinaryMessengerBinding
          .instance
          .defaultBinaryMessenger;
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(
        const MethodChannel(channelName),
        null,
      );
    });

    JarBridge androidBridge() =>
        JarBridge(platform: TargetPlatform.android);

    test('isAvailable：原生返回 true/false 原样透传', () async {
      messenger.setMockMethodCallHandler(
        const MethodChannel(channelName),
        (call) async => true,
      );
      expect(await androidBridge().isAvailable(), isTrue);
      messenger.setMockMethodCallHandler(
        const MethodChannel(channelName),
        (call) async => false,
      );
      expect(await androidBridge().isAvailable(), isFalse);
    });

    test('isAvailable：无原生实现 → false 不抛错', () async {
      expect(await androidBridge().isAvailable(), isFalse);
    });

    test('run：原生成功 → ok + data，参数原样透传', () async {
      MethodCall? seen;
      messenger.setMockMethodCallHandler(
        const MethodChannel(channelName),
        (call) async {
          seen = call;
          return {'ok': true, 'result': '{"list":[]}'};
        },
      );
      final r = await androidBridge().run(
        jarPath: '/sdcard/spider.jar',
        className: 'com.example.Spider',
        method: 'homeContent',
        arg: '{"x":1}',
      );
      expect(r.ok, isTrue);
      expect(r.data, '{"list":[]}');
      expect(r.error, isNull);
      expect(seen?.method, 'runJar');
      expect(seen?.arguments['jarPath'], '/sdcard/spider.jar');
      expect(seen?.arguments['className'], 'com.example.Spider');
      expect(seen?.arguments['method'], 'homeContent');
      expect(seen?.arguments['arg'], '{"x":1}');
    });

    test('run：原生返回 ok=false → 结果带 error，不抛错', () async {
      messenger.setMockMethodCallHandler(
        const MethodChannel(channelName),
        (call) async => {'ok': false, 'error': '类找不到'},
      );
      final r = await androidBridge().run(
        jarPath: '/sdcard/spider.jar',
        className: 'com.example.Nope',
        method: 'homeContent',
      );
      expect(r.ok, isFalse);
      expect(r.error, contains('类找不到'));
    });

    test('run：无原生实现 → ok=false 不抛错', () async {
      final r = await androidBridge().run(
        jarPath: '/sdcard/spider.jar',
        className: 'com.example.Spider',
        method: 'homeContent',
      );
      expect(r.ok, isFalse);
      expect(r.error, contains('原生 JAR 通道不存在'));
    });

    test('run：原生抛 PlatformException → ok=false 不抛错', () async {
      messenger.setMockMethodCallHandler(
        const MethodChannel(channelName),
        (call) async => throw PlatformException(code: 'ERR', message: '炸了'),
      );
      final r = await androidBridge().run(
        jarPath: '/sdcard/spider.jar',
        className: 'com.example.Spider',
        method: 'homeContent',
      );
      expect(r.ok, isFalse);
      expect(r.error, contains('炸了'));
    });

    test('run：非 .jar 路径不调通道，直接失败', () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(
        const MethodChannel(channelName),
        (call) async {
          calls++;
          return {'ok': true, 'result': ''};
        },
      );
      final r = await androidBridge().run(
        jarPath: '/sdcard/spider.zip',
        className: 'com.example.Spider',
        method: 'homeContent',
      );
      expect(r.ok, isFalse);
      expect(r.error, contains('只支持 .jar 文件'));
      expect(calls, 0);
    });

    test('run：空路径 / 缺类名方法名直接失败', () async {
      final bridge = androidBridge();
      expect(
        (await bridge.run(jarPath: '', className: 'C', method: 'm')).ok,
        isFalse,
      );
      expect(
        (await bridge.run(
          jarPath: '/a/b.jar',
          className: '',
          method: 'm',
        )).ok,
        isFalse,
      );
    });
  });

  group('JarBridge（非 Android 分支）', () {
    test('iOS：isAvailable false，run 抛 UnsupportedError', () async {
      final bridge = JarBridge(platform: TargetPlatform.iOS);
      expect(await bridge.isAvailable(), isFalse);
      await expectLater(
        bridge.run(
          jarPath: '/a/b.jar',
          className: 'C',
          method: 'm',
        ),
        throwsUnsupportedError,
      );
    });

    test('桌面端 run 一律抛 UnsupportedError', () async {
      for (final p in [
        TargetPlatform.windows,
        TargetPlatform.macOS,
        TargetPlatform.linux,
      ]) {
        final bridge = JarBridge(platform: p);
        expect(await bridge.isAvailable(), isFalse, reason: '$p');
        await expectLater(
          bridge.run(jarPath: '/a/b.jar', className: 'C', method: 'm'),
          throwsUnsupportedError,
          reason: '$p',
        );
      }
    });
  });

  group('AppStore 开关默认值', () {
    test('jarBridgeEnabled 默认 false', () {
      expect(AppStore().jarBridgeEnabled, isFalse);
    });
  });

  group('设置页 JAR 桥开关（widget 测试）', () {
    // 注意：不要用 group 的 setUp/tearDown 改
    // debugDefaultTargetPlatformOverride——它的复位跑在框架的
    // postTest 不变量检查之后，会触发“debug 变量未复位”断言
    // （项目已有同款教训，见 tv_episode_chip_v17_test.dart）。
    // Android 是 flutter test 宿主默认平台，无需改；
    // iOS 用例在测试体内改 + addTearDown 复位。
    Finder jarSwitch() => find.ancestor(
          of: find.text('启用 JAR 桥'),
          matching: find.byType(SwitchListTile),
        );

    Future<void> pumpSettings(WidgetTester tester, AppStore store) async {
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: SettingsTab(store: store, isTV: false))),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('启用 JAR 桥'),
        500.0,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
    }

    testWidgets('点开开关先弹风险确认框，取消不开、确认才开', (tester) async {
      final store = AppStore();
      await pumpSettings(tester, store);
      expect(store.jarBridgeEnabled, isFalse);

      await tester.tap(jarSwitch());
      await tester.pumpAndSettle();
      expect(find.text('开启 JAR 桥？'), findsOneWidget);
      expect(find.textContaining('窃取数据'), findsOneWidget);
      expect(find.textContaining('自行承担'), findsOneWidget);

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('开启 JAR 桥？'), findsNothing);
      expect(store.jarBridgeEnabled, isFalse);

      await tester.tap(jarSwitch());
      await tester.pumpAndSettle();
      await tester.tap(find.text('我已知晓，开启'));
      await tester.pumpAndSettle();
      expect(store.jarBridgeEnabled, isTrue);
      expect(find.textContaining('仅加载你自己选择的 JAR 文件'), findsOneWidget);
    });

    testWidgets('非 Android：开关置灰，点开无弹窗', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final store = AppStore();
      await pumpSettings(tester, store);
      final tile = tester.widget<SwitchListTile>(jarSwitch());
      expect(tile.onChanged, isNull);
      expect(
        (tile.subtitle as Text).data,
        contains('仅 Android 可用'),
      );
      await tester.tap(jarSwitch());
      await tester.pumpAndSettle();
      expect(find.text('开启 JAR 桥？'), findsNothing);
      expect(store.jarBridgeEnabled, isFalse);
    });
  });
}
