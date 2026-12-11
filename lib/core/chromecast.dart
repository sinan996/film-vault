/// Chromecast 投屏的平台分发：原生平台（dart:io 可用）走 package:cast
/// 的 Cast v2 协议；Web 端无 mDNS 发现能力，用 stub（发现恒为空、投屏
/// 抛 UnsupportedError）。分发口径与 dlna.dart 一致。
library;

export 'chromecast_common.dart';
