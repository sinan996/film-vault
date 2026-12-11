import 'package:film_vault/ui/design_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('设计 token', () {
    test('圆角档位按尺寸递增，常用值与旧页面一致', () {
      expect(FvRadius.xs, 4);
      expect(FvRadius.sm, 6);
      expect(FvRadius.md, 8);
      expect(FvRadius.lg, 12);
      expect(FvRadius.xl, 14);
      expect(FvRadius.xxl, 16);
      expect(FvRadius.pill, 20);
      expect(FvRadius.lgR.topLeft.x, 12);
      expect(FvRadius.xlR.topLeft.x, 14);
    });

    test('间距档位按尺寸递增', () {
      expect(
        [
          FvSpacing.xxs,
          FvSpacing.xs,
          FvSpacing.sm,
          FvSpacing.md,
          FvSpacing.lg,
          FvSpacing.xl,
          FvSpacing.xxl,
        ],
        [4, 6, 8, 12, 16, 20, 24],
      );
    });

    test('卡片阴影：激活比平时更糊，偏移一致', () {
      final idle = FvShadows.card(Colors.black);
      final active = FvShadows.card(Colors.black, active: true);
      expect(idle.blurRadius, 8);
      expect(active.blurRadius, 20);
      expect(idle.offset, active.offset);
      expect(FvShadows.poster(Colors.black).blurRadius, 18);
      expect(FvShadows.cover(Colors.black).blurRadius, 40);
    });

    test('字号三档：标题 > 副标题 > 元信息', () {
      expect(FvText.title, 16);
      expect(FvText.subtitle, 13);
      expect(FvText.meta, 11);
    });
  });
}
