import 'dart:io';

import 'package:film_vault/core/gbk_codec.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('GBK 解码', () {
    test('常用汉字与 ASCII 混合', () {
      // 好人 + CCTV + 标点，均取自 Python gbk 编码器的编码结果。
      final bytes = <int>[
        0xBA, 0xC3, // 好
        0xC8, 0xCB, // 人
        0x43, 0x43, 0x54, 0x56, // CCTV
        0xA3, 0xAC, // ，
        0xCD, 0xF8, 0xC2, 0xE7, // 网络
        0xB5, 0xE7, 0xCA, 0xD3, // 电视
      ];
      expect(decodeGbk(bytes), '好人CCTV，网络电视');
    });

    test('单字节 0x80 按 WHATWG 解为 €', () {
      expect(decodeGbk([0x80]), '€');
    });

    test('非法字节只产一个 U+FFFD，不吞下一字节', () {
      // 0xFF 是非法 lead；后跟合法双字节 好(0xBAC3)，应保留。
      expect(decodeGbk([0xFF, 0xBA, 0xC3]), '\uFFFD好');
      // 截断的 lead（末尾单个 0xBA）也只产一个 U+FFFD。
      expect(decodeGbk([0xBA]), '\uFFFD');
      // lead 后跟非法 trail：只消费 lead，trail 按新字节重解释
      //（0x20 是空格，不应被吞掉）。
      expect(decodeGbk([0xBA, 0x20]), '\uFFFD ');
    });

    test('decodeHttpBytes：encoding 提示优先于响应头', () {
      final gbkBytes = [0xBA, 0xC3, 0xC8, 0xCB]; // 好人
      expect(
        decodeHttpBytes(gbkBytes, encodingHint: 'GBK'),
        '好人',
      );
      expect(
        decodeHttpBytes(gbkBytes, encodingHint: 'gb2312'),
        '好人',
      );
      // 无提示时看响应头 charset。
      expect(
        decodeHttpBytes(gbkBytes, contentType: 'text/html; charset=gbk'),
        '好人',
      );
      // 提示优先：提示 utf-8 时即使响应头说 gbk 也不走 GBK。
      expect(
        decodeHttpBytes(gbkBytes, encodingHint: 'utf-8',
            contentType: 'text/html; charset=gbk'),
        isNot('好人'),
      );
      // 默认 UTF-8。
      expect(decodeHttpBytes('你好'.codeUnits.map((c) => c).toList(),
          encodingHint: ''), isNotEmpty);
      expect(
        decodeHttpBytes([0xE4, 0xBD, 0xA0, 0xE5, 0xA5, 0xBD]),
        '你好',
      );
    });

    test('charsetFromContentType', () {
      expect(charsetFromContentType('text/html; charset=gbk'), 'gbk');
      expect(charsetFromContentType('text/html;charset="GB2312"'), 'gb2312');
      expect(charsetFromContentType('application/json'), isNull);
      expect(charsetFromContentType(null), isNull);
    });
  });

  group('好趣真实 GBK 页面回归（与 Python gbk 解码对照）', () {
    test('home.html 解码后标题正确、零替换字符', () {
      final bytes = File(
        '../../other-sources-test/fixtures/haoqu/home.html',
      ).readAsBytesSync();
      final text = decodeHttpBytes(bytes, encodingHint: 'GBK');
      expect(text, contains('好趣网 - 2000套高清网络电视直播在线观看'));
      expect(text.contains('\uFFFD'), isFalse);
      // Python gbk 解码长度 34131 字符；Dart 解码须一致。
      expect(text.length, 34131);
    });

    test('cat1.html 解码后标题正确、零替换字符', () {
      final bytes = File(
        '../../other-sources-test/fixtures/haoqu/cat1.html',
      ).readAsBytesSync();
      final text = decodeHttpBytes(bytes, encodingHint: 'GBK');
      expect(text, contains('CCTV在线直播,中央电视台在线直播'));
      expect(text.contains('\uFFFD'), isFalse);
      expect(text.length, 29711);
    });
  });
}
