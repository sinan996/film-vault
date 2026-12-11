import 'package:film_vault/core/models.dart';
import 'package:film_vault/core/store.dart';
import 'package:film_vault/ui/continue_watching.dart';
import 'package:film_vault/ui/design_tokens.dart';
import 'package:film_vault/ui/empty_state.dart';
import 'package:film_vault/ui/poster_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('字号三档落地', () {
    test('token 值：标题 16 / 副标题 13 / 元信息 11', () {
      expect(FvText.title, 16);
      expect(FvText.subtitle, 13);
      expect(FvText.meta, 11);
    });

    testWidgets('海报卡：片名副标题档、年份类型元信息档', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PosterCard(
              item: const VodItem(
                siteKey: 'fake',
                id: 'x',
                name: '片名',
                year: '2024',
                typeName: '电影',
              ),
              onTap: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final title = tester.widget<Text>(find.text('片名'));
      expect(title.style?.fontSize, FvText.subtitle);
      final meta = tester.widget<Text>(find.text('2024 · 电影'));
      expect(meta.style?.fontSize, FvText.meta);
    });

    testWidgets('继续观看卡：片名副标题档、进度元信息档', (tester) async {
      final store = AppStore();
      store.history.add(
        const HistoryEntry(
          item: VodItem(siteKey: 'fake', id: 'x', name: '长剧'),
          sourceName: '线路一',
          episodeName: '第3集',
          playUrl: 'http://fake.example/3',
          positionMs: 1380000,
          durationMs: 2700000,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ContinueWatchingRow(store: store)),
        ),
      );
      await tester.pumpAndSettle();
      final title = tester.widget<Text>(find.text('长剧'));
      expect(title.style?.fontSize, FvText.subtitle);
      final meta = tester.widget<Text>(find.textContaining('剩余 22:00'));
      expect(meta.style?.fontSize, FvText.meta);
    });

    testWidgets('统一空态消息是副标题档', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: EmptyState(
              icon: Icons.inbox_outlined,
              message: '这个站点暂时没有返回内容',
            ),
          ),
        ),
      );
      final msg = tester.widget<Text>(find.text('这个站点暂时没有返回内容'));
      expect(msg.style?.fontSize, FvText.subtitle);
    });
  });
}
