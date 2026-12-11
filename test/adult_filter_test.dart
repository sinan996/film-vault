/// 成人内容自动隐藏（2026-12-11）：始终开启、无开关，保留 15 个源靠
/// 过滤藏掉成人分类/内容，不是一刀切掉源。
library;

import 'package:film_vault/core/adult_filter.dart';
import 'package:film_vault/core/discovery.dart';
import 'package:film_vault/core/live.dart';
import 'package:film_vault/core/models.dart';
import 'package:film_vault/core/recommend.dart';
import 'package:flutter_test/flutter_test.dart';

VodItem item({
  String name = '战狼2',
  String typeName = '动作',
  List<String> tags = const [],
  String remarks = '完结',
}) => VodItem(
  siteKey: 's1',
  id: name,
  name: name,
  typeName: typeName,
  tags: tags,
  remarks: remarks,
);

void main() {
  group('isAdultText 关键词', () {
    test('成人分类写法全部命中：伦理/理论/理伦/三级/写真热舞', () {
      for (final w in [
        '伦理片',
        '伦理',
        '理论片',
        '理伦片',
        '港台三级',
        '韩国伦理',
        '西方伦理',
        '日本伦理',
        '写真热舞',
        '成人',
        '色情',
        '限制级',
        '情色',
      ]) {
        expect(isAdultText(w), isTrue, reason: w);
      }
    });

    test('分隔符/全角/大小写变体也命中', () {
      expect(isAdultText('伦 理 片'), isTrue);
      expect(isAdultText('伦理　片'), isTrue);
      expect(isAdultText('ＪＡＶ'), isTrue);
      expect(isAdultText('jav'), isTrue);
      expect(isAdultText('JAV'), isTrue);
      expect(isAdultText('AV女优'), isTrue);
      expect(isAdultText('伦理-片'), isTrue);
      expect(isAdultText('理论/片'), isTrue);
    });

    test('正常内容不受影响：Avatar/Avengers 不因 AV 被误伤', () {
      for (final w in [
        '阿凡达',
        'Avatar',
        'Avengers',
        '复仇者联盟',
        '电影',
        '电视剧',
        '动漫',
        '纪录片',
        '动作',
        '爱情',
        '科幻',
        '喜剧',
        '战狼2',
        '西游记',
      ]) {
        expect(isAdultText(w), isFalse, reason: w);
      }
    });

    test('空值/空白不崩、不命中', () {
      expect(isAdultText(null), isFalse);
      expect(isAdultText(''), isFalse);
      expect(isAdultText('   '), isFalse);
      expect(isAdultCategory(null), isFalse);
      expect(isAdultCategory(''), isFalse);
    });
  });

  group('filterAdultItems / filterAdultClasses', () {
    test('片名/类型/标签/备注命中即整条去掉，正常条目保序保留', () {
      final items = [
        item(name: '战狼2'),
        item(name: '伦理片合集'),
        item(name: '普通片', typeName: '伦理'),
        item(name: '普通片2', tags: ['伦理片']),
        item(name: '普通片3', remarks: '限制级'),
        item(name: '西游记', typeName: '神话'),
      ];
      final out = filterAdultItems(items);
      expect(out.map((e) => e.name), ['战狼2', '西游记']);
    });

    test('演员/导演名明显成人指向即整条去掉，普通演员名不影响', () {
      final a = item(name: '某片');
      expect(isAdultItem(a, actors: ['AV女优']), isTrue);
      expect(isAdultItem(a, directors: ['JAV导演']), isTrue);
      expect(isAdultItem(a, actors: ['吴京']), isFalse);
      expect(isAdultItem(a, directors: ['张艺谋']), isFalse);
    });

    test('分类命中整个去掉，正常分类保留', () {
      final classes = [
        const VodClass('1', '动作'),
        const VodClass('2', '伦理片'),
        const VodClass('3', '理论片'),
        const VodClass('4', '喜剧'),
        const VodClass('5', '港台三级'),
      ];
      expect(
        filterAdultClasses(classes).map((c) => c.name),
        ['动作', '喜剧'],
      );
    });

    test('空列表/全成人列表不崩', () {
      expect(filterAdultItems([]), isEmpty);
      expect(filterAdultClasses([]), isEmpty);
      expect(filterAdultItems([item(name: '伦理片')]), isEmpty);
    });
  });

  group('发现层统一过一遍', () {
    test('相似片不推成人候选', () {
      final current = item(name: '战狼2', typeName: '动作');
      final out = similarItems(
        current: current,
        candidates: [
          item(name: '战狼3', typeName: '动作'),
          item(name: '伦理片', typeName: '动作'),
        ],
      );
      expect(out.map((e) => e.item.name), ['战狼3']);
    });

    test('排行榜不排成人条目', () {
      final out = rankItems(
        items: [
          item(name: '战狼2'),
          item(name: '伦理片'),
        ],
        favorites: const [],
        history: const [],
      );
      expect(out.map((e) => e.name), ['战狼2']);
    });

    test('专题片单不含成人条目，热搜词不含成人词', () {
      final favs = [item(name: '战狼2'), item(name: '伦理片')];
      final playlists = buildTopicPlaylists(
        favorites: favs,
        history: const [],
      );
      for (final p in playlists) {
        expect(p.items.map((e) => e.name), isNot(contains('伦理片')));
      }
      expect(
        hotSearchTerms(
          searchHistory: ['伦理片', '战狼2'],
          favoriteTitles: const [],
          historyTitles: const [],
        ),
        ['战狼2'],
      );
    });

    test('推荐不推成人候选', () {
      final out = recommend(
        favorites: [item(name: '战狼2')],
        history: const [],
        candidates: [
          item(name: '战狼3'),
          item(name: '伦理片合集'),
        ],
      );
      expect(out.map((e) => e.item.name), isNot(contains('伦理片合集')));
    });
  });

  group('直播', () {
    test('成人频道/成人分组整频道不展示', () {
      final channels = [
        const LiveChannel(name: 'CCTV-1', url: 'http://a/1.m3u8'),
        const LiveChannel(
          name: '伦理频道',
          url: 'http://a/2.m3u8',
          group: '成人',
        ),
        const LiveChannel(
          name: '普通台',
          url: 'http://a/3.m3u8',
          group: '伦理',
        ),
      ];
      final sections = groupLiveChannels(channels, (_) => false);
      final names = sections
          .expand((s) => s.channels)
          .map((c) => c.name)
          .toList();
      expect(names, ['CCTV-1']);
    });

    test('节目单成人标题那行不展示', () {
      final guide = XmltvGuide({
        'cctv1': [
          EpgProgram(
            DateTime(2026, 12, 11, 10),
            DateTime(2026, 12, 11, 11),
            '伦理片',
          ),
          EpgProgram(
            DateTime(2026, 12, 11, 11),
            DateTime(2026, 12, 11, 12),
            '午间剧场',
          ),
        ],
      });
      expect(
        epgDisplayLines(guide, 'cctv1', DateTime(2026, 12, 11, 10, 30)),
        ['下一档：午间剧场'],
      );
    });
  });
}
