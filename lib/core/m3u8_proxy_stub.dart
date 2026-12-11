/// Web 端占位实现：与 m3u8_proxy_io.dart 同 API。
/// start() 抛 UnsupportedError，播放页捕获后降级直连播放。
library;

import 'adblock.dart';

class M3u8Proxy {
  AdBlocker adBlocker;
  bool strongMode;

  M3u8Proxy({required this.adBlocker, this.strongMode = false});

  int get port => 0;
  bool get running => false;

  Future<void> start() async {
    throw UnsupportedError('本地 m3u8 代理仅支持原生平台');
  }

  Future<void> stop() async {}

  String proxied(String url) => url;
}
