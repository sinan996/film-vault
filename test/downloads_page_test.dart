import 'dart:async';
import 'dart:io';

import 'package:film_vault/core/download_cache.dart';
import 'package:film_vault/core/store.dart';
import 'package:film_vault/ui/downloads_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _playlist = '''
#EXTM3U
#EXTINF:10.0,
seg1.ts
#EXTINF:10.0,
seg2.ts
#EXT-X-ENDLIST
''';

/// 注意：testWidgets 体跑在假异步区里，真实 IO（目录创建、MockClient
/// 除外）须包在 tester.runAsync 内，否则 await 永远等不到事件循环；
/// 缓存的 _ensureReady 也一样。seededCache 只在 runAsync 内调用。
Future<DownloadCache> seededCache({
  required bool fail,
  required Directory tmp,
}) async {
  final prefs = await SharedPreferences.getInstance();
  final client = MockClient((req) async {
    final url = req.url.toString();
    if (url.endsWith('.m3u8')) return http.Response(_playlist, 200);
    if (url.contains('.ts')) {
      if (fail) return http.Response('err', 500);
      return http.Response('TS', 200);
    }
    return http.Response('not found', 404);
  });
  final cache = DownloadCache(client: client, prefs: prefs, rootDir: tmp);
  final item = await cache.enqueue(
    title: '测试片',
    episodeName: '第1集',
    sourceUrl: 'http://x/v.m3u8',
  );
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (DateTime.now().isBefore(deadline)) {
    final cur = cache.sortedItems
        .where((e) => e.id == item.id)
        .firstOrNull;
    if (cur != null &&
        (cur.status == DownloadStatus.completed ||
            cur.status == DownloadStatus.failed)) {
      return cache;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  throw StateError('下载未结束');
}

void main() {
  late Directory tmp;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tmp = await Directory.systemTemp.createTemp('fv-dl-page-test-');
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Future<void> pumpPage(WidgetTester tester, DownloadCache? cache) async {
    // 先在真实异步里把缓存预热（_ensureReady 完成），这样页内
    // StreamBuilder 订阅到的新流首个事件只需走微任务，几帧内必到。
    if (cache != null) {
      await tester.runAsync(() async {
        await cache.watchItems.first;
      });
    }
    await tester.pumpWidget(MaterialApp(
      home: DownloadsPage(store: AppStore(), cache: cache),
    ));
    // 不用 pumpAndSettle：等待态的 CircularProgressIndicator 会一直
    // 产帧，pumpAndSettle 永不等到“无帧可产”而超时；手动推几帧即可。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets('空列表显示空态文案', (tester) async {
    final cache = await tester.runAsync(() async {
      final prefs = await SharedPreferences.getInstance();
      return DownloadCache(prefs: prefs, rootDir: tmp);
    });
    await pumpPage(tester, cache);
    expect(find.textContaining('还没有下载'), findsOneWidget);
  });

  testWidgets('已完成项显示标题、已完成与播放按钮', (tester) async {
    final cache = await tester.runAsync(
      () async => seededCache(fail: false, tmp: tmp),
    );
    await pumpPage(tester, cache);
    expect(find.text('测试片 · 第1集'), findsOneWidget);
    expect(find.textContaining('已完成 ·'), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline), findsOneWidget);
  });

  testWidgets('失败项显示可读原因', (tester) async {
    final cache = await tester.runAsync(
      () async => seededCache(fail: true, tmp: tmp),
    );
    await pumpPage(tester, cache);
    expect(find.text('测试片 · 第1集'), findsOneWidget);
    expect(find.textContaining('下载失败：'), findsOneWidget);
    expect(find.textContaining('HTTP 500'), findsOneWidget);
  });

  testWidgets('排队区显示排队中与上下移/取消排队按钮', (tester) async {
    // 门控：第一条的播单请求卡住，它保持“下载中”，第二条留在排队中。
    final gate = Completer<void>();
    var gatedOnce = false;
    final cache = await tester.runAsync(() async {
      final prefs = await SharedPreferences.getInstance();
      final client = MockClient((req) async {
        final url = req.url.toString();
        if (url.endsWith('v1.m3u8') && !gatedOnce) {
          gatedOnce = true;
          await gate.future;
        }
        if (url.endsWith('.m3u8')) return http.Response(_playlist, 200);
        if (url.contains('.ts')) return http.Response('TS', 200);
        return http.Response('not found', 404);
      });
      final c = DownloadCache(client: client, prefs: prefs, rootDir: tmp);
      await c.enqueue(
        title: '片A',
        episodeName: '第1集',
        sourceUrl: 'http://x/v1.m3u8',
      );
      await c.enqueue(
        title: '片B',
        episodeName: '第1集',
        sourceUrl: 'http://x/v2.m3u8',
      );
      return c;
    });
    await pumpPage(tester, cache);
    expect(find.textContaining('排队中'), findsWidgets);
    expect(find.text('片B · 第1集'), findsOneWidget);
    expect(find.byIcon(Icons.arrow_upward), findsOneWidget);
    expect(find.byIcon(Icons.arrow_downward), findsOneWidget);
    expect(find.byIcon(Icons.remove_from_queue), findsOneWidget);
    expect(find.textContaining('进行中 / 已暂停'), findsOneWidget);
    gate.complete();
  });

  testWidgets('已完成区单独成区，显示总占用与清理按钮', (tester) async {
    final cache = await tester.runAsync(
      () async => seededCache(fail: false, tmp: tmp),
    );
    await pumpPage(tester, cache);
    expect(find.textContaining('已下载'), findsWidgets);
    expect(find.textContaining('清理已完成'), findsOneWidget);
    expect(find.textContaining('断点续下'), findsOneWidget);
  });
}
