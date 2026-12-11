/// v17：追剧提醒 / 收藏分组 / 本地推荐。
/// 纯函数（更新判定、节流、推荐）直接测；store 层用 fake 站 + mock
/// SharedPreferences 测落盘与检查入口；片库分组 UI 用 widget 测试。
/// 不碰网络：详情一律走 fake 客户端。10 秒单片超时只在代码里
/// 用 `.timeout(followDetailTimeout)` 落地，未做墙钟测试（见报告）。
import 'package:film_vault/core/cms_api.dart';
import 'package:film_vault/core/follow_updates.dart';
import 'package:film_vault/core/models.dart';
import 'package:film_vault/core/recommend.dart';
import 'package:film_vault/core/source_engine.dart';
import 'package:film_vault/core/store.dart';
import 'package:film_vault/core/vod_client.dart';
import 'package:film_vault/ui/library_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_engine.dart';

const _now = 1780000000000;
const _hour = 3600000;

VodItem _item(String id, [String name = '']) =>
    VodItem(siteKey: 'fake', id: id, name: name.isEmpty ? '剧-$id' : name);

VodDetail _detail(String id, int episodes, {String prefix = '第'}) =>
    VodDetail(
      item: _item(id),
      sources: [
        PlaySource(
          '线路一',
          List.generate(episodes, (i) => Episode('$prefix${i + 1}集', 'u$i')),
        ),
      ],
    );

HistoryEntry _history(
  VodItem item, {
  String episodeName = '第10集',
  int positionMs = 60000,
  int durationMs = 600000,
}) => HistoryEntry(
  item: item,
  sourceName: '线路一',
  episodeName: episodeName,
  playUrl: 'http://fake.example/1',
  positionMs: positionMs,
  durationMs: durationMs,
);

/// 按 id 返回详情的 fake 客户端：可指定某片拉取失败、记调用次数。
class _DetailClient implements VodClient {
  final Map<String, VodDetail?> details;
  final Set<String> failIds;
  int calls = 0;
  final List<String> calledIds = [];

  _DetailClient(this.details, {this.failIds = const {}});

  @override
  SiteConfig get site => fakeSite;

  @override
  Future<List<VodClass>> classes() async => const [];

  @override
  Future<CmsPage> videolist({
    String? typeId,
    String? keyword,
    int page = 1,
  }) async => throw UnimplementedError();

  @override
  Future<CmsPage> search(String keyword, {int page = 1}) =>
      videolist(keyword: keyword, page: page);

  @override
  Future<VodDetail?> detail(String id) async {
    calls++;
    calledIds.add(id);
    if (failIds.contains(id)) throw Exception('fake fail');
    return details[id];
  }
}

class _DetailEngine extends SourceEngine {
  final VodClient client;
  _DetailEngine(this.client) : super(const [fakeSite]);

  @override
  VodClient? clientFor(String siteKey) => client;
}

void main() {
  group('更新判定（checkUpdate 纯函数）', () {
    test('首次检查只建基线，不报更新', () {
      final r = checkUpdate(
        _item('a'),
        null,
        latestEpisodeCount: 10,
        latestEpisodeName: '第10集',
        finished: false,
        nowMs: _now,
      );
      expect(r.hasUpdate, isFalse);
      expect(r.newEpisodeCount, 0);
      expect(r.lastKnownEpisodeCount, 10);
      expect(r.lastKnownLatestEpisodeName, '第10集');
      expect(r.lastCheckedAt, _now);
    });

    test('长出新集报更新并记新增数', () {
      final old = FollowRecord(
        siteKey: 'fake',
        id: 'a',
        name: '剧-a',
        lastKnownEpisodeCount: 10,
        lastKnownLatestEpisodeName: '第10集',
        lastCheckedAt: _now - _hour,
      );
      final r = checkUpdate(
        _item('a'),
        old,
        latestEpisodeCount: 12,
        latestEpisodeName: '第12集',
        finished: false,
        nowMs: _now,
      );
      expect(r.hasUpdate, isTrue);
      expect(r.newEpisodeCount, 2);
      expect(r.lastKnownEpisodeCount, 12);
    });

    test('没长新集不报更新', () {
      final old = FollowRecord(
        siteKey: 'fake',
        id: 'a',
        name: '剧-a',
        lastKnownEpisodeCount: 10,
        lastCheckedAt: _now - _hour,
      );
      final r = checkUpdate(
        _item('a'),
        old,
        latestEpisodeCount: 10,
        latestEpisodeName: '第10集',
        finished: false,
        nowMs: _now,
      );
      expect(r.hasUpdate, isFalse);
      expect(r.newEpisodeCount, 0);
    });

    test('已看完不提醒，但已知集数照常更新', () {
      final old = FollowRecord(
        siteKey: 'fake',
        id: 'a',
        name: '剧-a',
        lastKnownEpisodeCount: 10,
        lastCheckedAt: _now - _hour,
      );
      final r = checkUpdate(
        _item('a'),
        old,
        latestEpisodeCount: 12,
        latestEpisodeName: '第12集',
        finished: true,
        nowMs: _now,
      );
      expect(r.hasUpdate, isFalse);
      expect(r.newEpisodeCount, 0);
      expect(r.lastKnownEpisodeCount, 12);
    });

    test('没长新集时上一波未读提醒保留，不被空检查吞掉', () {
      final old = FollowRecord(
        siteKey: 'fake',
        id: 'a',
        name: '剧-a',
        lastKnownEpisodeCount: 12,
        lastCheckedAt: _now - _hour,
        hasUpdate: true,
        newEpisodeCount: 2,
      );
      final r = checkUpdate(
        _item('a'),
        old,
        latestEpisodeCount: 12,
        latestEpisodeName: '第12集',
        finished: false,
        nowMs: _now,
      );
      expect(r.hasUpdate, isTrue);
      expect(r.newEpisodeCount, 2);
    });

    test('已看完清掉旧的未读提醒', () {
      final old = FollowRecord(
        siteKey: 'fake',
        id: 'a',
        name: '剧-a',
        lastKnownEpisodeCount: 12,
        lastCheckedAt: _now - _hour,
        hasUpdate: true,
        newEpisodeCount: 2,
      );
      final r = checkUpdate(
        _item('a'),
        old,
        latestEpisodeCount: 12,
        latestEpisodeName: '第12集',
        finished: true,
        nowMs: _now,
      );
      expect(r.hasUpdate, isFalse);
      expect(r.newEpisodeCount, 0);
    });

    test('再长新集时新增数在未读数上累加', () {
      final old = FollowRecord(
        siteKey: 'fake',
        id: 'a',
        name: '剧-a',
        lastKnownEpisodeCount: 12,
        lastCheckedAt: _now - _hour,
        hasUpdate: true,
        newEpisodeCount: 2,
      );
      final r = checkUpdate(
        _item('a'),
        old,
        latestEpisodeCount: 13,
        latestEpisodeName: '第13集',
        finished: false,
        nowMs: _now,
      );
      expect(r.hasUpdate, isTrue);
      expect(r.newEpisodeCount, 3);
    });
  });

  group('节流与集数提取', () {
    test('shouldCheck：无记录要查，1 小时内不重复查，满 1 小时再查', () {
      expect(shouldCheck(null, _now), isTrue);
      final recent = FollowRecord(
        siteKey: 'fake',
        id: 'a',
        name: '剧-a',
        lastCheckedAt: _now - 30 * 60 * 1000,
      );
      expect(shouldCheck(recent, _now), isFalse);
      final stale = FollowRecord(
        siteKey: 'fake',
        id: 'a',
        name: '剧-a',
        lastCheckedAt: _now - _hour,
      );
      expect(shouldCheck(stale, _now), isTrue);
      final older = FollowRecord(
        siteKey: 'fake',
        id: 'a',
        name: '剧-a',
        lastCheckedAt: _now - _hour - 1,
      );
      expect(shouldCheck(older, _now), isTrue);
    });

    test('latestEpisodeInfo：取集数最多的线路，空详情为 0', () {
      expect(latestEpisodeInfo(null), (count: 0, latestName: ''));
      final d = VodDetail(
        item: _item('a'),
        sources: const [
          PlaySource('短线路', [Episode('第1集', 'u1')]),
          PlaySource(
            '长线路',
            [Episode('第1集', 'u1'), Episode('第2集', 'u2')],
          ),
        ],
      );
      expect(latestEpisodeInfo(d), (count: 2, latestName: '第2集'));
      expect(
        latestEpisodeInfo(const VodDetail(item: VodItem(siteKey: '', id: '', name: ''))),
        (count: 0, latestName: ''),
      );
    });
  });

  group('检查流程（checkWatchingUpdates）', () {
    test('一部更新、一部不变：只报更新的那部', () async {
      final client = _DetailClient({
        'a': _detail('a', 12),
        'b': _detail('b', 8),
      });
      final out = await checkWatchingUpdates(
        watching: [_item('a'), _item('b')],
        existing: [
          FollowRecord(
            siteKey: 'fake',
            id: 'a',
            name: '剧-a',
            lastKnownEpisodeCount: 10,
            lastCheckedAt: 0,
          ),
          FollowRecord(
            siteKey: 'fake',
            id: 'b',
            name: '剧-b',
            lastKnownEpisodeCount: 8,
            lastCheckedAt: 0,
          ),
        ],
        history: const [],
        fetchDetail: (item) => client.detail(item.id),
        nowMs: _now,
      );
      expect(out.length, 2);
      final a = out.firstWhere((r) => r.id == 'a');
      final b = out.firstWhere((r) => r.id == 'b');
      expect(a.hasUpdate, isTrue);
      expect(a.newEpisodeCount, 2);
      expect(b.hasUpdate, isFalse);
      expect(client.calls, 2);
    });

    test('单片拉取失败静默：保留旧记录，不影响其他片', () async {
      final client = _DetailClient(
        {'a': _detail('a', 12), 'b': _detail('b', 9)},
        failIds: {'a'},
      );
      final oldA = FollowRecord(
        siteKey: 'fake',
        id: 'a',
        name: '剧-a',
        lastKnownEpisodeCount: 10,
        lastCheckedAt: 0,
      );
      final out = await checkWatchingUpdates(
        watching: [_item('a'), _item('b')],
        existing: [
          oldA,
          FollowRecord(
            siteKey: 'fake',
            id: 'b',
            name: '剧-b',
            lastKnownEpisodeCount: 8,
            lastCheckedAt: 0,
          ),
        ],
        history: const [],
        fetchDetail: (item) => client.detail(item.id),
        nowMs: _now,
      );
      // 失败的 a 原样保留（lastCheckedAt 不更新，下次还会再试）；
      // b 正常查出更新。
      expect(out.firstWhere((r) => r.id == 'a').lastCheckedAt, 0);
      expect(out.firstWhere((r) => r.id == 'b').hasUpdate, isTrue);
      expect(client.calledIds, ['a', 'b']);
    });

    test('已看完（进度 ≥95%）的不提醒', () async {
      final client = _DetailClient({'a': _detail('a', 12)});
      final out = await checkWatchingUpdates(
        watching: [_item('a')],
        existing: [
          FollowRecord(
            siteKey: 'fake',
            id: 'a',
            name: '剧-a',
            lastKnownEpisodeCount: 10,
            lastCheckedAt: 0,
          ),
        ],
        history: [
          _history(
            _item('a'),
            episodeName: '第10集',
            positionMs: 570000,
            durationMs: 600000,
          ),
        ],
        fetchDetail: (item) => client.detail(item.id),
        nowMs: _now,
      );
      expect(out.single.hasUpdate, isFalse);
      expect(out.single.lastKnownEpisodeCount, 12);
    });

    test('已看到最新一集（集名相等）的不提醒', () async {
      final client = _DetailClient({'a': _detail('a', 10)});
      final out = await checkWatchingUpdates(
        watching: [_item('a')],
        existing: [
          FollowRecord(
            siteKey: 'fake',
            id: 'a',
            name: '剧-a',
            lastKnownEpisodeCount: 8,
            lastCheckedAt: 0,
          ),
        ],
        history: [
          _history(
            _item('a'),
            episodeName: '第10集',
            positionMs: 60000,
            durationMs: 600000,
          ),
        ],
        fetchDetail: (item) => client.detail(item.id),
        nowMs: _now,
      );
      expect(out.single.hasUpdate, isFalse);
    });

    test('节流：1 小时内第二次检查不再拉详情', () async {
      final client = _DetailClient({'a': _detail('a', 12)});
      final args = (
        watching: [_item('a')],
        existing: [
          FollowRecord(
            siteKey: 'fake',
            id: 'a',
            name: '剧-a',
            lastKnownEpisodeCount: 10,
            lastCheckedAt: 0,
          ),
        ],
        history: const <HistoryEntry>[],
        fetchDetail: (item) => client.detail(item.id),
      );
      final first = await checkWatchingUpdates(
        watching: args.watching,
        existing: args.existing,
        history: args.history,
        fetchDetail: args.fetchDetail,
        nowMs: _now,
      );
      expect(first.single.hasUpdate, isTrue);
      expect(client.calls, 1);
      final second = await checkWatchingUpdates(
        watching: args.watching,
        existing: first,
        history: args.history,
        fetchDetail: args.fetchDetail,
        nowMs: _now + 30 * 60 * 1000,
      );
      expect(client.calls, 1);
      expect(second.single.hasUpdate, isTrue);
    });

    test('首次检查建基线：拉不到详情时不建记录', () async {
      final client = _DetailClient({'a': null});
      final out = await checkWatchingUpdates(
        watching: [_item('a')],
        existing: const [],
        history: const [],
        fetchDetail: (item) => client.detail(item.id),
        nowMs: _now,
      );
      expect(out, isEmpty);
      expect(client.calls, 1);
    });
  });

  group('收藏分组（store）', () {
    test('新收藏默认进“想看”，toJson 带 group', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      await store.toggleFavorite(_item('a'));
      expect(store.favoriteGroupOf(_item('a')), FavoriteGroup.want);
      expect(store.favorites.single.toJson()['group'], 'want');
      expect(store.favoritesByGroup(FavoriteGroup.want).length, 1);
      expect(store.favoritesByGroup(FavoriteGroup.watching), isEmpty);
    });

    test('setFavoriteGroup 移组，favoritesByGroup 计数跟着走', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      await store.toggleFavorite(_item('a'));
      await store.setFavoriteGroup(_item('a'), FavoriteGroup.watching);
      expect(store.favoriteGroupOf(_item('a')), FavoriteGroup.watching);
      expect(store.favoritesByGroup(FavoriteGroup.watching).length, 1);
      expect(store.favoritesByGroup(FavoriteGroup.want), isEmpty);
      await store.moveFavorite(_item('a'), FavoriteGroup.done);
      expect(store.favoriteGroupOf(_item('a')), FavoriteGroup.done);
      expect(store.favoritesByGroup(FavoriteGroup.done).length, 1);
    });

    test('setFavoriteGroup 对未收藏的片先按该分组收藏', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      await store.setFavoriteGroup(_item('a'), FavoriteGroup.watching);
      expect(store.isFavorite(_item('a')), isTrue);
      expect(store.favoriteGroupOf(_item('a')), FavoriteGroup.watching);
    });

    test('未知分组值归一化到想看', () {
      expect(FavoriteGroup.normalize(null), FavoriteGroup.want);
      expect(FavoriteGroup.normalize(''), FavoriteGroup.want);
      expect(FavoriteGroup.normalize('nonsense'), FavoriteGroup.want);
      expect(FavoriteGroup.normalize('watching'), FavoriteGroup.watching);
      expect(FavoriteGroup.label('watching'), '在追');
      expect(FavoriteGroup.label('done'), '已看完');
      expect(FavoriteGroup.label('want'), '想看');
    });

    test('旧数据兼容：无 group 字段的收藏读出来默认想看', () async {
      SharedPreferences.setMockInitialValues({
        'fv_favorites_v1':
            '[{"siteKey":"fake","id":"old","name":"老片","pic":"","remarks":"","year":"","area":"","typeName":"","tags":[]}]',
      });
      final store = AppStore();
      await store.load();
      expect(store.favorites.length, 1);
      expect(store.favoriteGroupOf(_item('old')), FavoriteGroup.want);
      expect(store.favoritesByGroup(FavoriteGroup.want).length, 1);
    });

    test('exportState 带 group，import 回来分组不变', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      await store.toggleFavorite(_item('a'));
      await store.setFavoriteGroup(_item('a'), FavoriteGroup.watching);
      await store.toggleFavorite(_item('b'));
      final exported = store.exportState();
      final favs = exported['favorites'] as List;
      expect(favs.length, 2);
      expect(
        (favs.firstWhere((f) => f['id'] == 'a') as Map)['group'],
        'watching',
      );
      expect(
        (favs.firstWhere((f) => f['id'] == 'b') as Map)['group'],
        'want',
      );
      final store2 = AppStore();
      await store2.load();
      await store2.importState(exported);
      expect(store2.favoriteGroupOf(_item('a')), FavoriteGroup.watching);
      expect(store2.favoriteGroupOf(_item('b')), FavoriteGroup.want);
    });

    test('移出在追 / 取消收藏时追剧记录跟着清掉', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      await store.setFavoriteGroup(_item('a'), FavoriteGroup.watching);
      store.followRecords.add(
        FollowRecord(
          siteKey: 'fake',
          id: 'a',
          name: '剧-a',
          lastKnownEpisodeCount: 10,
          hasUpdate: true,
          newEpisodeCount: 2,
        ),
      );
      expect(store.followRecordOf(_item('a')), isNotNull);
      await store.moveFavorite(_item('a'), FavoriteGroup.done);
      expect(store.followRecordOf(_item('a')), isNull);
      await store.setFavoriteGroup(_item('a'), FavoriteGroup.watching);
      store.followRecords.add(
        const FollowRecord(
          siteKey: 'fake',
          id: 'a',
          name: '剧-a',
          lastKnownEpisodeCount: 10,
          hasUpdate: true,
          newEpisodeCount: 2,
        ),
      );
      await store.toggleFavorite(_item('a'));
      expect(store.followRecordOf(_item('a')), isNull);
      expect(store.isFavorite(_item('a')), isFalse);
    });

    test('clearFollowUpdate 只清提醒，集数基线保留', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      store.followRecords.add(
        const FollowRecord(
          siteKey: 'fake',
          id: 'a',
          name: '剧-a',
          lastKnownEpisodeCount: 12,
          lastKnownLatestEpisodeName: '第12集',
          hasUpdate: true,
          newEpisodeCount: 2,
        ),
      );
      await store.clearFollowUpdate(_item('a'));
      final r = store.followRecordOf(_item('a'))!;
      expect(r.hasUpdate, isFalse);
      expect(r.newEpisodeCount, 0);
      expect(r.lastKnownEpisodeCount, 12);
    });

    test('访客模式下不检查、不透出更新', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      await store.setFavoriteGroup(_item('a'), FavoriteGroup.watching);
      await store.setGuestMode(true);
      final client = _DetailClient({'a': _detail('a', 12)});
      final engine = _DetailEngine(client);
      final found = await store.checkFollowUpdates(engine);
      expect(found, isEmpty);
      expect(client.calls, 0);
      expect(store.followUpdates, isEmpty);
    });
  });

  group('追剧检查入口（store.checkFollowUpdates）', () {
    test('首次建基线不报更新；基线后长出新集报更新并落盘', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      await store.setFavoriteGroup(_item('a'), FavoriteGroup.watching);
      final fake = FakeVodClient(fakeSite)
        ..detailResult = _detail('a', 10);
      final engine = FakeEngine([fakeSite], fake);
      var found = await store.checkFollowUpdates(engine);
      expect(found, isEmpty);
      expect(store.followRecordOf(_item('a'))?.lastKnownEpisodeCount, 10);
      // 节流：把基线时间拨回 2 小时前，再查才真的拉。
      final rec = store.followRecordOf(_item('a'))!;
      store.followRecords[0] = rec.copyWith(
        lastCheckedAt: DateTime.now().millisecondsSinceEpoch - 2 * _hour,
      );
      fake.detailResult = _detail('a', 12);
      found = await store.checkFollowUpdates(engine);
      expect(found.length, 1);
      expect(found.single.newEpisodeCount, 2);
      expect(store.followUpdates.length, 1);
      // 落盘：重载后记录与提醒都在。
      final reloaded = AppStore();
      await reloaded.load();
      expect(reloaded.followRecordOf(_item('a'))?.hasUpdate, isTrue);
      expect(reloaded.followRecordOf(_item('a'))?.newEpisodeCount, 2);
    });

    test('非在追分组不查', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      await store.toggleFavorite(_item('a')); // 默认想看
      final fake = FakeVodClient(fakeSite)
        ..detailResult = _detail('a', 10);
      final found = await store.checkFollowUpdates(
        FakeEngine([fakeSite], fake),
      );
      expect(found, isEmpty);
      expect(store.followRecords, isEmpty);
    });
  });

  group('本地推荐（recommend 纯函数）', () {
    test('无收藏无历史时返回空，不编造', () {
      expect(
        recommend(
          favorites: const [],
          history: const [],
          candidates: [_item('x', '狂飙')],
        ),
        isEmpty,
      );
      expect(
        recommend(
          favorites: [_item('a', '狂飙')],
          history: const [],
          candidates: const [],
        ),
        isEmpty,
      );
    });

    test('去重：已收藏、已看过的不推', () {
      final fav = _item('a', '狂飙');
      final seen = HistoryEntry(
        item: _item('b', '漫长的季节'),
        sourceName: '线路一',
        episodeName: '第1集',
        playUrl: 'u',
      );
      final out = recommend(
        favorites: [fav],
        history: [seen],
        candidates: [
          _item('a', '狂飙'),
          _item('b', '漫长的季节'),
          const VodItem(siteKey: 'fake', id: 'c', name: '狂飙 第二季'),
        ],
      );
      expect(out.map((r) => r.item.id), ['c']);
    });

    test('上限 10 条', () {
      final cands = List.generate(
        15,
        (i) => VodItem(siteKey: 'fake', id: 'c$i', name: '狂飙 续集$i'),
      );
      final out = recommend(
        favorites: [_item('a', '狂飙')],
        history: const [],
        candidates: cands,
      );
      expect(out.length, 10);
    });

    test('原因文案：片名同词写“因为你看过 X”', () {
      final out = recommend(
        favorites: [_item('a', '狂飙')],
        history: const [],
        candidates: [
          const VodItem(siteKey: 'other', id: 'c', name: '狂飙 第二季'),
        ],
      );
      expect(out.length, 1);
      expect(out.single.reason, '因为你看过 狂飙');
    });

    test('原因文案：同站且看完过该站的片写“同站热门”', () {
      final out = recommend(
        favorites: const [],
        history: [
          _history(
            _item('a', '无关片名'),
            episodeName: '大结局',
            positionMs: 590000,
            durationMs: 600000,
          ),
        ],
        candidates: [
          const VodItem(siteKey: 'fake', id: 'c', name: '全新片名'),
        ],
      );
      expect(out.length, 1);
      expect(out.single.reason, '同站热门');
    });

    test('原因文案：同分类写“同类型推荐”', () {
      final out = recommend(
        favorites: [
          const VodItem(
            siteKey: 'other',
            id: 'a',
            name: '甲片',
            typeName: '剧情',
          ),
        ],
        history: const [],
        candidates: [
          const VodItem(
            siteKey: 'fake',
            id: 'c',
            name: '乙片',
            typeName: '剧情',
          ),
        ],
      );
      expect(out.length, 1);
      expect(out.single.reason, '同类型推荐');
    });

    test('已看完的同站片优先于只同类型的片', () {
      final out = recommend(
        favorites: const [],
        history: [
          _history(
            const VodItem(
              siteKey: 'fake',
              id: 'a',
              name: '甲片',
              typeName: '剧情',
            ),
            episodeName: '大结局',
            positionMs: 590000,
            durationMs: 600000,
          ),
        ],
        candidates: [
          const VodItem(
            siteKey: 'other',
            id: 't',
            name: '丙片',
            typeName: '剧情',
          ),
          const VodItem(siteKey: 'fake', id: 's', name: '乙片'),
        ],
      );
      expect(out.map((r) => r.item.id), ['s', 't']);
    });

    test('titleKeywords 只按 ·/空格/-/斜杠切，单字词不要', () {
      expect(titleKeywords('狂飙 第二季'), ['狂飙', '第二季']);
      expect(titleKeywords('狂飙·2023'), ['狂飙', '2023']);
      expect(titleKeywords('狂飙-第二季/花絮'), ['狂飙', '第二季', '花絮']);
      expect(titleKeywords('a b'), isEmpty);
    });
  });

  group('片库分组 UI', () {
    testWidgets('按分组分段展示：有内容的组出区，空组不占区', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      await store.setFavoriteGroup(_item('a', '在追剧'), FavoriteGroup.watching);
      await store.toggleFavorite(_item('b', '想看剧'));
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: LibraryTab(store: store, isTV: false))),
      );
      await tester.pumpAndSettle();
      expect(find.text('在追（1）'), findsOneWidget);
      expect(find.text('想看（1）'), findsOneWidget);
      expect(find.text('已看完（0）'), findsNothing);
      expect(find.text('在追剧'), findsOneWidget);
      expect(find.text('想看剧'), findsOneWidget);
    });

    testWidgets('“在追”组有更新的卡片打“更新 N 集”角标', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      await store.setFavoriteGroup(_item('a', '在追剧'), FavoriteGroup.watching);
      store.followRecords.add(
        const FollowRecord(
          siteKey: 'fake',
          id: 'a',
          name: '在追剧',
          lastKnownEpisodeCount: 12,
          hasUpdate: true,
          newEpisodeCount: 2,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: LibraryTab(store: store, isTV: false))),
      );
      await tester.pumpAndSettle();
      expect(find.text('更新 2 集'), findsOneWidget);
    });
  });
}
