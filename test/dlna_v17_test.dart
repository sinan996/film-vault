/// v17 G1 DLNA 深化测试。
///
/// 覆盖：SOAP 信封拼装（SetAVTransportURI / Play / Pause / Stop / Seek /
/// SetVolume / GetVolume / GetPositionInfo 的 action 与参数）、时间格式
/// 互转、设备描述解析、去重排序、DlnaCaster 用 MockClient 测 SOAP 收发
///（含非 200 抛错、音量夹界）。
/// 未覆盖：SSDP 组播 socket（RawDatagramSocket 无法注入假实现，
/// discover() 的发现部分只能靠真局域网/真电视验证）；Web stub 只抛
/// UnsupportedError，与 dlna_io 同 API，见 dlna_stub.dart。
///
/// 注意：直接引 dlna_io.dart——dlna.dart 的条件导出在 analyze 下会
/// 解析到 Web stub（无 client 注入参数），flutter test 跑在 VM 上
///（dart:io 可用），直接引 io 实现与线上行为一致。
library;

import 'package:film_vault/core/dlna_io.dart';
import 'package:film_vault/core/dlna_soap.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _deviceXml = '''<?xml version="1.0"?>
<root xmlns="urn:schemas-upnp-org:device-1-0"><device>
<deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
<friendlyName>客厅电视</friendlyName>
<serviceList><service>
<serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
<serviceId>urn:upnp-org:serviceId:AVTransport</serviceId>
<controlURL>/upnp/control/AVTransport</controlURL>
</service></serviceList>
</device></root>''';

const _positionXml = '''<?xml version="1.0"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">
<s:Body><u:GetPositionInfoResponse
xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
<Track>0</Track><TrackDuration>1:00:00</TrackDuration>
<TrackMetaData></TrackMetaData><TrackURI>http://x/1.m3u8</TrackURI>
<RelTime>0:01:30</RelTime><AbsTime>0:01:30</AbsTime>
</u:GetPositionInfoResponse></s:Body></s:Envelope>''';

const _volumeXml = '''<?xml version="1.0"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">
<s:Body><u:GetVolumeResponse
xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
<CurrentVolume>42</CurrentVolume>
</u:GetVolumeResponse></s:Body></s:Envelope>''';

const _device = DlnaDevice(
  name: '客厅电视',
  location: 'http://192.168.1.10:1400/dev.xml',
  controlUrl: 'http://192.168.1.10:1400/upnp/control/AVTransport',
);

void main() {
  group('soapEnvelope', () {
    test('SetAVTransportURI：action、URI 转义、空 MetaData', () {
      final body = soapEnvelope('SetAVTransportURI', {
        'InstanceID': '0',
        'CurrentURI': 'http://x/1.m3u8?a=1&b=2',
        'CurrentURIMetaData': '',
      });
      expect(body, contains('<u:SetAVTransportURI'));
      expect(body, contains('http://x/1.m3u8?a=1&amp;b=2'));
      expect(body, contains('<CurrentURIMetaData></CurrentURIMetaData>'));
    });

    test('Play：Speed 1', () {
      final body = soapEnvelope('Play', {
        'InstanceID': '0',
        'Speed': '1',
      });
      expect(body, contains('<u:Play'));
      expect(body, contains('<Speed>1</Speed>'));
    });

    test('Pause / Stop：只有 InstanceID', () {
      for (final action in ['Pause', 'Stop']) {
        final body = soapEnvelope(action, {'InstanceID': '0'});
        expect(body, contains('<u:$action'));
        expect(body, contains('<InstanceID>0</InstanceID>'));
      }
    });

    test('Seek：REL_TIME + H:MM:SS 目标', () {
      final body = soapEnvelope('Seek', {
        'InstanceID': '0',
        'Unit': 'REL_TIME',
        'Target': formatDlnaTime(90),
      });
      expect(body, contains('<Unit>REL_TIME</Unit>'));
      expect(body, contains('<Target>0:01:30</Target>'));
    });

    test('SetVolume：Master 声道 + 音量值', () {
      final body = soapEnvelope('SetVolume', {
        'InstanceID': '0',
        'Channel': 'Master',
        'DesiredVolume': '42',
      });
      expect(body, contains('<Channel>Master</Channel>'));
      expect(body, contains('<DesiredVolume>42</DesiredVolume>'));
    });

    test('GetPositionInfo / GetVolume：只有 InstanceID（+声道）', () {
      expect(
        soapEnvelope('GetPositionInfo', {'InstanceID': '0'}),
        contains('<u:GetPositionInfo'),
      );
      expect(
        soapEnvelope('GetVolume', {
          'InstanceID': '0',
          'Channel': 'Master',
        }),
        contains('<Channel>Master</Channel>'),
      );
    });
  });

  group('DLNA 时间格式', () {
    test('formatDlnaTime', () {
      expect(formatDlnaTime(0), '0:00:00');
      expect(formatDlnaTime(90), '0:01:30');
      expect(formatDlnaTime(3661), '1:01:01');
    });

    test('parseDlnaTime 往返 + 非法值', () {
      expect(parseDlnaTime('0:01:30'), 90);
      expect(parseDlnaTime('1:02:03'), 3723);
      expect(parseDlnaTime('01:30'), 90);
      expect(parseDlnaTime('NOT_IMPLEMENTED'), isNull);
      expect(parseDlnaTime(''), isNull);
      expect(parseDlnaTime('abc'), isNull);
      expect(parseDlnaTime('0:99:99'), 99 * 60 + 99);
    });
  });

  group('设备描述解析', () {
    test('取 friendlyName + 相对 controlURL 按 location 解析', () {
      final d = parseDeviceDescription(
        _deviceXml,
        'http://192.168.1.10:1400/dev.xml',
      );
      expect(d, isNotNull);
      expect(d!.name, '客厅电视');
      expect(
        d.controlUrl,
        'http://192.168.1.10:1400/upnp/control/AVTransport',
      );
    });

    test('无 AVTransport 服务 → null', () {
      const noAv = '''<?xml version="1.0"?><root><device>
<friendlyName>音箱</friendlyName>
<serviceList><service>
<serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>
<controlURL>/rc</controlURL>
</service></serviceList></device></root>''';
      expect(parseDeviceDescription(noAv, 'http://x/dev.xml'), isNull);
    });

    test('无 friendlyName → 未知设备', () {
      const noName = '''<?xml version="1.0"?><root><device>
<serviceList><service>
<serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
<controlURL>/av</controlURL>
</service></serviceList></device></root>''';
      final d = parseDeviceDescription(noName, 'http://x/dev.xml');
      expect(d?.name, '未知设备');
    });
  });

  group('回包解析', () {
    test('parsePositionInfo：进度 90 秒 / 总时长 3600 秒', () {
      final pos = parsePositionInfo(_positionXml);
      expect(pos, isNotNull);
      expect(pos!.positionSeconds, 90);
      expect(pos.durationSeconds, 3600);
    });

    test('parsePositionInfo：缺字段 → null', () {
      expect(parsePositionInfo('<s:Envelope/>'), isNull);
    });

    test('parseVolume：42；缺字段 → null', () {
      expect(parseVolume(_volumeXml), 42);
      expect(parseVolume('<s:Envelope/>'), isNull);
    });
  });

  test('dedupeSortDevices：同 location 去重，按设备名排序', () {
    const a = DlnaDevice(name: '乙电视', location: 'http://x/2', controlUrl: 'c2');
    const b = DlnaDevice(name: '甲电视', location: 'http://x/1', controlUrl: 'c1');
    const bDup = DlnaDevice(
      name: '甲电视',
      location: 'http://x/1',
      controlUrl: 'c1',
    );
    final out = dedupeSortDevices([a, b, bDup]);
    // 按字符串比较排序（码点序，非拼音）：“乙”(U+4E59) 在“甲”(U+7532) 前。
    expect(out.map((d) => d.name).toList(), ['乙电视', '甲电视']);
  });

  group('DlnaCaster（MockClient 测 SOAP 收发）', () {
    test('cast：先 SetAVTransportURI 再 Play，SOAPAction 与转义正确', () async {
      final actions = <String>[];
      final bodies = <String>[];
      final client = MockClient((http.Request req) async {
        actions.add(req.headers['SOAPAction'] ?? '');
        bodies.add(req.body);
        return http.Response('<s:Envelope/>', 200);
      });
      await DlnaCaster(client: client).cast(
        _device,
        'http://x/1.m3u8?a=1&b=2',
      );
      expect(actions, [
        '"urn:schemas-upnp-org:service:AVTransport:1#SetAVTransportURI"',
        '"urn:schemas-upnp-org:service:AVTransport:1#Play"',
      ]);
      expect(bodies[0], contains('http://x/1.m3u8?a=1&amp;b=2'));
      expect(bodies[1], contains('<Speed>1</Speed>'));
    });

    test('stop / pause / resume：对应 action', () async {
      final actions = <String>[];
      final client = MockClient((http.Request req) async {
        actions.add(req.headers['SOAPAction'] ?? '');
        return http.Response('<s:Envelope/>', 200);
      });
      final caster = DlnaCaster(client: client);
      await caster.stop(_device);
      await caster.pause(_device);
      await caster.resume(_device);
      expect(actions, [
        '"urn:schemas-upnp-org:service:AVTransport:1#Stop"',
        '"urn:schemas-upnp-org:service:AVTransport:1#Pause"',
        '"urn:schemas-upnp-org:service:AVTransport:1#Play"',
      ]);
    });

    test('seek：Target 为 H:MM:SS', () async {
      var body = '';
      final client = MockClient((http.Request req) async {
        body = req.body;
        return http.Response('<s:Envelope/>', 200);
      });
      await DlnaCaster(client: client).seek(_device, 90);
      expect(body, contains('<Target>0:01:30</Target>'));
    });

    test('setVolume：超界夹到 0/100', () async {
      final bodies = <String>[];
      final client = MockClient((http.Request req) async {
        bodies.add(req.body);
        return http.Response('<s:Envelope/>', 200);
      });
      final caster = DlnaCaster(client: client);
      await caster.setVolume(_device, 150);
      await caster.setVolume(_device, -5);
      expect(bodies[0], contains('<DesiredVolume>100</DesiredVolume>'));
      expect(bodies[1], contains('<DesiredVolume>0</DesiredVolume>'));
    });

    test('getPosition：解析 RelTime / TrackDuration', () async {
      final client = MockClient((http.Request req) async {
        return http.Response(_positionXml, 200);
      });
      final pos = await DlnaCaster(client: client).getPosition(_device);
      expect(pos?.positionSeconds, 90);
      expect(pos?.durationSeconds, 3600);
    });

    test('getVolume：解析 CurrentVolume', () async {
      final client = MockClient((http.Request req) async {
        return http.Response(_volumeXml, 200);
      });
      expect(await DlnaCaster(client: client).getVolume(_device), 42);
    });

    test('非 200 抛错（含 action 名与状态码）', () async {
      final client = MockClient(
        (http.Request req) async => http.Response('err', 500),
      );
      await expectLater(
        DlnaCaster(client: client).stop(_device),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('Stop 返回 500'),
          ),
        ),
      );
    });
  });
}
