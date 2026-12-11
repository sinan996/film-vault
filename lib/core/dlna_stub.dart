/// Web 端占位：与 dlna_io.dart 同 API。
///
/// Web 无 UDP 组播能力：发现恒为空、投屏与遥控一律抛 UnsupportedError。
library;

import 'dlna_soap.dart';

export 'dlna_soap.dart' show DlnaDevice, DlnaPosition;

class DlnaCaster {
  Future<List<DlnaDevice>> discover(
      {Duration timeout = const Duration(seconds: 3)}) async {
    return const [];
  }

  Future<void> cast(DlnaDevice device, String mediaUrl, {String title = ''}) {
    throw UnsupportedError('DLNA 投屏仅支持原生平台');
  }

  Future<void> stop(DlnaDevice device) {
    throw UnsupportedError('DLNA 投屏仅支持原生平台');
  }

  Future<void> pause(DlnaDevice device) {
    throw UnsupportedError('DLNA 投屏仅支持原生平台');
  }

  Future<void> resume(DlnaDevice device) {
    throw UnsupportedError('DLNA 投屏仅支持原生平台');
  }

  Future<void> seek(DlnaDevice device, int seconds) {
    throw UnsupportedError('DLNA 投屏仅支持原生平台');
  }

  Future<void> setVolume(DlnaDevice device, int level) {
    throw UnsupportedError('DLNA 投屏仅支持原生平台');
  }

  Future<int?> getVolume(DlnaDevice device) {
    throw UnsupportedError('DLNA 投屏仅支持原生平台');
  }

  Future<DlnaPosition?> getPosition(DlnaDevice device) {
    throw UnsupportedError('DLNA 投屏仅支持原生平台');
  }
}
