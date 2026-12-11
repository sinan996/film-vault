/// QuickJS 引擎实现（原生平台：Android/iOS/桌面）。
library;

import 'dart:convert';

import 'package:flutter_js/flutter_js.dart';
import 'package:http/http.dart' as http;

import 'gbk_codec.dart';
import 'js_spider.dart' show JsEngine;

JsEngine createJsEngine(http.Client? client) => QuickJsEngine(client);

/// QuickJS 引擎（flutter_js）。Web 端无 QuickJS，创建失败时上层会报错。
class QuickJsEngine implements JsEngine {
  final JavascriptRuntime _rt = getJavascriptRuntime();
  final http.Client _http;

  QuickJsEngine([http.Client? client]) : _http = client ?? http.Client() {
    _rt.onMessage('fvFetch', (dynamic args) async {
      final req = (args is String ? jsonDecode(args) : args) as Map;
      final url = (req['url'] ?? '').toString();
      final method = (req['method'] ?? 'GET').toString().toUpperCase();
      final headers = <String, String>{};
      final rawHeaders = req['headers'];
      if (rawHeaders is Map) {
        rawHeaders.forEach((k, v) => headers['$k'] = '$v');
      }
      final body = req['body']?.toString();
      final http.Request request = http.Request(method, Uri.parse(url));
      request.headers.addAll(headers);
      if (body != null) request.body = body;
      final streamed =
          await _http.send(request).timeout(const Duration(seconds: 25));
      final bytes = await streamed.stream.toBytes();
      // 编码：drpy 规则 `编码` 字段随请求透传在 req['encoding']；没有时看
      // 响应头 Content-Type 的 charset。GBK 站（如好趣）走 GBK 解码，
      // 其余 UTF-8。QuickJS 里没有 TextDecoder，所以解码在 Dart 侧做，
      // 适配层拿到的是已解对的文本（见 gbk_codec.dart）。
      final encodingHint = (req['encoding'] ?? '').toString();
      final text = decodeHttpBytes(
        bytes,
        encodingHint: encodingHint,
        contentType: streamed.headers['content-type'],
      );
      return jsonEncode({
        'status': streamed.statusCode,
        'body': text,
      });
    });
    _rt.onMessage('fvLog', (dynamic args) {
      // 爬虫日志只进调试输出，不打扰用户。
      // ignore: avoid_print
      print('[spider] $args');
      return '';
    });
  }

  static const _bootstrap = r'''
const fv = {
  fetch: async (url, opts) => {
    opts = opts || {};
    const raw = await sendMessage('fvFetch', JSON.stringify({
      url: url, method: opts.method || 'GET',
      headers: opts.headers || {}, body: opts.body || null,
    }));
    const r = JSON.parse(raw);
    return {
      status: r.status, text: r.body,
      json: () => JSON.parse(r.body),
    };
  },
  log: (m) => { try { sendMessage('fvLog', String(m)); } catch (e) {} },
};
async function __fv_call(fn, argsJson) {
  const args = JSON.parse(argsJson);
  const target = (typeof spider !== 'undefined' && spider && spider[fn])
    ? spider[fn]
    : globalThis[fn];
  if (typeof target !== 'function') return null;
  const out = await target.apply(null, args);
  return out === undefined ? null : JSON.stringify(out);
}
''';

  @override
  Future<void> load(String code) async {
    final r = await _rt.evaluateAsync(_bootstrap + code);
    _rt.executePendingJob();
    if (r.isError) {
      throw Exception('Spider 脚本加载失败：${r.stringResult}');
    }
  }

  @override
  Future<Object?> call(String fn, List<Object?> args) async {
    final expr =
        '__fv_call(${jsonEncode(fn)}, ${jsonEncode(jsonEncode(args))})';
    final r = await _rt.evaluateAsync(expr);
    _rt.executePendingJob();
    if (r.isError) {
      throw Exception('Spider $fn 执行失败：${r.stringResult}');
    }
    final s = r.stringResult;
    if (s.isEmpty || s == 'null' || s == 'undefined') return null;
    return jsonDecode(s);
  }

  @override
  void dispose() => _rt.dispose();
}

