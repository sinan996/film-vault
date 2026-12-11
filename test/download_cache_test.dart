import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:film_vault/core/download_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _mediaPlaylist = '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:10
#EXT-X-MEDIA-SEQUENCE:0
#EXTINF:10.0,
seg1.ts
#EXTINF:10.0,
seg2.ts
#EXTINF:10.0,
sub/seg3.ts
#EXT-X-ENDLIST
''';

const _masterPlaylist = '''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360
low.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720
high.m3u8
''';

const _keyPlaylist = '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-KEY:METHOD=AES-128,URI="key.key"
#EXTINF:10.0,
seg1.ts
#EXT-X-ENDLIST
''';

Future<DownloadItem> waitFor(
  DownloadCache cache,
  String id, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    final items = cache.sortedItems;
    DownloadItem? item;
    for (final e in items) {
      if (e.id == id) item = e;
    }
    if (item != null &&
        (item.status == DownloadStatus.completed ||
            item.status == DownloadStatus.failed)) {
      return item;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  throw StateError('下载 $id 在 $timeout 内未结束');
}

void main() {
  late Directory tmp;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tmp = await Directory.systemTemp.createTemp('fv-dl-test-');
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Future<DownloadCache> cacheWith(MockClient client) async {
    final prefs = await SharedPreferences.getInstance();
    return DownloadCache(client: client, prefs: prefs, rootDir: tmp);
  }

  MockClient hlsClient(Map<String, int> counts) {
    return MockClient((req) async {
      final url = req.url.toString();
      counts[url] = (counts[url] ?? 0) + 1;
      if (url.endsWith('v.m3u8')) return http.Response(_mediaPlaylist, 200);
      if (url.endsWith('key.m3u8')) return http.Response(_keyPlaylist, 200);
      if (url.endsWith('master.m3u8')) {
        return http.Response(_masterPlaylist, 200);
      }
      if (url.endsWith('low.m3u8')) {
        return http.Response(_mediaPlaylist, 200);
      }
      if (url.endsWith('high.m3u8')) {
        return http.Response(
          _mediaPlaylist.replaceAll('seg1.ts', 'h1.ts'),
          200,
        );
      }
      if (url.endsWith('key.key')) {
        return http.Response('0123456789abcdef', 200);
      }
      if (url.contains('.ts')) {
        return http.Response('TS-DATA-${req.url.pathSegments.last}', 200);
      }
      return http.Response('not found', 404);
    });
  }

  group('m3u8 下载', () {
    test('媒体播单：分片全下、本地播单改写、播单无 .m3u8 后缀', () async {
      final counts = <String, int>{};
      final cache = await cacheWith(hlsClient(counts));
      final item = await cache.enqueue(
        title: '测试片',
        episodeName: '第1集',
        sourceUrl: 'http://x/v.m3u8',
      );
      final done = await waitFor(cache, item.id);
      expect(done.status, DownloadStatus.completed);
      expect(done.doneSegments, 3);
      expect(done.totalSegments, 3);
      expect(done.error, isNull);
      // 本地播单不带 .m3u8 后缀（绕过播放页去广告代理），见实现注释。
      expect(done.localPath, isNotNull);
      expect(done.localPath, endsWith('/playlist'));
      expect(done.localPath, isNot(contains('.m3u8')));
      final playlist = await File.fromUri(Uri.parse(done.localPath!))
          .readAsString();
      expect(playlist, contains('seg_00000.ts'));
      expect(playlist, contains('seg_00001.ts'));
      expect(playlist, contains('seg_00002.ts'));
      expect(playlist, isNot(contains('seg1.ts')));
      expect(playlist, isNot(contains('http://x/')));
      final dir = Directory('${tmp.path}/${item.id}');
      expect(await File('${dir.path}/seg_00000.ts').readAsString(),
          'TS-DATA-seg1.ts');
      expect(await File('${dir.path}/seg_00002.ts').readAsString(),
          'TS-DATA-seg3.ts');
    });

    test('主列表取最高档', () async {
      final counts = <String, int>{};
      final cache = await cacheWith(hlsClient(counts));
      final item = await cache.enqueue(
        title: '测试片',
        episodeName: '第1集',
        sourceUrl: 'http://x/master.m3u8',
      );
      final done = await waitFor(cache, item.id);
      expect(done.status, DownloadStatus.completed);
      expect(counts['http://x/high.m3u8'], 1);
      expect(counts['http://x/low.m3u8'], isNull);
      expect(counts['http://x/h1.ts'], 1);
    });

    test('KEY 下载并改写成本地文件名', () async {
      final counts = <String, int>{};
      final cache = await cacheWith(hlsClient(counts));
      final item = await cache.enqueue(
        title: '测试片',
        episodeName: '第1集',
        sourceUrl: 'http://x/key.m3u8',
      );
      final done = await waitFor(cache, item.id);
      expect(done.status, DownloadStatus.completed);
      final playlist = await File.fromUri(Uri.parse(done.localPath!))
          .readAsString();
      expect(playlist, contains('URI="key_0.bin"'));
      expect(
        await File('${tmp.path}/${item.id}/key_0.bin').readAsString(),
        '0123456789abcdef',
      );
    });

    test('分片失败有可读原因；续下不重下已完成分片', () async {
      final counts = <String, int>{};
      var failSeg2 = true;
      final client = MockClient((req) async {
        final url = req.url.toString();
        counts[url] = (counts[url] ?? 0) + 1;
        if (url.endsWith('v.m3u8')) return http.Response(_mediaPlaylist, 200);
        if (url.endsWith('seg2.ts') && failSeg2) {
          return http.Response('err', 500);
        }
        if (url.contains('.ts')) {
          return http.Response('TS-DATA-${req.url.pathSegments.last}', 200);
        }
        return http.Response('not found', 404);
      });
      final cache = await cacheWith(client);
      final item = await cache.enqueue(
        title: '测试片',
        episodeName: '第1集',
        sourceUrl: 'http://x/v.m3u8',
      );
      final failed = await waitFor(cache, item.id);
      expect(failed.status, DownloadStatus.failed);
      expect(failed.error, contains('分片下载失败'));
      expect(failed.error, contains('HTTP 500'));
      expect(counts['http://x/seg1.ts'], 1);
      expect(counts['http://x/seg2.ts'], 1);
      expect(counts['http://x/sub/seg3.ts'], isNull);
      // 修好服务端再续下：seg1 不重下，seg2/seg3 各下一次。
      failSeg2 = false;
      await cache.resume(item.id);
      final done = await waitFor(cache, item.id);
      expect(done.status, DownloadStatus.completed);
      expect(counts['http://x/seg1.ts'], 1, reason: '已下载的分片不重下');
      expect(counts['http://x/seg2.ts'], 2);
      expect(counts['http://x/sub/seg3.ts'], 1);
    });

    test('同一地址重复入队不重复下载', () async {
      final counts = <String, int>{};
      final cache = await cacheWith(hlsClient(counts));
      final a = await cache.enqueue(
        title: '测试片',
        episodeName: '第1集',
        sourceUrl: 'http://x/v.m3u8',
      );
      final b = await cache.enqueue(
        title: '测试片',
        episodeName: '第1集',
        sourceUrl: 'http://x/v.m3u8',
      );
      expect(b.id, a.id);
      final done = await waitFor(cache, a.id);
      expect(done.status, DownloadStatus.completed);
      expect(counts['http://x/v.m3u8'], 1);
      expect(counts['http://x/seg1.ts'], 1);
    });

    test('不支持的地址给可读原因', () async {
      final cache = await cacheWith(MockClient((req) async {
        return http.Response('hello', 200);
      }));
      final item = await cache.enqueue(
        title: '测试片',
        episodeName: '第1集',
        sourceUrl: 'http://x/page.txt',
      );
      final failed = await waitFor(cache, item.id);
      expect(failed.status, DownloadStatus.failed);
      expect(failed.error, contains('仅支持 m3u8 与 mp4'));
    });
  });

  group('mp4 下载（Range 断点续下）', () {
    test('中途断开后续下成功，内容完整', () async {
      final full = utf8.encode('0123456789ABCDEFGHIJ'); // 20 字节
      final flaky = _FlakyMp4Client(full);
      final cache = DownloadCache(
        client: flaky,
        prefs: await SharedPreferences.getInstance(),
        rootDir: tmp,
      );
      final item = await cache.enqueue(
        title: '测试片',
        episodeName: '第1集',
        sourceUrl: 'http://x/v.mp4',
      );
      final failed = await waitFor(cache, item.id);
      expect(failed.status, DownloadStatus.failed);
      expect(failed.error, isNotNull);
      final partial = File('${tmp.path}/${item.id}/video.mp4');
      expect(await partial.length(), 8, reason: '中断前收到的字节应已落盘');
      await cache.resume(item.id);
      final done = await waitFor(cache, item.id);
      expect(done.status, DownloadStatus.completed);
      expect(done.localPath, endsWith('video.mp4'));
      expect(await partial.readAsBytes(), full);
      expect(done.downloadedBytes, 20);
      expect(flaky.requests, ['full', 'bytes=8-']);
    });
  });

  group('记录持久化与删除', () {
    test('重启后记录还在；本地文件丢了标失败', () async {
      final counts = <String, int>{};
      final prefs = await SharedPreferences.getInstance();
      final cache = await cacheWith(hlsClient(counts));
      final item = await cache.enqueue(
        title: '测试片',
        episodeName: '第1集',
        sourceUrl: 'http://x/v.m3u8',
      );
      final done = await waitFor(cache, item.id);
      expect(done.status, DownloadStatus.completed);
      // 新管理器读同一份 prefs + 目录：记录应恢复为已完成。
      final cache2 = DownloadCache(prefs: prefs, rootDir: tmp);
      final items2 = await cache2.watchItems.first;
      expect(items2.map((e) => e.id), contains(item.id));
      expect(items2.first.status, DownloadStatus.completed);
      // 模拟系统清缓存：删掉整个目录，重启后该项标失败并提示重下。
      await Directory('${tmp.path}/${item.id}').delete(recursive: true);
      final cache3 = DownloadCache(prefs: prefs, rootDir: tmp);
      final items3 = await cache3.watchItems.first;
      expect(items3.first.status, DownloadStatus.failed);
      expect(items3.first.error, contains('已被清理'));
    });

    test('删除同时删目录与记录', () async {
      final counts = <String, int>{};
      final cache = await cacheWith(hlsClient(counts));
      final item = await cache.enqueue(
        title: '测试片',
        episodeName: '第1集',
        sourceUrl: 'http://x/v.m3u8',
      );
      await waitFor(cache, item.id);
      await cache.remove(item.id);
      expect(cache.sortedItems, isEmpty);
      expect(await Directory('${tmp.path}/${item.id}').exists(), isFalse);
    });
  });

  group('v17 队列排序与画质', () {
    /// 门控客户端：v1.m3u8 的播单请求卡在 gate 上（第一条任务保持
    /// “下载中”），其余地址正常返回；放行后全部能下完。
    (MockClient, Completer<void>) gatedClient() {
      final gate = Completer<void>();
      var gatedOnce = false;
      final client = MockClient((req) async {
        final url = req.url.toString();
        if (url.endsWith('v1.m3u8') && !gatedOnce) {
          gatedOnce = true;
          await gate.future;
        }
        if (url.endsWith('.m3u8')) return http.Response(_mediaPlaylist, 200);
        if (url.contains('.ts')) {
          return http.Response('TS-DATA-${req.url.pathSegments.last}', 200);
        }
        return http.Response('not found', 404);
      });
      return (client, gate);
    }

    Future<void> waitForStatus(
      DownloadCache cache,
      String id,
      DownloadStatus status,
    ) async {
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (DateTime.now().isBefore(deadline)) {
        final cur = cache.sortedItems
            .where((e) => e.id == id)
            .firstOrNull;
        if (cur?.status == status) return;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      throw StateError('任务 $id 在 10s 内未到 $status');
    }

    test('入队顺序递增；上移/下移只换排队任务的顺序', () async {
      final (client, gate) = gatedClient();
      final cache = await cacheWith(client);
      final a = await cache.enqueue(
        title: '片A',
        episodeName: '第1集',
        sourceUrl: 'http://x/v1.m3u8',
      );
      await waitForStatus(cache, a.id, DownloadStatus.downloading);
      final b = await cache.enqueue(
        title: '片B',
        episodeName: '第1集',
        sourceUrl: 'http://x/v2.m3u8',
      );
      final c = await cache.enqueue(
        title: '片C',
        episodeName: '第1集',
        sourceUrl: 'http://x/v3.m3u8',
      );
      expect(
        cache.queueItems.map((e) => e.id).toList(),
        [b.id, c.id],
        reason: 'A 在下载，不在队列里；B、C 按入队顺序排',
      );
      expect(b.queueOrder, lessThan(c.queueOrder));

      await cache.moveUp(c.id);
      expect(
        cache.queueItems.map((e) => e.id).toList(),
        [c.id, b.id],
        reason: 'C 上移后排到 B 前面',
      );
      await cache.moveUp(c.id); // 已是第一条，不动。
      expect(cache.queueItems.map((e) => e.id).toList(), [c.id, b.id]);
      await cache.moveDown(c.id);
      expect(cache.queueItems.map((e) => e.id).toList(), [b.id, c.id]);
      await cache.moveDown(c.id); // 已是最后一条，不动。
      expect(cache.queueItems.map((e) => e.id).toList(), [b.id, c.id]);

      gate.complete();
      await waitFor(cache, a.id);
      await waitFor(cache, b.id);
      await waitFor(cache, c.id);
    });

    test('取消排队改回已暂停，记录保留；续下重新排到队尾', () async {
      final (client, gate) = gatedClient();
      final cache = await cacheWith(client);
      final a = await cache.enqueue(
        title: '片A',
        episodeName: '第1集',
        sourceUrl: 'http://x/v1.m3u8',
      );
      await waitForStatus(cache, a.id, DownloadStatus.downloading);
      final b = await cache.enqueue(
        title: '片B',
        episodeName: '第1集',
        sourceUrl: 'http://x/v2.m3u8',
      );
      final c = await cache.enqueue(
        title: '片C',
        episodeName: '第1集',
        sourceUrl: 'http://x/v3.m3u8',
      );
      await cache.cancelQueue(b.id);
      expect(
        cache.sortedItems
            .firstWhere((e) => e.id == b.id)
            .status,
        DownloadStatus.paused,
      );
      expect(cache.queueItems.map((e) => e.id).toList(), [c.id]);
      await cache.resume(b.id);
      expect(
        cache.queueItems.map((e) => e.id).toList(),
        [c.id, b.id],
        reason: '续下排到队尾',
      );
      gate.complete();
      await waitFor(cache, a.id);
      await waitFor(cache, b.id);
      await waitFor(cache, c.id);
    });

    test('画质标签记入记录并随记录落盘', () async {
      final counts = <String, int>{};
      final prefs = await SharedPreferences.getInstance();
      final cache = await cacheWith(hlsClient(counts));
      final item = await cache.enqueue(
        title: '测试片',
        episodeName: '第1集',
        sourceUrl: 'http://x/v.m3u8',
        qualityLabel: '720p',
      );
      final done = await waitFor(cache, item.id);
      expect(done.qualityLabel, '720p');
      // 新管理器读同一份 prefs：画质标签与队列顺序都在。
      final cache2 = DownloadCache(prefs: prefs, rootDir: tmp);
      final items2 = await cache2.watchItems.first;
      expect(items2.single.qualityLabel, '720p');
      expect(items2.single.queueOrder, greaterThan(0));
      // 旧记录（无新字段）也能读：qualityLabel 为 null、queueOrder 为 0。
      final legacy = DownloadItem.fromJson({
        'id': 'dl_old',
        'title': '旧片',
        'episodeName': '第1集',
        'sourceUrl': 'http://x/old.m3u8',
        'kind': 'hls',
        'status': 'completed',
        'createdAt': 1,
      });
      expect(legacy.qualityLabel, isNull);
      expect(legacy.queueOrder, 0);
    });

    test('一键清理：先删文件再清记录', () async {
      final counts = <String, int>{};
      final cache = await cacheWith(hlsClient(counts));
      final ok = await cache.enqueue(
        title: '好片',
        episodeName: '第1集',
        sourceUrl: 'http://x/v.m3u8',
      );
      await waitFor(cache, ok.id);
      // 失败项：单独一个会 500 的客户端拼不出同一 cache，改用不支持的地址。
      final bad = await cache.enqueue(
        title: '坏片',
        episodeName: '第1集',
        sourceUrl: 'http://x/page.txt',
      );
      await waitFor(cache, bad.id);
      expect(cache.sortedItems.length, 2);
      await cache.clearFailed();
      expect(
        cache.sortedItems.map((e) => e.id).toList(),
        [ok.id],
        reason: '只清失败，已完成不受影响',
      );
      expect(await Directory('${tmp.path}/${bad.id}').exists(), isFalse);
      await cache.clearCompleted();
      expect(cache.sortedItems, isEmpty);
      expect(await Directory('${tmp.path}/${ok.id}').exists(), isFalse);
    });
  });

  group('v17 断点续下', () {
    test('重启后失败任务续下，已下分片不重下', () async {
      final counts = <String, int>{};
      var failSeg2 = true;
      final client = MockClient((req) async {
        final url = req.url.toString();
        counts[url] = (counts[url] ?? 0) + 1;
        if (url.endsWith('v.m3u8')) return http.Response(_mediaPlaylist, 200);
        if (url.endsWith('seg2.ts') && failSeg2) {
          return http.Response('err', 500);
        }
        if (url.contains('.ts')) {
          return http.Response('TS-DATA-${req.url.pathSegments.last}', 200);
        }
        return http.Response('not found', 404);
      });
      final prefs = await SharedPreferences.getInstance();
      final cache = await cacheWith(client);
      final item = await cache.enqueue(
        title: '测试片',
        episodeName: '第1集',
        sourceUrl: 'http://x/v.m3u8',
      );
      final failed = await waitFor(cache, item.id);
      expect(failed.status, DownloadStatus.failed);
      expect(counts['http://x/seg1.ts'], 1);
      // 重启（新管理器读同一份 prefs + 目录），再续下。
      failSeg2 = false;
      final cache2 = DownloadCache(client: client, prefs: prefs, rootDir: tmp);
      await cache2.watchItems.first;
      await cache2.resume(item.id);
      final done = await waitFor(cache2, item.id);
      expect(done.status, DownloadStatus.completed);
      expect(counts['http://x/seg1.ts'], 1, reason: '已下载的分片不重下');
      expect(counts['http://x/seg2.ts'], 2);
      expect(counts['http://x/sub/seg3.ts'], 1);
    });
  });
}

/// 模拟“下载中途断网”的 mp4 服务端：首次全量请求先给 8 字节再抛错；
/// 带 Range 的请求返回 206 剩余字节；之后的全量请求正常返回。
class _FlakyMp4Client extends http.BaseClient {
  final List<int> full;
  final requests = <String>[];
  var _cut = true;

  _FlakyMp4Client(this.full);

  Stream<List<int>> _flaky() async* {
    yield full.sublist(0, 8);
    throw const SocketException('模拟网络中断');
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final range = request.headers['Range'] ?? request.headers['range'];
    requests.add(range ?? 'full');
    if (range != null) {
      final start = int.parse(range.split('=')[1].split('-')[0]);
      return http.StreamedResponse(
        Stream.value(full.sublist(start)),
        206,
        contentLength: full.length - start,
        headers: {
          'content-range': 'bytes $start-${full.length - 1}/${full.length}',
        },
      );
    }
    if (_cut) {
      _cut = false;
      return http.StreamedResponse(_flaky(), 200, contentLength: full.length);
    }
    return http.StreamedResponse(
      Stream.value(full),
      200,
      contentLength: full.length,
    );
  }
}
