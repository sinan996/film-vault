import 'dart:async';

import 'package:film_vault/core/live.dart';
import 'package:film_vault/core/store.dart';
import 'package:film_vault/ui/live_player_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// v16 直播增强（第 1 项）：收藏频道分组、换台不黑屏的等帧 gate、
/// 节目单有/无展示。
/// 注意：media_kit 的 Player 在 flutter test 里无法构造
///（需 MediaKit.ensureInitialized + 原生 libmpv），所以换台行为
/// 测「等第一帧」的纯函数 gate；真机/Web 行为走 Web 实测。

const _channels = [
  LiveChannel(
    name: 'CCTV-1',
    url: 'http://live.example.com/cctv1.m3u8',
    group: '央视',
    tvgId: 'cctv1',
  ),
  LiveChannel(
    name: 'CCTV-2',
    url: 'http://live.example.com/cctv2.m3u8',
    group: '央视',
    tvgId: 'cctv2',
  ),
  LiveChannel(
    name: '湖南卫视',
    url: 'http://live.example.com/hunan.m3u8',
    group: '卫视',
    tvgId: 'hunan',
  ),
  LiveChannel(
    name: '无分组台',
    url: 'http://live.example.com/nogroup.m3u8',
  ),
];

void main() {
  group('收藏频道分组 groupLiveChannels', () {
    test('收藏的频道单独成「收藏频道」组置顶，不再出现在原分组', () {
      final sections = groupLiveChannels(
        _channels,
        (ch) => ch.name == '湖南卫视',
      );
      expect(sections.first.title, '收藏频道');
      expect(
        sections.first.channels.map((c) => c.name).toList(),
        ['湖南卫视'],
      );
      // 原「卫视」组里不再有湖南卫视。
      expect(
        sections.where((s) => s.title == '卫视').toList(),
        isEmpty,
      );
      // 其余分组与顺序不变：央视在前。
      expect(sections[1].title, '央视');
      expect(
        sections[1].channels.map((c) => c.name).toList(),
        ['CCTV-1', 'CCTV-2'],
      );
    });

    test('没有收藏时不显示空的收藏组', () {
      final sections = groupLiveChannels(_channels, (_) => false);
      expect(sections.map((s) => s.title), ['央视', '卫视', '']);
      expect(sections.any((s) => s.title == '收藏频道'), isFalse);
    });

    test('无分组的频道排在最后一段，标题为空', () {
      final sections = groupLiveChannels(
        _channels,
        (ch) => ch.name == 'CCTV-1',
      );
      expect(sections.last.title, '');
      expect(
        sections.last.channels.map((c) => c.name).toList(),
        ['无分组台'],
      );
    });

    test('全部收藏时只有收藏组一段', () {
      final sections = groupLiveChannels(_channels, (_) => true);
      expect(sections.length, 1);
      expect(sections.first.title, '收藏频道');
      expect(sections.first.channels.length, _channels.length);
    });
  });

  group('节目单展示 epgDisplayLines', () {
    const xml = '''
<?xml version="1.0" encoding="UTF-8"?>
<tv>
<channel id="cctv1"><display-name>CCTV-1</display-name></channel>
<programme start="20261116080000 +0800" stop="20261116090000 +0800" channel="cctv1"><title>早间新闻</title></programme>
<programme start="20261116090000 +0800" stop="20261116100000 +0800" channel="cctv1"><title>剧场</title></programme>
</tv>
''';

    test('有当前与下一档：两行都展示', () {
      final guide = XmltvGuide.parse(xml);
      final at = guide.byChannel['cctv1']!.first.start.add(
        const Duration(minutes: 30),
      );
      expect(epgDisplayLines(guide, 'cctv1', at), [
        '正在播：早间新闻',
        '下一档：剧场',
      ]);
    });

    test('只有下一档（两档之间空档）：只展示下一档，不编当前节目', () {
      const gapXml = '''
<?xml version="1.0" encoding="UTF-8"?>
<tv>
<programme start="20261116100000 +0800" stop="20261116110000 +0800" channel="cctv1"><title>午间剧场</title></programme>
</tv>
''';
      final guide = XmltvGuide.parse(gapXml);
      // 两档之间空档：取下一档开始前 30 分钟（用解析出的时间推，不依赖本机时区）。
      final at = guide.byChannel['cctv1']!.first.start.subtract(
        const Duration(minutes: 30),
      );
      expect(epgDisplayLines(guide, 'cctv1', at), ['下一档：午间剧场']);
    });

    test('完全没有节目数据：返回空列表（调用方只显示频道名）', () {
      final guide = XmltvGuide.parse(xml);
      expect(epgDisplayLines(guide, 'hunan'), isEmpty);
      expect(epgDisplayLines(null, 'cctv1'), isEmpty);
      expect(epgDisplayLines(guide, ''), isEmpty);
    });
  });

  group('等第一帧 waitForFirstFrame（换台不黑屏的 gate）', () {
    test('播放进度开始走即就绪', () async {
      final width = StreamController<int?>();
      final position = StreamController<Duration>();
      final error = StreamController<String>();
      addTearDown(() async {
        await width.close();
        await position.close();
        await error.close();
      });
      final f = waitForFirstFrame(
        width: width.stream,
        position: position.stream,
        error: error.stream,
      );
      position.add(Duration.zero);
      position.add(const Duration(milliseconds: 120));
      expect(await f, FirstFrameResult.ready);
    });

    test('拿到视频宽高即就绪（进度没来也行）', () async {
      final width = StreamController<int?>();
      final position = StreamController<Duration>();
      final error = StreamController<String>();
      addTearDown(() async {
        await width.close();
        await position.close();
        await error.close();
      });
      final f = waitForFirstFrame(
        width: width.stream,
        position: position.stream,
        error: error.stream,
      );
      width.add(null);
      width.add(1280);
      expect(await f, FirstFrameResult.ready);
    });

    test('error 流先到即失败（留在原台）', () async {
      final width = StreamController<int?>();
      final position = StreamController<Duration>();
      final error = StreamController<String>();
      addTearDown(() async {
        await width.close();
        await position.close();
        await error.close();
      });
      final f = waitForFirstFrame(
        width: width.stream,
        position: position.stream,
        error: error.stream,
      );
      error.add('load failed');
      expect(await f, FirstFrameResult.failed);
    });

    test('超时未出帧即失败', () async {
      final width = StreamController<int?>();
      final position = StreamController<Duration>();
      final error = StreamController<String>();
      addTearDown(() async {
        await width.close();
        await position.close();
        await error.close();
      });
      expect(
        await waitForFirstFrame(
          width: width.stream,
          position: position.stream,
          error: error.stream,
          timeout: const Duration(milliseconds: 50),
        ),
        FirstFrameResult.timedOut,
      );
    });

    test('换台超时常量为 8 秒', () {
      expect(liveSwitchTimeout, const Duration(seconds: 8));
    });
  });

  group('直播收藏持久化 AppStore', () {
    test('收藏/取消收藏切换，重启后仍在', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      const ch = LiveChannel(
        name: 'CCTV-1',
        url: 'http://live.example.com/cctv1.m3u8',
      );
      expect(store.isLiveFavorite(ch), isFalse);
      await store.toggleLiveFavorite(ch);
      expect(store.isLiveFavorite(ch), isTrue);

      final reloaded = AppStore();
      await reloaded.load();
      expect(reloaded.isLiveFavorite(ch), isTrue);

      await reloaded.toggleLiveFavorite(ch);
      expect(reloaded.isLiveFavorite(ch), isFalse);
    });

    test('export/import 带上直播收藏', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppStore();
      await store.load();
      const ch = LiveChannel(
        name: '湖南卫视',
        url: 'http://live.example.com/hunan.m3u8',
      );
      await store.toggleLiveFavorite(ch);
      final exported = store.exportState();

      final other = AppStore();
      await other.importState(exported);
      expect(other.isLiveFavorite(ch), isTrue);
    });
  });
}
