import 'package:film_vault/core/models.dart';
import 'package:film_vault/core/store.dart';
import 'package:film_vault/ui/library_tab.dart';
import 'package:film_vault/ui/search_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _item = VodItem(siteKey: 'fake', id: 'x', name: '测试片');

HistoryEntry _history(String name) => HistoryEntry(
  item: VodItem(siteKey: 'fake', id: name, name: name),
  sourceName: '线路一',
  episodeName: '第1集',
  playUrl: 'http://fake.example/1',
  positionMs: 60000,
  durationMs: 600000,
);

void main() {
  group('访客模式（store）', () {
    test('开关落盘、重启后读回', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      expect(store.guestMode, isFalse);
      await store.setGuestMode(true);
      expect(store.guestMode, isTrue);
      final reloaded = AppStore();
      await reloaded.load();
      expect(reloaded.guestMode, isTrue);
      await reloaded.setGuestMode(false);
      final reloaded2 = AppStore();
      await reloaded2.load();
      expect(reloaded2.guestMode, isFalse);
    });

    test('访客模式下新历史事前不记：addHistory 不写盘、不进列表', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      await store.setGuestMode(true);
      await store.addHistory(_history('片A'));
      expect(store.history, isEmpty);
      // 偏好里也没有这条历史：不是“写了再删”，是根本没产生。
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('fv_history_v1'), isNull);
      // 关掉访客再记：正常写入。
      await store.setGuestMode(false);
      await store.addHistory(_history('片A'));
      expect(store.history.length, 1);
    });

    test('访客模式下搜索历史事前不记，关闭后恢复记录', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      await store.addSearchHistory('旧词');
      expect(store.searchHistory.items, ['旧词']);
      await store.setGuestMode(true);
      await store.addSearchHistory('新词');
      expect(store.searchHistory.items, ['旧词']);
      await store.setGuestMode(false);
      await store.addSearchHistory('新词');
      expect(store.searchHistory.items, ['新词', '旧词']);
    });

    test('访客模式下已有数据还在：关掉就恢复，不是删除', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      await store.addHistory(_history('片A'));
      await store.toggleFavorite(_item);
      await store.setGuestMode(true);
      // 数据本身没动，只是界面藏起来。
      expect(store.history.length, 1);
      expect(store.favorites.length, 1);
      await store.setGuestMode(false);
      expect(store.history.length, 1);
      expect(store.favorites.length, 1);
    });

    test('访客模式下 historyOf 不透出断点', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      await store.addHistory(_history('片A'));
      expect(store.historyOf(_history('片A').item), isNotNull);
      await store.setGuestMode(true);
      expect(store.historyOf(_history('片A').item), isNull);
    });

    test('访客模式不同步：export 里没有它，import 不改它', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      await store.setGuestMode(true);
      expect(store.exportState().containsKey('guestMode'), isFalse);
      final other = AppStore();
      await other.load();
      // 本机访客是关的；导入一份（不含 guestMode 的）同步数据后仍应是关的。
      await other.setGuestMode(false);
      await other.importState(store.exportState());
      expect(other.guestMode, isFalse);
    });
  });

  group('访客模式（界面）', () {
    testWidgets('片库：访客模式下收藏与历史都显示“已隐藏”，不露片名', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      await store.addHistory(_history('片A'));
      await store.toggleFavorite(_item);
      await store.setGuestMode(true);
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: LibraryTab(store: store, isTV: false))),
      );
      await tester.pumpAndSettle();
      expect(find.text('访客模式已隐藏收藏，关闭访客模式后恢复'), findsOneWidget);
      expect(find.text('访客模式已隐藏播放历史，关闭访客模式后恢复'), findsOneWidget);
      expect(find.text('测试片'), findsNothing);
      expect(find.text('片A · 第1集'), findsNothing);
    });

    testWidgets('片库：关掉访客后收藏与历史恢复显示', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      await store.addHistory(_history('片A'));
      await store.toggleFavorite(_item);
      await store.setGuestMode(true);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            // 真实外壳里包着 ListenableBuilder（shell.dart），store 变了会重建；
            // 测试里同样包一层，否则开关切换后页面不会自己刷新。
            body: ListenableBuilder(
              listenable: store,
              builder: (context, _) =>
                  LibraryTab(store: store, isTV: false),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('测试片'), findsNothing);
      await store.setGuestMode(false);
      await tester.pumpAndSettle();
      expect(find.text('测试片'), findsOneWidget);
      expect(find.text('片A · 第1集'), findsOneWidget);
    });

    testWidgets('搜索起始页：访客模式下不显示搜索历史与“来自收藏与观看历史”', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      await store.addSearchHistory('旧词');
      await store.addHistory(_history('片A'));
      await store.toggleFavorite(_item);
      await store.setGuestMode(true);
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: SearchTab(store: store, isTV: false))),
      );
      await tester.pumpAndSettle();
      expect(find.text('旧词'), findsNothing);
      expect(find.text('搜索历史'), findsNothing);
      expect(find.text('来自收藏与观看历史'), findsNothing);
      expect(find.text('测试片'), findsNothing);
      expect(find.text('片A'), findsNothing);
    });
  });
}
