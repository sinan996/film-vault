import 'package:film_vault/core/models.dart';
import 'package:film_vault/core/store.dart';
import 'package:film_vault/main.dart';
import 'package:film_vault/ui/hero_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('字号档', () {
    test('档位系数：标准 1.0 / 大 1.15 / 特大 1.3', () {
      expect(FontSizeTier.standard.factor, 1.0);
      expect(FontSizeTier.large.factor, 1.15);
      expect(FontSizeTier.extraLarge.factor, 1.3);
      expect(FontSizeTier.standard.label, '标准');
      expect(FontSizeTier.large.label, '大');
      expect(FontSizeTier.extraLarge.label, '特大');
    });

    test('composeTextScaler：系统缩放 × 档位系数', () {
      // 系统 1.0 × 标准 1.0 = 1.0。
      expect(
        composeTextScaler(
          system: TextScaler.linear(1.0),
          tierFactor: FontSizeTier.standard.factor,
        ).scale(14),
        14,
      );
      // 系统 1.2 × 大 1.15 = 1.38：系统调大时应用内也跟着大。
      expect(
        composeTextScaler(
          system: TextScaler.linear(1.2),
          tierFactor: FontSizeTier.large.factor,
        ).scale(10),
        closeTo(13.8, 0.001),
      );
      // 系统 1.0 × 特大 1.3 = 1.3。
      expect(
        composeTextScaler(
          system: TextScaler.linear(1.0),
          tierFactor: FontSizeTier.extraLarge.factor,
        ).scale(10),
        closeTo(13.0, 0.001),
      );
    });

    test('store：档位落盘、重启后读回、越界值回落标准', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      expect(store.fontSizeTier, FontSizeTier.standard);
      await store.setFontSizeTier(FontSizeTier.extraLarge);
      expect(store.fontSizeTier, FontSizeTier.extraLarge);

      final reloaded = AppStore();
      await reloaded.load();
      expect(reloaded.fontSizeTier, FontSizeTier.extraLarge);

      // 越界值（比如旧版本写坏的）回落标准档，不闪退。
      SharedPreferences.setMockInitialValues({'fv_font_size_v1': 99});
      final broken = AppStore();
      await broken.load();
      expect(broken.fontSizeTier, FontSizeTier.standard);
    });

    test('store：档位进 WebDAV 同步（export/import 带上）', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      await store.setFontSizeTier(FontSizeTier.large);
      final exported = store.exportState();
      expect(exported['fontSizeTier'], FontSizeTier.large.index);

      final other = AppStore();
      await other.load();
      await other.importState(exported);
      expect(other.fontSizeTier, FontSizeTier.large);
    });

    testWidgets('合成缩放真的作用于正文', (tester) async {
      // 按 main.dart 同样的方式包一层：系统 1.2 × 大 1.15。
      final scaler = composeTextScaler(
        system: TextScaler.linear(1.2),
        tierFactor: FontSizeTier.large.factor,
      );
      double? seen;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(textScaler: scaler),
            child: Builder(
              builder: (context) {
                seen = MediaQuery.textScalerOf(context).scale(10);
                return const Text('正文', style: TextStyle(fontSize: 10));
              },
            ),
          ),
        ),
      );
      expect(seen, closeTo(13.8, 0.001));
      // 正文渲染高度跟着放大：10 号字 × 1.38 ≈ 13.8 行高以上。
      final size = tester.getSize(find.text('正文'));
      expect(size.height, greaterThan(13));
    });

    testWidgets('横幅标题钉死：2 倍缩放下也不放大', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2.0)),
            child: Scaffold(
              body: HeroBanner(
                items: const [
                  VodItem(siteKey: 'fake', id: 'x', name: '片名'),
                ],
                height: 200,
                onOpen: (_) {},
                isFavorite: (_) => false,
                onToggleFavorite: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final title = tester.widget<Text>(find.text('片名'));
      expect(title.textScaler, TextScaler.noScaling);
    });
  });
}
