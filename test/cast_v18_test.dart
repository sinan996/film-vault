/// v18 G1 Chromecast 测试。
///
/// 覆盖：Sender ID 归一化/校验、设备类型区分（DLNA vs Chromecast）、
/// ChromecastCaster（假后端/假会话，不碰真 socket 与真设备）：LAUNCH +
/// LOAD 消息、等接收端就绪、超时、遥控（暂停/继续/快进/音量/进度）、
/// 停止断开、投屏与画中画互斥。
/// 未覆盖：真设备发现与投屏（需 Chromecast 真机 + 局域网，见回传未验证
/// 清单）、bonsoir mDNS 与 Cast socket 本身（package:cast 内部）。
library;

import 'dart:async';

import 'package:film_vault/core/chromecast_common.dart';
import 'package:film_vault/core/picture_in_picture.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

const _device = ChromecastDevice(
  serviceName: 'living-room-tv',
  name: '客厅电视',
  host: '192.168.1.10',
  port: 8009,
);

class _FakeSession implements CastSessionHandle {
  _FakeSession({this.state = CastConnectionState.connecting});

  @override
  CastConnectionState state;

  final _stateCtrl = StreamController<CastConnectionState>.broadcast();
  final _msgCtrl = StreamController<Map<String, dynamic>>.broadcast();

  /// 已发消息：{'namespace': ..., 'payload': ...}。
  final sent = <Map<String, dynamic>>[];
  bool closed = false;

  @override
  Stream<CastConnectionState> get stateStream => _stateCtrl.stream;

  @override
  Stream<Map<String, dynamic>> get messageStream => _msgCtrl.stream;

  @override
  void sendMessage(String namespace, Map<String, dynamic> payload) {
    sent.add({'namespace': namespace, 'payload': payload});
  }

  @override
  Future<void> close() async {
    closed = true;
  }

  void emitState(CastConnectionState s) {
    state = s;
    _stateCtrl.add(s);
  }

  void emitMessage(Map<String, dynamic> m) => _msgCtrl.add(m);

  Future<void> dispose() async {
    await _stateCtrl.close();
    await _msgCtrl.close();
  }
}

class _FakeBackend implements ChromecastBackend {
  List<ChromecastDevice> devices = const [_device];
  _FakeSession? sessionToReturn;
  int connectCalls = 0;

  @override
  Future<List<ChromecastDevice>> discover({
    Duration timeout = const Duration(seconds: 5),
  }) async => devices;

  @override
  Future<CastSessionHandle> connect(ChromecastDevice device) async {
    connectCalls++;
    return sessionToReturn ??
        _FakeSession(state: CastConnectionState.connected);
  }
}

/// 让广播流事件跑完：两个 zero 延迟基本够（假会话直接 add，无 IO）。
Future<void> _pump() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

/// 一条典型的 MEDIA_STATUS（接收端回推）：会话 7、在播、42/300 秒、音量 50%。
Map<String, dynamic> _mediaStatus({
  int mediaSessionId = 7,
  String playerState = 'PLAYING',
  num currentTime = 42,
  num duration = 300,
  num level = 0.5,
}) => {
  'type': 'MEDIA_STATUS',
  'status': [
    {
      'mediaSessionId': mediaSessionId,
      'playerState': playerState,
      'currentTime': currentTime,
      'media': {'duration': duration},
      'volume': {'level': level, 'muted': false},
    },
  ],
};

void main() {
  group('Sender ID', () {
    test('归一化：去空白、转大写', () {
      expect(normalizeCastSenderId(' cc1ad845 '), 'CC1AD845');
      expect(normalizeCastSenderId(''), '');
    });

    test('默认接收器 ID 有效', () {
      expect(defaultCastReceiverAppId, 'CC1AD845');
      expect(isValidCastSenderId(defaultCastReceiverAppId), isTrue);
    });

    test('空串无效', () {
      expect(isValidCastSenderId(''), isFalse);
      expect(isValidCastSenderId('   '), isFalse);
    });

    test('小写同样有效（归一化后判）', () {
      expect(isValidCastSenderId('cc1ad845'), isTrue);
    });

    test('太短 / 太长无效', () {
      expect(isValidCastSenderId('abc'), isFalse);
      expect(isValidCastSenderId('A' * 33), isFalse);
      expect(isValidCastSenderId('ABCD'), isTrue);
      expect(isValidCastSenderId('A' * 32), isTrue);
    });

    test('含空格或非法字符无效', () {
      expect(isValidCastSenderId('CC 1845'), isFalse);
      expect(isValidCastSenderId('CC.1845'), isFalse);
      expect(isValidCastSenderId('my-app_1'), isTrue);
    });
  });

  group('设备类型区分', () {
    test('Chromecast 设备按 serviceName 判等', () {
      const a = ChromecastDevice(
        serviceName: 'tv-1',
        name: '电视 A',
        host: '192.168.1.10',
        port: 8009,
      );
      const b = ChromecastDevice(
        serviceName: 'tv-1',
        name: '改名后的电视',
        host: '192.168.1.99',
        port: 8009,
      );
      const c = ChromecastDevice(
        serviceName: 'tv-2',
        name: '电视 A',
        host: '192.168.1.10',
        port: 8009,
      );
      expect(a, b);
      expect(a, isNot(c));
      expect(a.hashCode, b.hashCode);
    });

    test('DLNA 与 Chromecast 是两种 kind', () {
      expect(CastDeviceKind.dlna, isNot(CastDeviceKind.chromecast));
      expect(CastDeviceKind.values.length, 2);
    });
  });

  group('ChromecastCaster（假后端）', () {
    late _FakeBackend backend;
    late _FakeSession session;
    late ChromecastCaster caster;

    setUp(() {
      backend = _FakeBackend();
      session = _FakeSession(state: CastConnectionState.connected);
      backend.sessionToReturn = session;
      caster = ChromecastCaster(backend: backend);
    });

    tearDown(() async {
      await caster.disconnect();
      await session.dispose();
    });

    test('discover：返回后端给的设备', () async {
      expect(await caster.discover(), [_device]);
    });

    test('cast：Sender ID 无效时不建会话、抛 ArgumentError', () async {
      await expectLater(
        caster.cast(_device, 'http://x/v.mp4', senderId: '  '),
        throwsArgumentError,
      );
      expect(backend.connectCalls, 0);
      expect(caster.isCasting, isFalse);
    });

    test('cast：先 LAUNCH（归一化后的 appId），再 LOAD（mp4 类型与断点）', () async {
      await caster.cast(
        _device,
        'http://x/v.mp4',
        senderId: ' cc1ad845 ',
        title: '测试片',
        startSeconds: 120,
      );
      expect(session.sent.length, 2);
      expect(
        session.sent[0]['namespace'],
        'urn:x-cast:com.google.cast.receiver',
      );
      expect(session.sent[0]['payload'], {
        'type': 'LAUNCH',
        'appId': 'CC1AD845',
      });
      expect(session.sent[1]['namespace'], 'urn:x-cast:com.google.cast.media');
      final load = session.sent[1]['payload'] as Map<String, dynamic>;
      expect(load['type'], 'LOAD');
      expect(load['currentTime'], 120);
      final media = load['media'] as Map<String, dynamic>;
      expect(media['contentId'], 'http://x/v.mp4');
      expect(media['contentType'], 'video/mp4');
      expect(media['metadata']['title'], '测试片');
      expect(caster.isCasting, isTrue);
    });

    test('cast：m3u8 走 HLS 内容类型', () async {
      await caster.cast(_device, 'http://x/v.m3u8', senderId: 'CC1AD845');
      final load = session.sent[1]['payload'] as Map<String, dynamic>;
      final media = load['media'] as Map<String, dynamic>;
      expect(media['contentType'], 'application/x-mpegURL');
    });

    test('cast：会话先 connecting，等到 connected 才 LOAD', () async {
      final waiting = _FakeSession(); // connecting
      backend.sessionToReturn = waiting;
      final waitingCaster = ChromecastCaster(backend: backend);
      final done = waitingCaster.cast(
        _device,
        'http://x/v.mp4',
        senderId: 'CC1AD845',
      );
      await _pump();
      expect(waiting.sent.length, 1); // 只发了 LAUNCH，LOAD 要等 connected
      expect(waiting.sent.single['payload'], {
        'type': 'LAUNCH',
        'appId': 'CC1AD845',
      });
      waiting.emitState(CastConnectionState.connected);
      await done;
      expect(waiting.sent.length, 2);
      expect(waiting.sent[1]['payload']['type'], 'LOAD');
      await waitingCaster.disconnect();
      await waiting.dispose();
    });

    test('cast：接收端一直不就绪 → 超时抛错', () async {
      final waiting = _FakeSession(); // 永远 connecting
      backend.sessionToReturn = waiting;
      final waitingCaster = ChromecastCaster(backend: backend);
      await expectLater(
        waitingCaster.cast(
          _device,
          'http://x/v.mp4',
          senderId: 'CC1AD845',
          connectTimeout: const Duration(milliseconds: 50),
        ),
        throwsA(isA<TimeoutException>()),
      );
      await waitingCaster.disconnect();
      await waiting.dispose();
    });

    test('遥控：没收到媒体状态时 pause/seek 抛 StateError', () async {
      await caster.cast(_device, 'http://x/v.mp4', senderId: 'CC1AD845');
      expect(caster.hasMediaSession, isFalse);
      await expectLater(caster.pause(), throwsStateError);
      await expectLater(caster.seek(10), throwsStateError);
    });

    test('遥控：收到 MEDIA_STATUS 后 pause/resume/seek 带 mediaSessionId', () async {
      await caster.cast(_device, 'http://x/v.mp4', senderId: 'CC1AD845');
      session.emitMessage(_mediaStatus());
      await _pump();
      expect(caster.hasMediaSession, isTrue);
      expect(caster.isPlaying, isTrue);
      await caster.pause();
      await caster.resume();
      await caster.seek(100);
      final media = session.sent
          .where((m) => m['namespace'] == 'urn:x-cast:com.google.cast.media')
          .map((m) => m['payload'] as Map<String, dynamic>)
          .toList();
      // [LOAD, PAUSE, PLAY, SEEK]
      expect(media.map((m) => m['type']), ['LOAD', 'PAUSE', 'PLAY', 'SEEK']);
      expect(media[1]['mediaSessionId'], 7);
      expect(media[3]['currentTime'], 100);
      expect(media[3]['mediaSessionId'], 7);
    });

    test('进度与音量：MEDIA_STATUS 解析；没收到过时为 null', () async {
      expect(await caster.getPosition(), isNull);
      expect(await caster.getVolume(), isNull);
      await caster.cast(_device, 'http://x/v.mp4', senderId: 'CC1AD845');
      session.emitMessage(_mediaStatus());
      await _pump();
      final pos = await caster.getPosition();
      expect(pos?.positionSeconds, 42);
      expect(pos?.durationSeconds, 300);
      expect(await caster.getVolume(), 50);
    });

    test('音量：超界夹住；无媒体会话时走接收端音量', () async {
      await caster.cast(_device, 'http://x/v.mp4', senderId: 'CC1AD845');
      await caster.setVolume(150);
      var last = session.sent.last['payload'] as Map<String, dynamic>;
      expect(last['type'], 'SET_VOLUME');
      expect(last['volume']['level'], 1.0);
      expect(last.containsKey('mediaSessionId'), isFalse); // 接收端音量
      await caster.setVolume(-5);
      last = session.sent.last['payload'] as Map<String, dynamic>;
      expect(last['volume']['level'], 0.0);
      session.emitMessage(_mediaStatus());
      await _pump();
      await caster.setVolume(30);
      last = session.sent.last['payload'] as Map<String, dynamic>;
      expect(last['volume']['level'], closeTo(0.3, 0.001));
      expect(last['mediaSessionId'], 7); // 有会话后走媒体音量
    });

    test('stop：发 STOP 并断开会话', () async {
      await caster.cast(_device, 'http://x/v.mp4', senderId: 'CC1AD845');
      session.emitMessage(_mediaStatus());
      await _pump();
      await caster.stop();
      final last = session.sent.last['payload'] as Map<String, dynamic>;
      expect(last['type'], 'STOP');
      expect(last['mediaSessionId'], 7);
      expect(session.closed, isTrue);
      expect(caster.isCasting, isFalse);
    });
  });

  group('投屏与画中画互斥', () {
    test('投屏进行中，iOS 画中画也不可用', () {
      final s = describePipSupport(
        platform: TargetPlatform.iOS,
        casting: true,
        iosAvPlayerPipEnabled: true,
      );
      expect(s.canEnter, isFalse);
      expect(s.reason, contains('投屏'));
    });

    test('投屏进行中，Android 画中画也不可用', () {
      final s = describePipSupport(
        platform: TargetPlatform.android,
        casting: true,
        androidManifestEnabled: true,
      );
      expect(s.canEnter, isFalse);
    });
  });
}
