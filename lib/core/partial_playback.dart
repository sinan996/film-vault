/// 边下边播（v18 G3，第 7 项）纯逻辑：
///
/// 做法：
/// - HLS：下载器把媒体播单原文存为 `media_playlist`，分片按顺序下；
///   [buildPartialPlaylist] 只保留已下载分片（及对应的 #EXTINF 行）
///   重写一份本地播单 `playlist_partial`（特意不带 .m3u8 后缀，
///   与正式播单一理：绕过播放页的去广告代理），播放器直接播它；
///   已下载时长 = 从头起连续已下分片的 #EXTINF 之和（[downloadedDuration]）。
/// - mp4：直接播下载中的 video.mp4 文件本身（moov 在文件头时能播，
///   moov 在文件尾的片子播不起来——这是 mp4 封装的限制，见
///   download_cache.dart 的 partialPlayUrl 注释；HLS 不受此限）。
///
/// 播放页的护栏（状态机，本文件下半部分）：
/// - 播到已下末端前 1 秒且下载还在跑 → 暂停并提示“还在下载，请稍等”，
///   不闪退、不进错误态；
/// - 已下时长超过当前位置 5 秒以上、或下载完成 → 自动续播；
/// - 快进/seek 超出已下末端时钳制到已下末端。
library;

/// 局部播单构建结果。
class PartialPlaylist {
  /// 重写后的播单文本（只含已下载分片）。
  final String text;

  /// 已下载时长（从头起连续已下分片的 #EXTINF 之和）。
  final Duration downloadedDuration;

  /// 已下载分片数。
  final int downloadedCount;

  /// 分片总数。
  final int totalCount;

  const PartialPlaylist({
    required this.text,
    required this.downloadedDuration,
    required this.downloadedCount,
    required this.totalCount,
  });
}

/// 从媒体播单原文重建“只含已下载分片”的局部播单。
/// [downloadedFiles] 为已下载分片的本地文件名集合（与播单里的
/// 相对地址按顺序对应：播单第 n 个分片行对应 segments 清单第 n 项）。
/// 规则：#EXTINF 只跟在它对应的分片行后保留；未下分片及其 #EXTINF
/// 一起丢掉；#EXT-X-ENDLIST 不保留（流还没下完）；其余指令行原样保留。
PartialPlaylist buildPartialPlaylist({
  required String mediaPlaylistBody,
  required List<String> segmentFilesInOrder,
  required Set<String> downloadedFiles,
}) {
  final lines = mediaPlaylistBody.split('\n');
  final out = <String>[];
  var downloadedMs = 0;
  var downloadedCount = 0;
  var totalCount = 0;
  String? pendingExtInf;
  double? pendingDurationSec;
  var segIndex = 0;

  double? extInfDuration(String line) {
    // #EXTINF:<秒数>[,<标题>]
    if (!line.startsWith('#EXTINF:')) return null;
    final rest = line.substring('#EXTINF:'.length);
    final numPart = rest.split(',').first.trim();
    return double.tryParse(numPart);
  }

  for (final raw in lines) {
    final line = raw.trimRight();
    final trimmed = line.trim();
    if (trimmed.startsWith('#EXT-X-ENDLIST')) {
      // 流还没下完：不写结束标记，播放器按未完结播单处理。
      pendingExtInf = null;
      pendingDurationSec = null;
      continue;
    }
    final dur = extInfDuration(trimmed);
    if (dur != null) {
      pendingExtInf = line;
      pendingDurationSec = dur;
      continue;
    }
    if (trimmed.isEmpty || trimmed.startsWith('#')) {
      out.add(line);
      continue;
    }
    // 分片行。
    totalCount++;
    final file = segIndex < segmentFilesInOrder.length
        ? segmentFilesInOrder[segIndex]
        : trimmed;
    segIndex++;
    if (!downloadedFiles.contains(file)) {
      // 未下分片：连同它前面的 #EXTINF 一起丢掉。
      pendingExtInf = null;
      pendingDurationSec = null;
      continue;
    }
    if (pendingExtInf != null) out.add(pendingExtInf);
    out.add(file);
    downloadedCount++;
    if (pendingDurationSec != null) {
      // 只算从头连续已下的时长：中间断了后面即使有也不算
      // （调用方按顺序下，分片天然是前缀；这里按“连续”口径兜底）。
      if (downloadedCount == totalCount) {
        downloadedMs += (pendingDurationSec * 1000).round();
      }
    }
    pendingExtInf = null;
    pendingDurationSec = null;
  }
  return PartialPlaylist(
    text: out.join('\n'),
    downloadedDuration: Duration(milliseconds: downloadedMs),
    downloadedCount: downloadedCount,
    totalCount: totalCount,
  );
}

/// 是否该在已下末端暂停等下载：下载还在跑、且当前位置已到
/// 已下末端前 1 秒内。已下时长为 0 时不触发（还没法播）。
bool shouldPauseAtDownloadEdge({
  required Duration position,
  required Duration downloadedEnd,
  required bool downloadActive,
}) {
  if (!downloadActive) return false;
  if (downloadedEnd <= Duration.zero) return false;
  return position >= downloadedEnd - const Duration(seconds: 1);
}

/// 是否该在等下载后自动续播：下载已完成，或已下时长已超过
/// 当前位置 [resumeMargin] 以上。默认留 5 秒缓冲，避免刚续播
/// 又立刻撞到末端反复启停。
bool shouldResumeAfterDownload({
  required Duration position,
  required Duration downloadedEnd,
  required bool downloadActive,
  required bool downloadComplete,
  Duration resumeMargin = const Duration(seconds: 5),
}) {
  if (downloadComplete) return true;
  if (!downloadActive) return false;
  return downloadedEnd > position + resumeMargin;
}

/// seek 目标钳制：下载还在跑时不允许越过已下末端；
/// 下载完成/未在边下边播时原样返回。
Duration clampSeekToDownloaded({
  required Duration target,
  required Duration downloadedEnd,
  required bool downloadActive,
}) {
  if (!downloadActive) return target;
  if (downloadedEnd <= Duration.zero) return target;
  return target > downloadedEnd ? downloadedEnd : target;
}

/// 已下载占比（进度条“已下部分”用）：HLS 按分片数，mp4 按字节数；
/// 总量未知时返回 0。
double downloadedFraction({required int done, required int total}) {
  if (total <= 0 || done <= 0) return 0;
  return (done / total).clamp(0.0, 1.0);
}
