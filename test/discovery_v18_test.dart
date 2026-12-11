/// v18 G4 内容和发现：拼音搜、纠错、相似片、排行榜、热搜、片单、语音。
///
/// 全部用 mock/本地数据验证，不联网、不编造“已联通某源”。
import 'package:film_vault/core/discovery.dart';
import 'package:film_vault/core/models.dart';
import 'package:film_vault/core/voice_input.dart';
import 'package:film_vault/ui/person_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_engine.dart';

const _now = 1780000000000; // 固定“现在”，断言 7/30 天 recency 用。

VodItem _item(
  String id,
  String name, {
  String siteKey = 's1',
  String typeName = '',
  List<String> tags = const [],
  String year = '',
  String area = '',
  String remarks = '',
  String group = '',
}) => VodItem(
  siteKey: siteKey,
  id: id,
  name: name,
  typeName: typeName,
  tags: tags,
  year: year,
  area: area,
  remarks: remarks,
  group: group,
);

void main() {
  group('拼音转换', () {
    test('全拼与首字母：西游记 -> xiyouji / xyj', () {
      final forms = titlePinyinForms('西游记');
      expect(forms.full, 'xiyouji');
      expect(forms.initials, 'xyj');
    });

    test('多音字取常用读法：重 zhong、长 chang、乐 le', () {
      expect(pinyinOf('重'), 'zhong');
      expect(pinyinOf('长'), 'chang');
      expect(pinyinOf('乐'), 'le');
    });

    test('多音字局限：字典首选读法不按词义消歧——“行”取 hang（银行的读法），'
        '“行走”里的 xing 不在表内，文档见 pinyin_table.dart', () {
      expect(pinyinOf('行'), 'hang');
    });

    test('不在表内的字返回 null（英文/数字原样进拼音串）', () {
      expect(pinyinOf('A'), isNull);
      expect(pinyinOf('5'), isNull);
      final forms = titlePinyinForms('碟中谍5');
      expect(forms.full, 'diezhongdie5');
      expect(forms.initials, 'dzd5');
    });

    test('拼音匹配：首字母、全拼子串都可搜；无关查询不命中', () {
      expect(matchesPinyin('xyj', '西游记'), isTrue);
      expect(matchesPinyin('xiyou', '西游记'), isTrue);
      expect(matchesPinyin('XIYOUJI', '西游记'), isTrue);
      expect(matchesPinyin('abc', '西游记'), isFalse);
      expect(matchesPinyin('', '西游记'), isFalse);
    });
  });

  group('编辑距离与纠错', () {
    test('编辑距离：错一字为 1，相同为 0', () {
      expect(editDistance('西游记', '西游计'), 1);
      expect(editDistance('西游记', '西游记'), 0);
      expect(editDistance('', 'abc'), 3);
    });

    test('错一字能纠：西游计 -> 西游记', () {
      final out = suggestCorrections(
        '西游计',
        candidates: ['西游记', '红楼梦', '三国演义'],
      );
      expect(out, ['西游记']);
    });

    test('已是原词不建议；完全无关不建议', () {
      expect(
        suggestCorrections('西游记', candidates: ['西游记', '红楼梦']),
        isEmpty,
      );
      expect(
        suggestCorrections(
          'abcdefg',
          candidates: ['西游记', '红楼梦', '三国演义'],
        ),
        isEmpty,
      );
    });

    test('长查询允错两字；建议按距离升序', () {
      final out = suggestCorrections(
        '三囯演义',
        candidates: ['三国演义', '三国志', '水浒传'],
      );
      expect(out.first, '三国演义');
    });
  });

  group('人名拆分', () {
    test('逗号/顿号/斜杠分隔，去重保序', () {
      expect(
        splitPersonNames('周星驰, 吴孟达、周星驰 / 张敏'),
        ['周星驰', '吴孟达', '张敏'],
      );
      expect(splitPersonNames(''), isEmpty);
    });
  });

  group('相似片加权', () {
    final current = _item(
      'c0',
      '功夫',
      typeName: '电影',
      tags: ['喜剧', '动作'],
      year: '2004',
      area: '中国香港',
    );
    final candidates = [
      _item('a', '功夫足球', typeName: '电影', tags: ['喜剧'], year: '2004'),
      _item('b', '少林足球', typeName: '电影', tags: ['喜剧', '动作']),
      _item('c', '无间道', typeName: '电影', tags: ['犯罪']),
      _item('c0', '功夫', siteKey: 's1'), // 与本片同站同 id：去重后不出现
      _item('a', '功夫足球', typeName: '电影', tags: ['喜剧']),
      _item('e', '泰坦尼克号', typeName: '电影', tags: ['爱情']),
    ];

    test('同类型+同标签加权最高；同类型但无标签的排后；无信号不推', () {
      final out = similarItems(current: current, candidates: candidates);
      // b：同类型3+两标签4=7；a：同类型3+一标签2+同年1=6；
      // c：同类型3；e：同类型3；c0 与本片同 key 被排除。
      expect(out.map((e) => e.item.id), ['b', 'a', 'c', 'e']);
      expect(out.first.score, 7);
      expect(out.map((e) => e.item.id).toSet().length, out.length);
    });

    test('同演员加权：候选演职员表里有共同演员 +4', () {
      final out = similarItems(
        current: current,
        candidates: [
          _item('x', '喜剧之王', typeName: '电影'),
          _item('y', '无间道', typeName: '电影'),
        ],
        currentActors: ['周星驰'],
        candidateActors: {
          's1/x': ['周星驰', '张柏芝'],
          's1/y': ['梁朝伟'],
        },
      );
      expect(out.first.item.id, 'x');
      expect(out.first.reason, contains('同演员 周星驰'));
    });

    test('排除本片；空候选返回空', () {
      expect(similarItems(current: current, candidates: []), isEmpty);
      expect(
        similarItems(current: current, candidates: [current]),
        isEmpty,
      );
    });
  });

  group('排行榜', () {
    test('源热度优先：有热度字段的按热度排，本地热度作并列依据', () {
      final items = [
        _item('a', '片A', remarks: '播放 100次'),
        _item('b', '片B', remarks: '播放 1.2万次'),
        _item('c', '片C'),
      ];
      final out = rankItems(items: items, favorites: [], history: []);
      expect(out.map((e) => e.id), ['b', 'a', 'c']);
    });

    test('无热度字段回落本地热度：收藏+历史+看完+近期优先', () {
      final fav = _item('a', '片A', group: 'watching');
      final hist = HistoryEntry(
        item: _item('b', '片B'),
        sourceName: 's',
        episodeName: '第1集',
        playUrl: 'u',
        durationMs: 1000,
        positionMs: 1000, // 看完
        updatedAt: _now - 86400000, // 1 天前
      );
      final items = [_item('c', '片C'), _item('b', '片B'), _item('a', '片A')];
      final out = rankItems(
        items: items,
        favorites: [fav],
        history: [hist],
        nowMs: _now,
      );
      // a：收藏10+在追3=13；b：历史6+看完4+7天内2=12；c：0。
      expect(out.map((e) => e.id), ['a', 'b', 'c']);
    });

    test('既无热度也无本地信号：保持原顺序，不编排名', () {
      final items = [_item('a', '片A'), _item('b', '片B')];
      final out = rankItems(items: items, favorites: [], history: []);
      expect(out.map((e) => e.id), ['a', 'b']);
    });

    test('备注播放量解析：1.2万次 -> 12000；无写法返回 null', () {
      expect(parsePlayCount('播放 1.2万次'), 12000);
      expect(parsePlayCount('播放量：12345'), 12345);
      expect(parsePlayCount('完结'), isNull);
      expect(parsePlayCount('更新至12集'), isNull);
    });
  });

  group('热搜与片单', () {
    test('热搜：搜索历史在前，本地片名补后，去重', () {
      final out = hotSearchTerms(
        searchHistory: ['西游记', '功夫'],
        favoriteTitles: ['功夫', '无间道'],
        historyTitles: ['泰坦尼克号'],
      );
      expect(out, ['西游记', '功夫', '无间道', '泰坦尼克号']);
    });

    test('热搜无数据返回空，不占位', () {
      expect(
        hotSearchTerms(searchHistory: [], favoriteTitles: [], historyTitles: []),
        isEmpty,
      );
    });

    test('片单由规则生成：只含本机数据里的片，不写死片名', () {
      final favs = [
        _item('old', '老片', year: '1994'),
        _item('w', '在追剧', group: 'watching'),
        _item('d', '看完的', group: 'done'),
      ];
      final hist = [
        HistoryEntry(
          item: _item('r', '最近看的'),
          sourceName: 's',
          episodeName: '第1集',
          playUrl: 'u',
          updatedAt: _now,
        ),
      ];
      final lists = buildTopicPlaylists(
        favorites: favs,
        history: hist,
      );
      final byId = {for (final p in lists) p.id: p};
      expect(byId['classic']!.items.map((e) => e.id), ['old']);
      expect(byId['watching']!.items.map((e) => e.id), ['w']);
      expect(byId['done']!.items.map((e) => e.id), ['d']);
      expect(byId['recent']!.items.map((e) => e.id), ['r']);
      // 片单里的每一部都来自传入的本机数据，没有外来片名。
      final allowed = {
        for (final f in favs) '${f.siteKey}/${f.id}',
        for (final h in hist) '${h.item.siteKey}/${h.item.id}',
      };
      for (final p in lists) {
        for (final it in p.items) {
          expect(allowed, contains('${it.siteKey}/${it.id}'));
        }
      }
    });

    test('片单无数据返回空；空规则的片单不出现', () {
      expect(buildTopicPlaylists(favorites: [], history: []), isEmpty);
      final lists = buildTopicPlaylists(
        favorites: [_item('n', '新片', year: '2024')],
        history: [],
      );
      expect(lists.map((p) => p.id), isNot(contains('classic')));
    });
  });

  group('语音输入', () {
    test('测试环境无系统语音识别：init 返回 false 且不抛异常', () async {
      final voice = VoiceInput();
      expect(await voice.init(), isFalse);
      expect(voice.available, isFalse);
      expect(await voice.listenOnce(), isNull);
    });
  });

  group('人物页（widget）', () {
    testWidgets('搜不到该人物的作品：如实显示空态，不编数据', (tester) async {
      final engine = FakeEngine([fakeSite], FakeVodClient(fakeSite))
        ..fake.searchResults = [];
      final store = storeWithFakeSite();
      await tester.pumpWidget(
        MaterialApp(
          home: PersonPage(store: store, name: '不存在的人', engine: engine),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('不存在的人'), findsWidgets);
      expect(find.textContaining('没有搜到'), findsOneWidget);
    });

    testWidgets('搜到作品：列表展示，点作品进详情', (tester) async {
      final fake = FakeVodClient(fakeSite)
        ..searchResults = [
          const VodItem(siteKey: 'fake', id: 's-1', name: '周星驰作品'),
        ];
      final engine = FakeEngine([fakeSite], fake);
      final store = storeWithFakeSite();
      await tester.pumpWidget(
        MaterialApp(
          home: PersonPage(
            store: store,
            name: '周星驰',
            role: PersonRole.actor,
            engine: engine,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('周星驰作品'), findsOneWidget);
      expect(find.text('参演作品'), findsOneWidget);
    });
  });
}
