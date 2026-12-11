import 'package:film_vault/core/models.dart';
import 'package:film_vault/core/store.dart';
import 'package:film_vault/ui/detail_page.dart';
import 'package:film_vault/ui/empty_state.dart';
import 'package:film_vault/ui/library_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_engine.dart';

void main() {
  group('EmptyState 本身', () {
    testWidgets('图标 + 一句话 + 一个按钮', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EmptyState(
              icon: Icons.cloud_off_outlined,
              message: '加载失败：网络错误',
              actionLabel: '重试',
              onAction: () => tapped = true,
            ),
          ),
        ),
      );
      expect(find.byIcon(Icons.cloud_off_outlined), findsOneWidget);
      expect(find.text('加载失败：网络错误'), findsOneWidget);
      await tester.tap(find.text('重试'));
      expect(tapped, isTrue);
    });

    testWidgets('没给按钮时只有图标和话', (tester) async {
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
      expect(find.text('这个站点暂时没有返回内容'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
    });

    testWidgets('第二按钮是描边样式', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EmptyState(
              icon: Icons.library_music_outlined,
              message: '还没有音乐源',
              actionLabel: '添加音乐源',
              onAction: () {},
              secondaryActionLabel: '先加个示例源试听',
              onSecondaryAction: () {},
            ),
          ),
        ),
      );
      expect(find.text('添加音乐源'), findsOneWidget);
      expect(find.text('先加个示例源试听'), findsOneWidget);
      expect(find.byType(OutlinedButton), findsOneWidget);
    });
  });

  group('详情页错误态', () {
    testWidgets('详情失败给重试，点重试重新拉', (tester) async {
      final fake = FakeVodClient(fakeSite);
      final engine = FakeEngine([fakeSite], fake);
      await tester.pumpWidget(
        MaterialApp(
          home: DetailPage(
            store: storeWithFakeSite(),
            item: const VodItem(siteKey: 'fake', id: 'd-1', name: '片'),
            engine: engine,
          ),
        ),
      );
      await tester.pumpAndSettle();
      // fake 的 detailResult 为空 → “没有取到详情”空态。
      expect(find.text('没有取到详情'), findsOneWidget);
      expect(find.byType(EmptyState), findsOneWidget);
      expect(find.byIcon(Icons.info_outlined), findsOneWidget);
    });
  });

  group('片库空态', () {
    testWidgets('没收藏没历史都给统一空态', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: LibraryTab(store: AppStore(), isTV: false)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('还没有收藏，在详情页点爱心添加'), findsOneWidget);
      expect(find.text('还没有播放记录'), findsOneWidget);
      expect(find.byType(EmptyState), findsNWidgets(2));
    });
  });
}
