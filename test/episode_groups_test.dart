import 'package:film_vault/core/episode_groups.dart';
import 'package:film_vault/core/models.dart';
import 'package:film_vault/ui/detail_page.dart';
import 'package:film_vault/ui/episode_group_chips.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_engine.dart';

VodDetail detailWithEpisodes(int count, {String sourceName = '线路一'}) {
  return VodDetail(
    item: const VodItem(siteKey: 'fake', id: 'd-1', name: '长剧'),
    sources: [
      PlaySource(
        sourceName,
        List.generate(
          count,
          (i) => Episode('第${i + 1}集', 'http://fake.example/e${i + 1}'),
        ),
      ),
    ],
  );
}

void main() {
  group('episodeGroups 纯逻辑', () {
    test('0 集为空；1 集只有一组 1-1；50 集只有一组 1-50', () {
      expect(episodeGroups(0), isEmpty);
      expect(episodeGroups(1).map((g) => g.label), ['1-1']);
      expect(episodeGroups(50).map((g) => g.label), ['1-50']);
    });

    test('51 集切两组；120 集切三组，尾组只到实有集数', () {
      expect(episodeGroups(51).map((g) => g.label), ['1-50', '51-51']);
      expect(episodeGroups(120).map((g) => g.label), [
        '1-50',
        '51-100',
        '101-120',
      ]);
      expect(episodeGroups(100).map((g) => g.label), ['1-50', '51-100']);
    });

    test('groupIndexForEpisode 落在正确的组', () {
      final groups = episodeGroups(120);
      expect(groupIndexForEpisode(groups, 0), 0);
      expect(groupIndexForEpisode(groups, 49), 0);
      expect(groupIndexForEpisode(groups, 50), 1);
      expect(groupIndexForEpisode(groups, 119), 2);
    });
  });

  group('EpisodeGroupChips', () {
    testWidgets('只有一组时不画；多组时点 chip 回调下标', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EpisodeGroupChips(
              groups: [EpisodeGroup(0, 50)],
              selectedIndex: 0,
              onSelected: (_) {},
            ),
          ),
        ),
      );
      expect(find.text('1-50'), findsNothing);

      var selected = -1;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EpisodeGroupChips(
              groups: episodeGroups(120),
              selectedIndex: 0,
              onSelected: (i) => selected = i,
            ),
          ),
        ),
      );
      expect(find.text('1-50'), findsOneWidget);
      expect(find.text('51-100'), findsOneWidget);
      expect(find.text('101-120'), findsOneWidget);
      await tester.tap(find.text('51-100'));
      expect(selected, 1);
    });
  });

  group('详情页选集分组', () {
    Future<void> pumpDetail(WidgetTester tester, int episodes) async {
      final fake = FakeVodClient(fakeSite)
        ..detailResult = detailWithEpisodes(episodes);
      final engine = FakeEngine([fakeSite], fake);
      await tester.pumpWidget(
        MaterialApp(
          home: DetailPage(
            store: storeWithFakeSite(),
            item: const VodItem(siteKey: 'fake', id: 'd-1', name: '长剧'),
            engine: engine,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('120 集：默认只显示 1-50 组，点 51-100 切组', (tester) async {
      await pumpDetail(tester, 120);
      expect(find.text('1-50'), findsOneWidget);
      expect(find.text('51-100'), findsOneWidget);
      expect(find.text('101-120'), findsOneWidget);
      expect(find.text('第1集'), findsOneWidget);
      expect(find.text('第50集'), findsOneWidget);
      expect(find.text('第51集'), findsNothing);
      await tester.tap(find.text('51-100'));
      await tester.pump();
      expect(find.text('第51集'), findsOneWidget);
      expect(find.text('第100集'), findsOneWidget);
      expect(find.text('第1集'), findsNothing);
      await tester.tap(find.text('101-120'));
      await tester.pump();
      expect(find.text('第101集'), findsOneWidget);
      expect(find.text('第120集'), findsOneWidget);
      expect(find.text('第100集'), findsNothing);
    });

    testWidgets('30 集：不出现分组 chips，全部集数直接列出', (tester) async {
      await pumpDetail(tester, 30);
      expect(find.text('1-50'), findsNothing);
      expect(find.text('第1集'), findsOneWidget);
      expect(find.text('第30集'), findsOneWidget);
    });
  });
}
