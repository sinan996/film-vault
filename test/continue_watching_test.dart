import 'package:film_vault/core/models.dart';
import 'package:film_vault/core/store.dart';
import 'package:film_vault/ui/continue_watching.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('剩余时间纯逻辑', () {
    test('formatClockMs：分:秒与时:分:秒', () {
      expect(formatClockMs(0), '0:00');
      expect(formatClockMs(65000), '1:05');
      expect(formatClockMs(603000), '10:03');
      expect(formatClockMs(3723000), '1:02:03');
    });

    test('remainingLabel：无总时长为空；看了一半给剩余；看完为空', () {
      const noDuration = HistoryEntry(
        item: VodItem(siteKey: 'fake', id: 'x', name: '片'),
        sourceName: '线路一',
        episodeName: '第1集',
        playUrl: 'http://fake.example/1',
      );
      expect(noDuration.remainingLabel, '');

      const half = HistoryEntry(
        item: VodItem(siteKey: 'fake', id: 'x', name: '片'),
        sourceName: '线路一',
        episodeName: '第1集',
        playUrl: 'http://fake.example/1',
        positionMs: 1350000,
        durationMs: 2700000,
      );
      expect(half.remainingLabel, '剩余 22:30');

      const finished = HistoryEntry(
        item: VodItem(siteKey: 'fake', id: 'x', name: '片'),
        sourceName: '线路一',
        episodeName: '第1集',
        playUrl: 'http://fake.example/1',
        positionMs: 2600000,
        durationMs: 2700000,
      );
      expect(finished.isFinished, isTrue);
      expect(finished.remainingLabel, '');
    });
  });

  group('继续观看卡片', () {
    testWidgets('卡片显示进度百分比与剩余时间', (tester) async {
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
      expect(find.text('继续观看'), findsOneWidget);
      expect(find.text('长剧'), findsOneWidget);
      // 第3集 · 已看 51% · 剩余 22:00
      expect(find.textContaining('已看 51%'), findsOneWidget);
      expect(find.textContaining('剩余 22:00'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
    });

    testWidgets('无总时长（直播/旧记录）不显示剩余', (tester) async {
      final store = AppStore();
      store.history.add(
        const HistoryEntry(
          item: VodItem(siteKey: 'fake', id: 'x', name: '直播'),
          sourceName: '线路一',
          episodeName: '直播中',
          playUrl: 'http://fake.example/live',
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ContinueWatchingRow(store: store)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('剩余'), findsNothing);
    });
  });
}
