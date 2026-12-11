/// Chromecast 原生后端（v18 G1）：package:cast 的 Cast v2 协议核心 +
/// bonsoir 7.x 的 mDNS 发现，不引原生 Google Cast SDK。
///
/// 只在原生平台编译（chromecast_common.dart 的条件 import）；Web 不编
/// 这个文件，package:cast 里的 dart:io 不会进 Web 构建。
///
/// 依赖选型如实记录（踩过的坑）：`cast` 2.1.0 的 barrel（`package:cast/cast.dart`）
/// 编不过——它自带的 `discovery_service.dart` 是按 bonsoir 3.x API 写的
/// （`discovery.ready` / `event.type`），而 pub 按 `bonsoir: >=3.0.0`
/// 解析到 7.1.6，API 已变（`initialize()` / 密封事件类）。所以这里不引
/// barrel：协议部分只引 `package:cast/session.dart`、
/// `package:cast/session_manager.dart`、`package:cast/device.dart`
/// （三者只依赖 socket/protobuf，不碰 bonsoir）；发现部分直接用
/// bonsoir 7.x 的 API 自己写（`BonsoirDiscovery` + 密封事件类），与
/// cast 自带的发现逻辑等价（`_googlecast._tcp`、found 后 resolve、
/// resolved 后取 host/port/attributes 里的名字）。
/// 备选是把 bonsoir 钉回 3.x，但 3.x 是 2023 年的老版，与 Flutter 3.50
/// 的兼容性未经验证，不如用新版 bonsoir + 拆包引用。
library;

import 'package:bonsoir/bonsoir.dart';
import 'package:cast/device.dart' as cast_pkg;
import 'package:cast/session.dart' as cast_pkg;
import 'package:cast/session_manager.dart' as cast_pkg;

import 'chromecast_common.dart';

ChromecastBackend createChromecastBackend() => _PackageCastBackend();

CastConnectionState _toState(cast_pkg.CastSessionState s) => switch (s) {
  cast_pkg.CastSessionState.connected => CastConnectionState.connected,
  cast_pkg.CastSessionState.closed => CastConnectionState.closed,
  _ => CastConnectionState.connecting,
};

class _PackageCastSessionHandle implements CastSessionHandle {
  _PackageCastSessionHandle(this._session);

  final cast_pkg.CastSession _session;

  @override
  CastConnectionState get state => _toState(_session.state);

  @override
  Stream<CastConnectionState> get stateStream =>
      _session.stateStream.map(_toState);

  @override
  Stream<Map<String, dynamic>> get messageStream => _session.messageStream;

  @override
  void sendMessage(String namespace, Map<String, dynamic> payload) =>
      _session.sendMessage(namespace, payload);

  @override
  Future<void> close() => _session.close();
}

class _PackageCastBackend implements ChromecastBackend {
  @override
  Future<List<ChromecastDevice>> discover({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final found = <ChromecastDevice>[];
    final seen = <String>{};
    final discovery = BonsoirDiscovery(type: '_googlecast._tcp');
    await discovery.initialize();
    discovery.eventStream?.listen((event) {
      switch (event) {
        case BonsoirDiscoveryServiceFoundEvent():
          // 找到先解析，拿到 host 地址后再收进结果。
          event.service.resolve(discovery.serviceResolver);
        case BonsoirDiscoveryServiceResolvedEvent():
          final service = event.service;
          final host = _pickHost(service.hostAddresses);
          if (host == null || !seen.add(service.name)) return;
          found.add(
            ChromecastDevice(
              serviceName: service.name,
              name: _displayName(service),
              host: host,
              port: service.port,
            ),
          );
        default:
          break;
      }
    });
    await discovery.start();
    await Future.delayed(timeout);
    await discovery.stop();
    return found;
  }

  @override
  Future<CastSessionHandle> connect(ChromecastDevice device) async {
    final session = await cast_pkg.CastSessionManager().startSession(
      cast_pkg.CastDevice(
        serviceName: device.serviceName,
        name: device.name,
        host: device.host,
        port: device.port,
      ),
    );
    return _PackageCastSessionHandle(session);
  }

  /// 显示名：mDNS 属性里的型号/友好名优先（与 cast 自带发现同口径），
  /// 都没有时用服务名。
  String _displayName(BonsoirService service) {
    final name = [
      service.attributes['md'],
      service.attributes['fn'],
    ].whereType<String>().join(' - ');
    return name.isEmpty ? service.name : name;
  }

  /// 优先取 IPv4 地址（Cast socket 连 IPv6 链路地址不可靠），没有
  /// IPv4 时取第一个地址，都没有返回 null（该设备跳过）。
  String? _pickHost(List<String> addresses) {
    for (final a in addresses) {
      if (RegExp(r'^\d+\.\d+\.\d+\.\d+$').hasMatch(a)) return a;
    }
    return addresses.isEmpty ? null : addresses.first;
  }
}
