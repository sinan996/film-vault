/// 本地 m3u8 清洗代理的平台分发：
/// 原生平台（dart:io 可用）走 m3u8_proxy_io.dart 的回环代理实现；
/// Web 端无 dart:io，用 stub —— start() 抛 UnsupportedError，
/// 播放页会捕获并降级直连（Web 端去广告靠域名黑名单层，二期服务端代理补齐）。
library;

export 'm3u8_proxy_stub.dart' if (dart.library.io) 'm3u8_proxy_io.dart';
