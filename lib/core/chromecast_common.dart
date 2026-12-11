/// Chromecast 投屏（v18 G1）：纯 Dart 的 Cast v2 通路，不引原生
/// Google Cast SDK。
///
/// 通路说明（逐项核实过，不是没找）：
/// - 插件选型：pub 上的 `cast` 2.1.0（纯 Dart，bonsoir 做 mDNS 发现 +
///   protobuf 走 Cast v2 协议），沙箱 `flutter pub add cast` 正常拉到，
///   已进 pubspec.yaml（`cast: ^2.1.0` + `bonsoir: ^7.0.0`），现有依赖
///   版本未动（见回传）。
///   `dart_chromecast` 0.3.3 只要 Dart <3.0、`flutter_cast_video` 1.2.0
///   只要 Flutter <2.0、`flutter_video_cast` 只要 Flutter <2.0，均与本
///   工程（Dart ^3.14）不兼容，故不用。
/// - 该插件是底层协议封装：建会话（`CastSessionManager`）+ 收发消息
///   （`CastSession.sendMessage`）有，但 LAUNCH 接收端（appId 即 Sender ID）
///   与 LOAD 播媒体要自己按 Cast 协议发——见 [ChromecastCaster.cast]；
///   且它自带的发现模块编不过（bonsoir 3.x 写法 vs 解析到的 7.1.6），
///   发现由 chromecast_io.dart 直接按 bonsoir 7.x API 重写。
/// - Sender ID：接收端应用 ID，设置页填、只存本机（见 store 的
///   `castSenderId`）；没有自己的接收端时可填默认接收器 [defaultCastReceiverAppId]。
/// - 平台：mDNS 发现与 Cast socket 都要 dart:io，原生平台走
///   chromecast_io.dart（package:cast），Web 走 chromecast_stub.dart
///  （发现恒为空、投屏抛 UnsupportedError），分发见 chromecast.dart。
///   iOS 另需 Info.plist 的 NSBonjourServices（`_googlecast._tcp`）与
///   NSLocalNetworkUsageDescription，否则系统不放行局域网发现。
/// - 投屏与画中画互斥：沿用 v17 逻辑——投屏进行中 describePipSupport
///   直接不可用（见 picture_in_picture.dart），画中画进行中点投屏
///   也被播放页拦下（见 player_page `_cast`）。
library;

import 'dart:async';

import 'chromecast_stub.dart'
    if (dart.library.io) 'chromecast_io.dart'
    as cast_backend;
import 'dlna_soap.dart';

/// Google 公开的默认接收器（Default Media Receiver）：只能播常规
/// mp4 / HLS，没有自己的接收端时可直接填这个 ID。
const String defaultCastReceiverAppId = 'CC1AD845';

/// 归一化 Sender ID：去首尾空白、转大写（Cast 应用 ID 统一大写）。
String normalizeCastSenderId(String raw) => raw.trim().toUpperCase();

/// Sender ID 是否可用：归一化后非空、4~32 位、只含字母数字 / 下划线 /
/// 连字符。默认接收器 CC1AD845 通过；空串不通过。
bool isValidCastSenderId(String raw) {
  final id = normalizeCastSenderId(raw);
  if (id.isEmpty || id.length < 4 || id.length > 32) return false;
  return RegExp(r'^[A-Z0-9_-]+$').hasMatch(id);
}

/// 投屏设备种类：设备选择页 DLNA 与 Chromecast 分组用。
enum CastDeviceKind { dlna, chromecast }

/// 一个 Chromecast 设备（mDNS 发现结果；与 package:cast 的 CastDevice
/// 同义的本应用版，避免 hub 文件直接依赖 package:cast，Web 构建不受影响）。
class ChromecastDevice {
  /// 局域网内唯一（mDNS 服务名）。
  final String serviceName;

  /// 设备显示名。
  final String name;
  final String host;
  final int port;

  const ChromecastDevice({
    required this.serviceName,
    required this.name,
    required this.host,
    required this.port,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ChromecastDevice && other.serviceName == serviceName);

  @override
  int get hashCode => serviceName.hashCode;
}

/// 投屏连接状态（与 package:cast 的 CastSessionState 同义的本应用版）。
enum CastConnectionState { connecting, connected, closed }

/// Cast 会话的最小门面：[ChromecastCaster] 只依赖这个接口，单测用假
/// 实现，不碰真 socket / 真设备。
abstract class CastSessionHandle {
  CastConnectionState get state;
  Stream<CastConnectionState> get stateStream;
  Stream<Map<String, dynamic>> get messageStream;
  void sendMessage(String namespace, Map<String, dynamic> payload);
  Future<void> close();
}

/// 发现 + 建会话的后端：原生平台走 package:cast，Web 走 stub。
abstract class ChromecastBackend {
  Future<List<ChromecastDevice>> discover({
    Duration timeout = const Duration(seconds: 5),
  });
  Future<CastSessionHandle> connect(ChromecastDevice device);
}

/// Chromecast 投屏控制器：发现、LAUNCH 接收端、LOAD 播媒体、遥控。
///
/// 用法与 DLNA 的 DlnaCaster 对齐（同名方法：discover / cast / stop /
/// pause / resume / seek / setVolume / getVolume / getPosition），播放页
/// 遥控条两路共用一套调用形状，只在取设备与取进度时分流。
/// [backend] 可注入假实现（单测用）；不传时用当前平台的真实后端。
class ChromecastCaster {
  ChromecastCaster({ChromecastBackend? backend})
    : _backend = backend ?? cast_backend.createChromecastBackend();

  final ChromecastBackend _backend;

  static const _nsReceiver = 'urn:x-cast:com.google.cast.receiver';
  static const _nsMedia = 'urn:x-cast:com.google.cast.media';

  CastSessionHandle? _session;
  StreamSubscription<Map<String, dynamic>>? _msgSub;

  /// 接收端最新一条 MEDIA_STATUS 里的媒体会话（遥控命令要带它）。
  int? _mediaSessionId;

  /// 接收端最新一条 MEDIA_STATUS 的 status[0]（进度/音量/播放态现查现用）。
  Map<String, dynamic>? _lastMediaStatus;

  bool get isCasting => _session != null;

  /// 接收端是否已回过媒体状态（没回过时遥控命令发不出去）。
  bool get hasMediaSession => _mediaSessionId != null;

  /// 接收端当前是否在播（没收到过状态时 null，不猜）。
  bool? get isPlaying {
    final state = _lastMediaStatus?['playerState'];
    if (state == 'PLAYING') return true;
    if (state == 'PAUSED') return false;
    return null;
  }

  Future<List<ChromecastDevice>> discover({
    Duration timeout = const Duration(seconds: 5),
  }) => _backend.discover(timeout: timeout);

  /// 投屏：连设备 → LAUNCH 接收端（[senderId] 即接收端应用 ID）→
  /// 等接收端就绪 → LOAD 播 [mediaUrl]（从 [startSeconds] 起播）。
  ///
  /// [senderId] 无效时直接抛 ArgumentError，不建会话；接收端
  /// [connectTimeout] 内没就绪抛 TimeoutException（常为 Sender ID
  /// 填错或电视不在线）。
  Future<void> cast(
    ChromecastDevice device,
    String mediaUrl, {
    required String senderId,
    String title = '',
    int startSeconds = 0,
    Duration connectTimeout = const Duration(seconds: 15),
  }) async {
    final appId = normalizeCastSenderId(senderId);
    if (!isValidCastSenderId(appId)) {
      throw ArgumentError('Sender ID 无效：请先在设置里填写 Chromecast Sender ID');
    }
    await disconnect();
    final session = await _backend.connect(device);
    _session = session;
    _msgSub = session.messageStream.listen(_onMessage, onError: (_) {});
    session.sendMessage(_nsReceiver, {'type': 'LAUNCH', 'appId': appId});
    if (session.state != CastConnectionState.connected) {
      await session.stateStream
          .firstWhere((s) => s == CastConnectionState.connected)
          .timeout(
            connectTimeout,
            onTimeout: () => throw TimeoutException(
              'Chromecast 接收端无响应（${connectTimeout.inSeconds} 秒）：请确认 Sender ID 正确且电视在线',
            ),
          );
    }
    session.sendMessage(_nsMedia, {
      'type': 'LOAD',
      'autoplay': true,
      'currentTime': startSeconds,
      'media': {
        'contentId': mediaUrl,
        'contentType': mediaUrl.toLowerCase().contains('.m3u8')
            ? 'application/x-mpegURL'
            : 'video/mp4',
        'streamType': 'BUFFERED',
        'metadata': {'type': 0, 'metadataType': 0, 'title': title},
      },
    });
  }

  /// 停止投屏：电视端停播并断开会话（断不开也不抛错，播放页复位要紧）。
  Future<void> stop() async {
    final session = _session;
    if (session != null && _mediaSessionId != null) {
      try {
        session.sendMessage(_nsMedia, {
          'type': 'STOP',
          'mediaSessionId': _mediaSessionId,
        });
      } catch (_) {}
    }
    await disconnect();
  }

  /// 断开会话并清掉本地状态（stop / 换集 / 换源 / 退出播放页时调）。
  Future<void> disconnect() async {
    await _msgSub?.cancel();
    _msgSub = null;
    final session = _session;
    _session = null;
    _mediaSessionId = null;
    _lastMediaStatus = null;
    if (session != null) {
      try {
        await session.close();
      } catch (_) {}
    }
  }

  Future<void> pause() async {
    final id = _requireMediaSession();
    _session!.sendMessage(_nsMedia, {'type': 'PAUSE', 'mediaSessionId': id});
  }

  Future<void> resume() async {
    final id = _requireMediaSession();
    _session!.sendMessage(_nsMedia, {'type': 'PLAY', 'mediaSessionId': id});
  }

  Future<void> seek(int seconds) async {
    final id = _requireMediaSession();
    _session!.sendMessage(_nsMedia, {
      'type': 'SEEK',
      'currentTime': seconds,
      'mediaSessionId': id,
    });
  }

  /// 电视端音量 0..100（超界夹住，与 DlnaCaster.setVolume 同口径）。
  Future<void> setVolume(int level) async {
    final session = _session;
    if (session == null) return;
    final clamped = level.clamp(0, 100);
    final id = _mediaSessionId;
    if (id != null) {
      session.sendMessage(_nsMedia, {
        'type': 'SET_VOLUME',
        'volume': {'level': clamped / 100},
        'mediaSessionId': id,
      });
    } else {
      // 还没收到媒体状态：走接收端音量（不带 mediaSessionId 也能调）。
      session.sendMessage(_nsReceiver, {
        'type': 'SET_VOLUME',
        'volume': {'level': clamped / 100},
      });
    }
  }

  /// 电视端音量 0..100（没收到过媒体状态时 null，不猜）。
  Future<int?> getVolume() async {
    final level = _lastMediaStatus?['volume']?['level'];
    if (level is num) return (level * 100).round().clamp(0, 100);
    return null;
  }

  /// 电视端进度（与 DlnaCaster.getPosition 同返回类型，播放页遥控条
  /// 两路共用一套进度换算；没收到过媒体状态时 null）。
  Future<DlnaPosition?> getPosition() async {
    final status = _lastMediaStatus;
    if (status == null) return null;
    final pos = status['currentTime'];
    final dur = status['media']?['duration'];
    if (pos is! num || dur is! num) return null;
    return DlnaPosition(
      positionSeconds: pos.toInt(),
      durationSeconds: dur.toInt(),
    );
  }

  int _requireMediaSession() {
    final session = _session;
    final id = _mediaSessionId;
    if (session == null || id == null) {
      throw StateError('未收到 Chromecast 接收端媒体状态，遥控命令发不出去');
    }
    return id;
  }

  void _onMessage(Map<String, dynamic> payload) {
    if (payload['type'] != 'MEDIA_STATUS') return;
    final status = payload['status'];
    if (status is List && status.isNotEmpty && status.first is Map) {
      _lastMediaStatus = Map<String, dynamic>.from(status.first as Map);
      final msid = _lastMediaStatus!['mediaSessionId'];
      if (msid is int) _mediaSessionId = msid;
    }
  }
}
