/// DLNA 投屏的平台分发：原生平台（dart:io 可用）走 SSDP 发现 + SOAP 控制；
/// Web 端无 UDP 组播能力，用 stub（发现恒为空、投屏抛 UnsupportedError）。
library;

export 'dlna_stub.dart' if (dart.library.io) 'dlna_io.dart';
