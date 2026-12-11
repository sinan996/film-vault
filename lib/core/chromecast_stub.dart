/// Web 端占位：与 chromecast_io.dart 同 API。
///
/// Web 无 mDNS 发现能力（bonsoir / Cast socket 都要 dart:io）：发现恒
/// 为空、投屏抛 UnsupportedError；播放页据此只列 DLNA 设备。
library;

import 'chromecast_common.dart';

ChromecastBackend createChromecastBackend() => _WebChromecastBackend();

class _WebChromecastBackend implements ChromecastBackend {
  @override
  Future<List<ChromecastDevice>> discover({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    return const [];
  }

  @override
  Future<CastSessionHandle> connect(ChromecastDevice device) {
    throw UnsupportedError('Chromecast 投屏仅支持原生平台');
  }
}
