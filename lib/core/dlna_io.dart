/// DLNA 投屏（原生平台）：SSDP 发现 MediaRenderer，
/// 取设备描述拿 AVTransport 控制地址，SOAP 发 SetAVTransportURI + Play，
/// v17 补 SOAP 遥控：Stop / Pause / Play / Seek / 音量 / 查进度。
///
/// 注意：Chromecast 不走 DLNA，本版不接（需 Google Cast SDK 与 Sender
/// App ID，见投屏设备选择页的说明）。
/// [http.Client] 可注入：单测用 MockClient 覆盖 SOAP 部分；SSDP 组播
/// socket 无法注入，单测覆盖不到，见 test/dlna_v17_test.dart。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'dlna_soap.dart';

export 'dlna_soap.dart' show DlnaDevice, DlnaPosition;

class DlnaCaster {
  DlnaCaster({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  static final _ssdpAddr = InternetAddress('239.255.255.250');
  static const _ssdpPort = 1900;

  /// 发现局域网 MediaRenderer。[timeout] 可调（默认 3 秒）；
  /// 结果去重（同一设备常回多个响应）并按设备名排序。
  Future<List<DlnaDevice>> discover(
      {Duration timeout = const Duration(seconds: 3)}) async {
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    final locations = <String>{};
    final done = Completer<void>();
    final sub = socket.listen((event) {
      if (event == RawSocketEvent.read) {
        final dg = socket.receive();
        if (dg == null) return;
        final text = utf8.decode(dg.data, allowMalformed: true);
        for (final line in text.split('\r\n')) {
          final idx = line.toLowerCase().indexOf('location:');
          if (idx >= 0) {
            locations.add(line.substring(idx + 'location:'.length).trim());
          }
        }
      }
    });
    const search = 'M-SEARCH * HTTP/1.1\r\n'
        'HOST: 239.255.255.250:1900\r\n'
        'MAN: "ssdp:discover"\r\n'
        'MX: 2\r\n'
        'ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n';
    socket.send(utf8.encode(search), _ssdpAddr, _ssdpPort);
    Timer(timeout, () {
      if (!done.isCompleted) done.complete();
    });
    await done.future;
    await sub.cancel();
    socket.close();

    final devices = <DlnaDevice>[];
    for (final loc in locations) {
      try {
        final d = await _describe(loc);
        if (d != null) devices.add(d);
      } catch (_) {}
    }
    return dedupeSortDevices(devices);
  }

  Future<DlnaDevice?> _describe(String location) async {
    final resp = await _client
        .get(Uri.parse(location))
        .timeout(const Duration(seconds: 5));
    if (resp.statusCode != 200) return null;
    return parseDeviceDescription(utf8.decode(resp.bodyBytes), location);
  }

  /// 投屏：SetAVTransportURI + Play。
  Future<void> cast(DlnaDevice device, String mediaUrl, {String title = ''}) async {
    await _soap(device.controlUrl, 'SetAVTransportURI', {
      'InstanceID': '0',
      'CurrentURI': mediaUrl,
      'CurrentURIMetaData': '',
    });
    await _soap(device.controlUrl, 'Play', {
      'InstanceID': '0',
      'Speed': '1',
    });
  }

  /// 停止投屏（电视端停播；之后本机回本地播放见播放页）。
  Future<void> stop(DlnaDevice device) async {
    await _soap(device.controlUrl, 'Stop', {'InstanceID': '0'});
  }

  /// 暂停电视端播放。
  Future<void> pause(DlnaDevice device) async {
    await _soap(device.controlUrl, 'Pause', {'InstanceID': '0'});
  }

  /// 继续电视端播放（与 pause 对应）。
  Future<void> resume(DlnaDevice device) async {
    await _soap(device.controlUrl, 'Play', {
      'InstanceID': '0',
      'Speed': '1',
    });
  }

  /// 跳到指定秒数（REL_TIME）。
  Future<void> seek(DlnaDevice device, int seconds) async {
    await _soap(device.controlUrl, 'Seek', {
      'InstanceID': '0',
      'Unit': 'REL_TIME',
      'Target': formatDlnaTime(seconds),
    });
  }

  /// 电视端音量 0..100（超界按 0/100 夹住）。
  Future<void> setVolume(DlnaDevice device, int level) async {
    await _soap(device.controlUrl, 'SetVolume', {
      'InstanceID': '0',
      'Channel': 'Master',
      'DesiredVolume': level.clamp(0, 100).toString(),
    });
  }

  /// 电视端当前音量 0..100；设备不回值时返回 null。
  Future<int?> getVolume(DlnaDevice device) async {
    final body = await _soap(device.controlUrl, 'GetVolume', {
      'InstanceID': '0',
      'Channel': 'Master',
    });
    return parseVolume(body);
  }

  /// 电视端当前进度 / 总时长；设备不回值时返回 null。
  Future<DlnaPosition?> getPosition(DlnaDevice device) async {
    final body = await _soap(device.controlUrl, 'GetPositionInfo', {
      'InstanceID': '0',
    });
    return parsePositionInfo(body);
  }

  /// 发一个 AVTransport SOAP 动作，返回响应体；非 200 抛错。
  Future<String> _soap(
    String controlUrl,
    String action,
    Map<String, String> args,
  ) async {
    final resp = await _client
        .post(
          Uri.parse(controlUrl),
          headers: {
            'Content-Type': 'text/xml; charset="utf-8"',
            'SOAPAction':
                '"urn:schemas-upnp-org:service:AVTransport:1#$action"',
          },
          body: soapEnvelope(action, args),
        )
        .timeout(const Duration(seconds: 8));
    if (resp.statusCode != 200) {
      throw Exception('投屏 $action 返回 ${resp.statusCode}');
    }
    return resp.body;
  }
}
