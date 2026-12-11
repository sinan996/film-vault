/// DLNA 纯函数：SOAP 信封拼装、时间格式、设备描述解析、去重排序。
///
/// 不含 dart:io / socket / http，io 版与 Web stub 共用，单测直接覆盖。
/// 原生 socket（SSDP 组播）与 HTTP 收发在 dlna_io.dart，单测覆盖不到，
/// 见 test/dlna_v17_test.dart 顶部的说明。
library;

import 'package:xml/xml.dart';

class DlnaDevice {
  final String name;
  final String location;
  final String controlUrl;
  const DlnaDevice({
    required this.name,
    required this.location,
    required this.controlUrl,
  });
}

/// GetPositionInfo 的结果：当前进度 / 总时长（秒）。
class DlnaPosition {
  final int positionSeconds;
  final int durationSeconds;
  const DlnaPosition({
    required this.positionSeconds,
    required this.durationSeconds,
  });
}

String escapeXml(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

/// 拼一个 AVTransport SOAP 信封。[args] 按传入顺序写进 Body。
/// 涉及的 action：SetAVTransportURI / Play / Pause / Stop / Seek /
/// SetVolume / GetVolume / GetPositionInfo。
String soapEnvelope(String action, Map<String, String> args) {
  final buf = StringBuffer(
    '<?xml version="1.0" encoding="utf-8"?>'
    '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
    's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
    '<s:Body><u:$action '
    'xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">',
  );
  for (final e in args.entries) {
    buf.write('<${e.key}>${escapeXml(e.value)}</${e.key}>');
  }
  buf.write('</u:$action></s:Body></s:Envelope>');
  return buf.toString();
}

/// 秒 → UPnP 时间 "H:MM:SS"（Seek 的 Target、GetPositionInfo 的回值都用它）。
String formatDlnaTime(int seconds) {
  final s = seconds.clamp(0, 86399);
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final sec = s % 60;
  return '$h:${m.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}';
}

/// "H:MM:SS" / "MM:SS" → 秒；空串、"NOT_IMPLEMENTED"、非法值返回 null。
int? parseDlnaTime(String? text) {
  final t = (text ?? '').trim();
  if (t.isEmpty || t.toUpperCase() == 'NOT_IMPLEMENTED') return null;
  final parts = t.split(':');
  if (parts.length < 2 || parts.length > 3) return null;
  final nums = <int>[];
  for (final p in parts) {
    final n = int.tryParse(p);
    if (n == null || n < 0) return null;
    nums.add(n);
  }
  if (nums.length == 2) return nums[0] * 60 + nums[1];
  return nums[0] * 3600 + nums[1] * 60 + nums[2];
}

/// 解析设备描述 XML：取 friendlyName 与 AVTransport 服务的 controlURL
///（相对地址按 location 解析）。无 AVTransport 服务返回 null。
/// 抛 XmlParserException 时调用方忽略该设备（见 DlnaCaster._describe）。
DlnaDevice? parseDeviceDescription(String xmlText, String location) {
  final doc = XmlDocument.parse(xmlText);
  var name = '未知设备';
  for (final el in doc.findAllElements('friendlyName')) {
    name = el.innerText.trim();
    break;
  }
  String? control;
  for (final svc in doc.findAllElements('service')) {
    final type = svc.getElement('serviceType')?.innerText ?? '';
    if (type.contains('AVTransport')) {
      final ctrl = svc.getElement('controlURL')?.innerText.trim() ?? '';
      if (ctrl.isNotEmpty) {
        control = Uri.parse(location).resolve(ctrl).toString();
      }
      break;
    }
  }
  if (control == null) return null;
  return DlnaDevice(name: name, location: location, controlUrl: control);
}

/// 解析 GetPositionInfo 回包：RelTime=进度，TrackDuration=总时长。
DlnaPosition? parsePositionInfo(String xmlText) {
  final doc = XmlDocument.parse(xmlText);
  String? textOf(String tag) {
    for (final el in doc.findAllElements(tag)) {
      return el.innerText.trim();
    }
    return null;
  }

  final pos = parseDlnaTime(textOf('RelTime'));
  final dur = parseDlnaTime(textOf('TrackDuration'));
  if (pos == null || dur == null) return null;
  return DlnaPosition(positionSeconds: pos, durationSeconds: dur);
}

/// 解析 GetVolume 回包的 CurrentVolume（0..100），无值返回 null。
int? parseVolume(String xmlText) {
  final doc = XmlDocument.parse(xmlText);
  for (final el in doc.findAllElements('CurrentVolume')) {
    return int.tryParse(el.innerText.trim());
  }
  return null;
}

/// 去重（同一 location 只留第一个）并按设备名排序（不区分大小写，
/// 中文名按字符串比较）。发现时同一设备常回多个 SSDP 响应。
List<DlnaDevice> dedupeSortDevices(List<DlnaDevice> devices) {
  final seen = <String>{};
  final out = <DlnaDevice>[];
  for (final d in devices) {
    if (seen.add(d.location)) out.add(d);
  }
  out.sort(
    (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
  );
  return out;
}
