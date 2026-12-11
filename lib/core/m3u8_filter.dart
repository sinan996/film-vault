/// HLS m3u8 广告清洗（去广告第三层，纯 Dart 实现，可单测）。
///
/// 原理：播放前把播放列表拉下来，逐段判断分片是否为广告，剔除后
/// 重写一份干净的播放列表（相对地址全部转绝对地址），再交给播放器。
/// 识别规则（按可靠性排序）：
///  1. 分片域名命中广告黑名单（配置 ads + 内置表）；
///  2. 分片路径含广告关键词（/ad/、preroll、advert 等）；
///  3. 被 #EXT-X-DISCONTINUITY 圈出的短区块（总时长 <= 阈值），且其
///     分片命名模式或域名与正片主体不一致 —— 贴片广告的典型形态。
/// 强力模式额外启用：与正片命名模式不一致的单段也剔除（可能误删，默认关）。
/// 注意：烧死在正片分片里的水印/口播广告无法通过本方法去除。
library;

import 'adblock.dart';

class M3u8CleanResult {
  final String content;
  final int totalSegments;
  final int removedSegments;

  /// 是否为主列表（含 EXT-X-STREAM-INF）。主列表不清洗、只改写地址。
  final bool isMaster;

  const M3u8CleanResult({
    required this.content,
    required this.totalSegments,
    required this.removedSegments,
    required this.isMaster,
  });
}

class _Segment {
  final double duration;
  final String rawUri;
  final String absUri;
  final List<String> tags; // EXTINF 等属于该段的行（不含 DISCONTINUITY）

  _Segment(this.duration, this.rawUri, this.absUri, this.tags);

  String get host => Uri.tryParse(absUri)?.host ?? '';

  /// 文件名去掉数字后的模式，如 seg_0001.ts -> seg_.ts，用于判断同源同批。
  String get namePattern {
    final path = Uri.tryParse(absUri)?.path ?? absUri;
    final file = path.split('/').last;
    return file.replaceAll(RegExp(r'\d+'), '');
  }

  String get dirPattern {
    final u = Uri.tryParse(absUri);
    if (u == null) return '';
    final parts = u.path.split('/');
    if (parts.length < 2) return u.host;
    return '${u.host}/${parts[parts.length - 2]}';
  }
}

class M3u8Filter {
  final AdBlocker adBlocker;
  final bool strongMode;

  /// DISCONTINUITY 短区块的广告时长阈值（秒）。
  final double adBlockMaxSeconds;

  const M3u8Filter({
    required this.adBlocker,
    this.strongMode = false,
    this.adBlockMaxSeconds = 30,
  });

  static const _adPathKeywords = [
    '/ad/',
    '/ads/',
    '/advert',
    'preroll',
    'midroll',
    'postroll',
    '-ad-',
    '_ad_',
    '/gg/',
    'sponsor',
  ];

  bool _pathLooksLikeAd(String uri) {
    final lower = uri.toLowerCase();
    return _adPathKeywords.any(lower.contains);
  }

  M3u8CleanResult clean(String source, Uri baseUri) {
    final lines = source
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();

    if (lines.any((l) => l.startsWith('#EXT-X-STREAM-INF'))) {
      // 主列表：不做广告判断，只把子列表地址改成绝对地址并保留结构。
      final out = <String>[];
      for (final l in lines) {
        if (l.startsWith('#')) {
          out.add(l);
        } else {
          out.add(baseUri.resolve(l).toString());
        }
      }
      return M3u8CleanResult(
        content: out.join('\n'),
        totalSegments: 0,
        removedSegments: 0,
        isMaster: true,
      );
    }

    // 解析：头部行 + 若干（可选 DISCONTINUITY + EXTINF + URI）段。
    final header = <String>[];
    final blocks = <List<_Segment>>[]; // 以 DISCONTINUITY 切分的区块
    var current = <_Segment>[];
    blocks.add(current);
    var pendingTags = <String>[];
    var pendingDuration = 0.0;
    var sawSegment = false;

    void flush(String uri, List<String> tags, double dur) {
      current.add(_Segment(dur, uri, baseUri.resolve(uri).toString(), tags));
    }

    for (final line in lines) {
      if (line.startsWith('#EXTINF:')) {
        sawSegment = true;
        pendingTags = [line];
        final rest = line.substring('#EXTINF:'.length);
        pendingDuration = double.tryParse(rest.split(',').first.trim()) ?? 0;
      } else if (line == '#EXT-X-DISCONTINUITY') {
        if (current.isNotEmpty) {
          current = <_Segment>[];
          blocks.add(current);
        }
        pendingTags = <String>[];
      } else if (line.startsWith('#')) {
        if (!sawSegment) {
          header.add(line);
        } else if (line.startsWith('#EXT-X-KEY') ||
            line.startsWith('#EXT-X-BYTERANGE')) {
          pendingTags.add(line);
        }
        // 段后的其他标签（ENDLIST 等）在末尾统一补回。
        if (line == '#EXT-X-ENDLIST') header.add(line);
      } else {
        flush(line, pendingTags, pendingDuration);
        pendingTags = <String>[];
        pendingDuration = 0;
      }
    }

    final all = blocks.expand((b) => b).toList();
    if (all.isEmpty) {
      return M3u8CleanResult(
        content: source,
        totalSegments: 0,
        removedSegments: 0,
        isMaster: false,
      );
    }

    // 正片主体：出现最多的域名 + 命名模式。
    final hostCount = <String, int>{};
    final patternCount = <String, int>{};
    for (final s in all) {
      hostCount[s.host] = (hostCount[s.host] ?? 0) + 1;
      patternCount[s.dirPattern] = (patternCount[s.dirPattern] ?? 0) + 1;
    }
    final mainHost =
        hostCount.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
    final mainPattern = patternCount.entries
        .reduce((a, b) => a.value >= b.value ? a : b)
        .key;

    bool isAdByRule(_Segment s) {
      final u = Uri.tryParse(s.absUri);
      if (u != null && adBlocker.isBlocked(u)) return true;
      if (_pathLooksLikeAd(s.absUri)) return true;
      return false;
    }

    final removed = <_Segment>{};
    for (final s in all) {
      if (isAdByRule(s)) removed.add(s);
    }

    // DISCONTINUITY 短区块：总时长短且与正片不是同一批分片 -> 整块剔除。
    for (final block in blocks) {
      if (block.isEmpty || block.length == all.length) continue;
      final dur = block.fold<double>(0, (sum, s) => sum + s.duration);
      final foreign = block.every(
          (s) => s.host != mainHost || s.dirPattern != mainPattern);
      if (dur <= adBlockMaxSeconds && foreign) {
        removed.addAll(block);
      }
    }

    // 强力模式：命名/目录模式与正片不一致的段直接剔除（用户手动开，默认关）。
    if (strongMode) {
      for (final s in all) {
        if (s.dirPattern != mainPattern && s.host == mainHost) {
          removed.add(s);
        }
      }
    }

    final out = <String>[];
    // 头部去掉 ENDLIST 后在结尾补（保持顺序合法）。
    final endlist = header.contains('#EXT-X-ENDLIST');
    out.addAll(header.where((l) => l != '#EXT-X-ENDLIST'));
    var firstBlock = true;
    for (final block in blocks) {
      final kept = block.where((s) => !removed.contains(s)).toList();
      if (kept.isEmpty) continue;
      if (!firstBlock) out.add('#EXT-X-DISCONTINUITY');
      firstBlock = false;
      for (final s in kept) {
        out.addAll(s.tags);
        out.add(s.absUri);
      }
    }
    if (endlist) out.add('#EXT-X-ENDLIST');

    return M3u8CleanResult(
      content: out.join('\n'),
      totalSegments: all.length,
      removedSegments: removed.length,
      isMaster: false,
    );
  }
}
