/// 本地 m3u8 清洗代理（去广告第三层的落地形态）。
/// 在 127.0.0.1 起一个临时 HTTP 服务：
///   /p?u=<url>  拉取播放列表 -> M3u8Filter 清洗 -> 返回干净列表；
///               主列表的子列表地址改写回本代理，实现递归清洗；
///               媒体分片地址保持绝对直连，不经过代理（省带宽）。
/// 仅原生平台可用（dart:io）；Web 端二期用服务端代理替代。
library;

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'adblock.dart';
import 'm3u8_filter.dart';

class M3u8Proxy {
  HttpServer? _server;
  AdBlocker adBlocker;
  bool strongMode;

  M3u8Proxy({required this.adBlocker, this.strongMode = false});

  int get port => _server?.port ?? 0;
  bool get running => _server != null;

  Future<void> start() async {
    if (_server != null) return;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen(_handle);
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  /// 把原始播放地址换成走代理的地址；非 m3u8 直接返回原地址。
  String proxied(String url) {
    if (_server == null) return url;
    if (!url.toLowerCase().contains('.m3u8')) return url;
    final u = Uri.encodeQueryComponent(url);
    return 'http://127.0.0.1:$port/p?u=$u';
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      if (req.uri.path != '/p') {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      final target = req.uri.queryParameters['u'];
      if (target == null || target.isEmpty) {
        req.response.statusCode = HttpStatus.badRequest;
        await req.response.close();
        return;
      }
      final targetUri = Uri.parse(target);
      if (adBlocker.isBlocked(targetUri)) {
        req.response.statusCode = HttpStatus.forbidden;
        await req.response.close();
        return;
      }
      final resp = await http.get(targetUri, headers: const {
        'User-Agent':
            'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36',
      }).timeout(const Duration(seconds: 20));

      final body = utf8.decode(resp.bodyBytes);
      if (!body.contains('#EXTM3U')) {
        // 不是播放列表，原样透传。
        req.response.headers.contentType =
            ContentType('application', 'vnd.apple.mpegurl');
        req.response.write(body);
        await req.response.close();
        return;
      }

      final filter = M3u8Filter(adBlocker: adBlocker, strongMode: strongMode);
      final result = filter.clean(body, targetUri);
      var content = result.content;
      if (result.isMaster) {
        // 子列表继续走代理，递归清洗。
        content = content.split('\n').map((line) {
          if (line.startsWith('#')) return line;
          return proxied(line);
        }).join('\n');
      }
      req.response.headers.contentType =
          ContentType('application', 'vnd.apple.mpegurl');
      req.response.write(content);
      await req.response.close();
    } catch (_) {
      try {
        req.response.statusCode = HttpStatus.badGateway;
        await req.response.close();
      } catch (_) {}
    }
  }
}
