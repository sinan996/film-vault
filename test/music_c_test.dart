import 'dart:convert';

import 'package:film_vault/core/music.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;

/// C 组音乐（2026-12-09，任务 7）：
/// Meting 搜索换源重试、.m3u8 主播单与相对地址展开、虾米下线处理。
/// 全部用 MockClient，不碰真实网络。

MusicSource _meting(String key, String name, String host) => MusicSource(
      key: key,
      name: name,
      type: MusicSourceType.meting,
      api: 'https://$host/meting/',
      server: 'netease',
      playlistId: '1',
    );

http.Response _json(Object body, [int status = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), status);

const _tracksJson = [
  {
    'name': '晴天',
    'artist': '周杰伦',
    'url': 'https://api.example.com/meting/?type=url&id=1',
  },
];

void main() {
  group('Meting 搜索换源重试', () {
    test('主源有结果：不换源', () async {
      var fallbackHits = 0;
      final mock = http_testing.MockClient((req) async {
        if (req.url.host == 'api2.example.com') fallbackHits++;
        return _json(_tracksJson);
      });
      final outcome = await MetingClient(_meting('m1', '主源', 'api1.example.com'), mock)
          .searchWithFallback('晴天',
              fallbacks: [_meting('m2', '备源', 'api2.example.com')]);
      expect(outcome.tracks.length, 1);
      expect(outcome.fellBack, isFalse);
      expect(outcome.servedBy.key, 'm1');
      expect(outcome.tracks.single.sourceKey, 'm1');
      expect(fallbackHits, 0);
    });

    test('主源空结果：换一个源再试，标明是备源返回的', () async {
      final mock = http_testing.MockClient((req) async {
        if (req.url.host == 'api1.example.com') return _json([]);
        return _json(_tracksJson);
      });
      final outcome = await MetingClient(_meting('m1', '主源', 'api1.example.com'), mock)
          .searchWithFallback('晴天',
              fallbacks: [_meting('m2', '备源', 'api2.example.com')]);
      expect(outcome.tracks.length, 1);
      expect(outcome.fellBack, isTrue);
      expect(outcome.servedBy.key, 'm2');
      expect(outcome.servedBy.name, '备源');
      expect(outcome.tracks.single.sourceKey, 'm2');
      expect(outcome.primaryNote, '没有搜到结果');
    });

    test('主源报错：换源成功', () async {
      final mock = http_testing.MockClient((req) async {
        if (req.url.host == 'api1.example.com') {
          return http.Response('err', 500);
        }
        return _json(_tracksJson);
      });
      final outcome = await MetingClient(_meting('m1', '主源', 'api1.example.com'), mock)
          .searchWithFallback('晴天',
              fallbacks: [_meting('m2', '备源', 'api2.example.com')]);
      expect(outcome.tracks.length, 1);
      expect(outcome.fellBack, isTrue);
      expect(outcome.servedBy.key, 'm2');
      expect(outcome.primaryNote, contains('服务器错误'));
    });

    test('主源与换源都报错：抛错，消息同时写清两个源', () async {
      final mock = http_testing.MockClient((req) async {
        if (req.url.host == 'api1.example.com') {
          return http.Response('err', 500);
        }
        return http.Response('Not Found', 404);
      });
      await expectLater(
        MetingClient(_meting('m1', '主源', 'api1.example.com'), mock)
            .searchWithFallback('晴天',
                fallbacks: [_meting('m2', '备源', 'api2.example.com')]),
        throwsA(isA<MusicFailure>()
            .having((e) => e.message, 'message', contains('主源'))
            .having((e) => e.message, 'message', contains('备源'))),
      );
    });

    test('主源空、换源也空：返回空列表不抛错', () async {
      final mock =
          http_testing.MockClient((req) async => _json([]));
      final outcome = await MetingClient(_meting('m1', '主源', 'api1.example.com'), mock)
          .searchWithFallback('晴天',
              fallbacks: [_meting('m2', '备源', 'api2.example.com')]);
      expect(outcome.tracks, isEmpty);
      expect(outcome.fellBack, isTrue);
      expect(outcome.servedBy.key, 'm2');
    });

    test('只换一次：配两个备源，第一个失败后不试第二个', () async {
      var secondHits = 0;
      final mock = http_testing.MockClient((req) async {
        if (req.url.host == 'api1.example.com') return _json([]);
        if (req.url.host == 'api2.example.com') {
          return http.Response('err', 500);
        }
        secondHits++;
        return _json(_tracksJson);
      });
      await expectLater(
        MetingClient(_meting('m1', '主源', 'api1.example.com'), mock)
            .searchWithFallback('晴天', fallbacks: [
          _meting('m2', '备源一', 'api2.example.com'),
          _meting('m3', '备源二', 'api3.example.com'),
        ]),
        throwsA(isA<MusicFailure>()),
      );
      expect(secondHits, 0);
    });

    test('无其他 Meting 源：主源报错直接抛，主源空结果返回空', () async {
      final failing = http_testing.MockClient(
          (req) async => http.Response('err', 500));
      await expectLater(
        MetingClient(_meting('m1', '主源', 'api1.example.com'), failing)
            .searchWithFallback('晴天'),
        throwsA(isA<MusicFailure>()),
      );
      final empty =
          http_testing.MockClient((req) async => _json([]));
      final outcome = await MetingClient(
              _meting('m1', '主源', 'api1.example.com'), empty)
          .searchWithFallback('晴天');
      expect(outcome.tracks, isEmpty);
      expect(outcome.fellBack, isFalse);
    });

    test('歌单加载不换源：主源 500 时抛错，备源一次也不碰', () async {
      var fallbackHits = 0;
      final mock = http_testing.MockClient((req) async {
        if (req.url.host == 'api2.example.com') fallbackHits++;
        return http.Response('err', 500);
      });
      await expectLater(
        MetingClient(_meting('m1', '主源', 'api1.example.com'), mock)
            .playlist(),
        throwsA(isA<MusicFailure>()),
      );
      expect(fallbackHits, 0);
    });
  });

  group('.m3u8 主播单与相对地址', () {
    test('主播单展开各档：标题取 RESOLUTION，相对地址按播单地址解析',
        () {
      final tracks = AudioSourceClient.parseM3u(
        '#EXTM3U\n'
        '#EXT-X-VERSION:3\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720\n'
        '720p.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360\n'
        '360p.m3u8\n',
        'k',
        baseUri: Uri.parse('https://cdn.example.com/hls/master.m3u8'),
      );
      expect(tracks.length, 2);
      expect(tracks[0].title, '1280x720');
      expect(tracks[0].url, 'https://cdn.example.com/hls/720p.m3u8');
      expect(tracks[1].title, '640x360');
      expect(tracks[1].url, 'https://cdn.example.com/hls/360p.m3u8');
    });

    test('无 RESOLUTION 时标题取 BANDWIDTH 换算 kbps', () {
      final tracks = AudioSourceClient.parseM3u(
        '#EXTM3U\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=1500000\n'
        'mid.m3u8\n',
        'k',
      );
      expect(tracks.single.title, '1500kbps');
    });

    test('普通播单相对地址按播单地址解析；不传 baseUri 时保持原样', () {
      const body = '#EXTM3U\n'
          '#EXTINF:-1,歌一\n'
          'songs/a.mp3\n'
          '#EXTINF:-1,歌二\n'
          '/abs/b.mp3\n';
      final resolved = AudioSourceClient.parseM3u(body, 'k',
          baseUri: Uri.parse('https://x.com/list/playlist.m3u'));
      expect(resolved[0].url, 'https://x.com/list/songs/a.mp3');
      expect(resolved[1].url, 'https://x.com/abs/b.mp3');
      final raw = AudioSourceClient.parseM3u(body, 'k');
      expect(raw[0].url, 'songs/a.mp3');
    });

    test('loadDetailed：相对地址的嵌套播单跟一层，嵌套内相对地址再解析',
        () async {
      final mock = http_testing.MockClient((req) async {
        if (req.url.path == '/list.m3u') {
          return http.Response.bytes(
              utf8.encode('#EXTM3U\n'
                  '#EXTINF:-1,直接的歌\n'
                  'https://x.com/direct.mp3\n'
                  'sub/list.m3u\n'),
              200);
        }
        if (req.url.path == '/sub/list.m3u') {
          return http.Response.bytes(
              utf8.encode('#EXTM3U\n'
                  '#EXTINF:-1,嵌套歌一\n'
                  'a.mp3\n'
                  '#EXTINF:-1,嵌套歌二\n'
                  'b.mp3\n'),
              200);
        }
        return http.Response('Not Found', 404);
      });
      final outcome = await AudioSourceClient(mock).loadDetailed(
          const MusicSource(
              key: 'a1',
              name: '直链源',
              type: MusicSourceType.audio,
              urlsText: 'https://x.com/list.m3u'));
      expect(outcome.failures, isEmpty);
      expect(outcome.tracks.length, 3);
      expect(outcome.tracks[0].title, '直接的歌');
      expect(outcome.tracks[1].title, '嵌套歌一');
      expect(outcome.tracks[1].url, 'https://x.com/sub/a.mp3');
      expect(outcome.tracks[2].url, 'https://x.com/sub/b.mp3');
    });

    test('只跟一层：嵌套播单里的播单地址不再展开', () async {
      final mock = http_testing.MockClient((req) async {
        if (req.url.path == '/list.m3u') {
          return http.Response.bytes(
              utf8.encode('#EXTM3U\nsub/list.m3u\n'), 200);
        }
        if (req.url.path == '/sub/list.m3u') {
          return http.Response.bytes(
              utf8.encode('#EXTM3U\n'
                  '#EXTINF:-1,里层的歌\n'
                  'song.mp3\n'
                  'deep.m3u8\n'),
              200);
        }
        return http.Response('Not Found', 404);
      });
      final outcome = await AudioSourceClient(mock).loadDetailed(
          const MusicSource(
              key: 'a1',
              name: '直链源',
              type: MusicSourceType.audio,
              urlsText: 'https://x.com/list.m3u'));
      expect(outcome.failures, isEmpty);
      expect(outcome.tracks.length, 2);
      expect(outcome.tracks[0].url, 'https://x.com/sub/song.mp3');
      // 第二层播单地址原样保留为一条曲目，不再拉取。
      expect(outcome.tracks[1].url, 'https://x.com/sub/deep.m3u8');
    });

    test('主播单各档不往下跟：只拉主播单一次', () async {
      var fetches = 0;
      final mock = http_testing.MockClient((req) async {
        fetches++;
        return http.Response.bytes(
            utf8.encode('#EXTM3U\n'
                '#EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720\n'
                '720p.m3u8\n'
                '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360\n'
                '360p.m3u8\n'),
            200);
      });
      final outcome = await AudioSourceClient(mock).loadDetailed(
          const MusicSource(
              key: 'a1',
              name: '直链源',
              type: MusicSourceType.audio,
              urlsText: 'https://cdn.example.com/hls/master.m3u8'));
      expect(fetches, 1);
      expect(outcome.tracks.length, 2);
      expect(outcome.tracks[0].url,
          'https://cdn.example.com/hls/720p.m3u8');
      expect(outcome.failures, isEmpty);
    });

    test('嵌套播单拉取失败：该行丢掉并记进失败清单，其余曲目照常', () async {
      final mock = http_testing.MockClient((req) async {
        if (req.url.path == '/list.m3u') {
          return http.Response.bytes(
              utf8.encode('#EXTM3U\n'
                  '#EXTINF:-1,直接的歌\n'
                  'https://x.com/direct.mp3\n'
                  'sub/list.m3u\n'),
              200);
        }
        return http.Response('Not Found', 404);
      });
      final outcome = await AudioSourceClient(mock).loadDetailed(
          const MusicSource(
              key: 'a1',
              name: '直链源',
              type: MusicSourceType.audio,
              urlsText: 'https://x.com/list.m3u'));
      expect(outcome.tracks.length, 1);
      expect(outcome.tracks.single.title, '直接的歌');
      expect(outcome.failures.length, 1);
      expect(outcome.failures.single.message, contains('嵌套播单展开失败'));
    });
  });

  group('虾米下线处理', () {
    test('旧配置 server=xiami：读出来自动当 netease', () {
      final back = MusicSource.fromJson(const MusicSource(
        key: 'm1',
        name: '旧源',
        type: MusicSourceType.meting,
        api: 'https://api.example.com/meting/',
        server: 'xiami',
        playlistId: '1',
      ).toJson());
      expect(back.server, 'netease');
    });

    test('normalizeMusicServer：只有 xiami 改，其他平台不动', () {
      expect(normalizeMusicServer('xiami'), 'netease');
      expect(normalizeMusicServer('netease'), 'netease');
      expect(normalizeMusicServer('tencent'), 'tencent');
      expect(normalizeMusicServer('kugou'), 'kugou');
    });

    test('server=xiami 的源发请求时按 netease 请求', () async {
      String? seenServer;
      final mock = http_testing.MockClient((req) async {
        seenServer = req.url.queryParameters['server'];
        return _json(_tracksJson);
      });
      final tracks = await MetingClient(
        const MusicSource(
          key: 'm1',
          name: '旧源',
          type: MusicSourceType.meting,
          api: 'https://api.example.com/meting/',
          server: 'xiami',
          playlistId: '1',
        ),
        mock,
      ).playlist();
      expect(tracks.length, 1);
      expect(seenServer, 'netease');
    });
  });
}
