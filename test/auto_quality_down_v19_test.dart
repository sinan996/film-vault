// v19 只做网速慢自动降清晰度：降档默认开、升档默认关；降档分级确认
// （严重 1 次即降，一般 2 次）；手动切回高档后 60 秒保护（严重除外）；
// 网络判断 connectivity_plus 优先、失败回落启发式；兜底口径不变。
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:film_vault/core/auto_quality.dart';
import 'package:film_vault/core/data_saver.dart';
import 'package:film_vault/core/m3u8_quality.dart';
import 'package:film_vault/core/playback_settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('v19 降档默认开 / 旧值迁移', () {
    test('新用户默认：降档开、升档关', () {
      final s = PlaybackSettings();
      expect(s.autoQualityDown, isTrue);
      expect(s.autoQualityUp, isFalse);
      final fromEmpty = PlaybackSettings.fromJson({});
      expect(fromEmpty.autoQualityDown, isTrue);
      expect(fromEmpty.autoQualityUp, isFalse);
    });

    test('旧 autoQuality=false：明确关过的用户仍保持关', () {
      final s = PlaybackSettings.fromJson({'autoQuality': false});
      expect(s.autoQualityDown, isFalse);
      expect(s.autoQualityUp, isFalse);
    });

    test('旧 autoQuality=true：旧版升降都开，迁移为降档开、升档开', () {
      final s = PlaybackSettings.fromJson({'autoQuality': true});
      expect(s.autoQualityDown, isTrue);
      expect(s.autoQualityUp, isTrue);
    });

    test('新键优先于旧键', () {
      final s = PlaybackSettings.fromJson({
        'autoQuality': true,
        'autoQualityDown': false,
        'autoQualityUp': false,
      });
      expect(s.autoQualityDown, isFalse);
      expect(s.autoQualityUp, isFalse);
      final onlyDown = PlaybackSettings.fromJson({'autoQualityDown': false});
      expect(onlyDown.autoQualityDown, isFalse);
      expect(onlyDown.autoQualityUp, isFalse);
    });

    test('往返不丢：关过的仍关，开过的仍开', () {
      final off = PlaybackSettings.fromJson(
        PlaybackSettings.fromJson({'autoQuality': false}).toJson(),
      );
      expect(off.autoQualityDown, isFalse);
      expect(off.autoQualityUp, isFalse);
      final on = PlaybackSettings.fromJson(
        PlaybackSettings.fromJson({'autoQuality': true}).toJson(),
      );
      expect(on.autoQualityDown, isTrue);
      expect(on.autoQualityUp, isTrue);
      // 旧版兼容键写的是降档值。
      expect(
        PlaybackSettings.fromJson({'autoQuality': false}).toJson()['autoQuality'],
        isFalse,
      );
      expect(
        PlaybackSettings().toJson()['autoQuality'],
        isTrue,
      );
    });
  });

  group('v19 分级确认', () {
    final variants = [
      const HlsVariant(uri: 'u1080', bandwidth: 5000000, height: 1080),
      const HlsVariant(uri: 'u720', bandwidth: 2500000, height: 720),
      const HlsVariant(uri: 'u480', bandwidth: 1000000, height: 480),
    ];
    final t0 = DateTime(2026, 1, 1);

    test('严重降档（实测 < 当前档 × 0.5）：1 次即降', () {
      final c = AutoQualityController();
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 2000000,
          current: variants[0],
          now: t0,
        )?.uri,
        'u480',
      );
    });

    test('一般降档（0.5–0.8 倍）：仍需连续 2 次', () {
      final c = AutoQualityController();
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 3000000,
          current: variants[0],
          now: t0,
        ),
        isNull,
      );
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 3000000,
          current: variants[0],
          now: t0,
        )?.uri,
        'u720',
      );
    });

    test('正好 0.5 倍不算严重：仍需 2 次', () {
      final c = AutoQualityController();
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 2500000,
          current: variants[0],
          now: t0,
        ),
        isNull,
      );
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 2500000,
          current: variants[0],
          now: t0,
        ),
        isNotNull,
      );
    });

    test('升档默认关：强网也不升；手动开升档后仍需 2 次', () {
      final c = AutoQualityController();
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 8000000,
          current: variants[1],
          now: t0,
        ),
        isNull,
      );
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 8000000,
          current: variants[1],
          now: t0,
        ),
        isNull,
      );
      c.upgradeEnabled = true;
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 8000000,
          current: variants[1],
          now: t0,
        ),
        isNull,
      );
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 8000000,
          current: variants[1],
          now: t0,
        )?.uri,
        'u1080',
      );
    });

    test('降档开关关时：严重降档也不切', () {
      final c = AutoQualityController(
        downgradeEnabled: false,
        upgradeEnabled: false,
      );
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 1000000,
          current: variants[0],
          now: t0,
        ),
        isNull,
      );
    });
  });

  group('v19 手动切档 60 秒保护', () {
    final variants = [
      const HlsVariant(uri: 'u1080', bandwidth: 5000000, height: 1080),
      const HlsVariant(uri: 'u720', bandwidth: 2500000, height: 720),
      const HlsVariant(uri: 'u480', bandwidth: 1000000, height: 480),
    ];
    final t0 = DateTime(2026, 1, 1);

    test('手动切回高档后 60 秒内不自动降档，61 秒后恢复（待确认重数）', () {
      final c = AutoQualityController();
      // 手动切档前已有一次待确认：保护期应把它清掉。
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 3000000,
          current: variants[0],
          now: t0,
        ),
        isNull,
      );
      c.noteManualSwitch(now: t0);
      // 保护期内一般降档不切。
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 3000000,
          current: variants[0],
          now: t0.add(const Duration(seconds: 10)),
        ),
        isNull,
      );
      // 61 秒后恢复评估，但待确认已被清掉，第一次仍是“第 1 次”。
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 3000000,
          current: variants[0],
          now: t0.add(const Duration(seconds: 61)),
        ),
        isNull,
      );
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 3000000,
          current: variants[0],
          now: t0.add(const Duration(seconds: 61)),
        )?.uri,
        'u720',
      );
    });

    test('保护期内再次严重卡顿：仍立即降档', () {
      final c = AutoQualityController();
      c.noteManualSwitch(now: t0);
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 2000000,
          current: variants[0],
          now: t0.add(const Duration(seconds: 10)),
        )?.uri,
        'u480',
      );
    });

    test('手动切回“自动”解除保护：一般降档按正常次数确认', () {
      final c = AutoQualityController();
      c.noteManualSwitch(now: t0);
      c.clearManualProtection();
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 3000000,
          current: variants[0],
          now: t0.add(const Duration(seconds: 10)),
        ),
        isNull,
      );
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 3000000,
          current: variants[0],
          now: t0.add(const Duration(seconds: 10)),
        )?.uri,
        'u720',
      );
    });
  });

  group('v19 兜底口径不变', () {
    final variants = [
      const HlsVariant(uri: 'u1080', bandwidth: 5000000, height: 1080),
      const HlsVariant(uri: 'u720', bandwidth: 2500000, height: 720),
      const HlsVariant(uri: 'u480', bandwidth: 1000000, height: 480),
    ];
    final t0 = DateTime(2026, 1, 1);

    test('单档源不切、无实测不切、已是最低档不切', () {
      final c = AutoQualityController();
      expect(
        c.evaluate(
          variants: [variants.first],
          measuredBps: 100000,
          current: variants.first,
          now: t0,
        ),
        isNull,
      );
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: null,
          current: variants[0],
          now: t0,
        ),
        isNull,
      );
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 500000,
          current: variants[2],
          now: t0,
        ),
        isNull,
      );
    });

    test('冷静期 20 秒仍约束严重降档，过期后 1 次即降', () {
      final c = AutoQualityController();
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 2000000,
          current: variants[0],
          now: t0,
        )?.uri,
        'u480',
      );
      c.noteSwitched(now: t0);
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 1200000,
          current: variants[1],
          now: t0.add(const Duration(seconds: 10)),
        ),
        isNull,
      );
      expect(
        c.evaluate(
          variants: variants,
          measuredBps: 1200000,
          current: variants[1],
          now: t0.add(const Duration(seconds: 21)),
        )?.uri,
        'u480',
      );
    });
  });

  group('v19 网络判断', () {
    test('connectivity 结果映射', () {
      expect(
        networkKindFromConnectivity([ConnectivityResult.wifi]),
        NetworkKind.wifi,
      );
      expect(
        networkKindFromConnectivity([ConnectivityResult.mobile]),
        NetworkKind.mobile,
      );
      expect(
        networkKindFromConnectivity([ConnectivityResult.ethernet]),
        NetworkKind.ethernet,
      );
      expect(
        networkKindFromConnectivity([ConnectivityResult.none]),
        NetworkKind.unknown,
      );
      expect(
        networkKindFromConnectivity([ConnectivityResult.vpn]),
        NetworkKind.unknown,
      );
      expect(
        networkKindFromConnectivity(
          [ConnectivityResult.wifi, ConnectivityResult.vpn],
        ),
        NetworkKind.wifi,
      );
      expect(networkKindFromConnectivity([]), NetworkKind.unknown);
    });

    test('注入的 connectivity 结果直达映射', () async {
      expect(
        await probeNetworkKindAccurate(
          checkConnectivity: () async => [ConnectivityResult.mobile],
        ),
        NetworkKind.mobile,
      );
    });

    test('connectivity 抛错时回落启发式，不抛错', () async {
      final kind = await probeNetworkKindAccurate(
        checkConnectivity: () => throw StateError('no plugin'),
      );
      expect(kind, isA<NetworkKind>());
    });
  });
}
