/// HLS 主列表（master playlist）清晰度档位解析（B 组任务 4）。
///
/// 只做纯解析 + 拉取，不碰播放管线：
/// - [parseMasterPlaylist]：读 `#EXT-X-STREAM-INF` 行的
///   BANDWIDTH / RESOLUTION，取下一行非注释行当档位地址；
///   相对地址按主列表地址解析成绝对地址。
/// - [fetchVariants]：用与播放同一条地址拉主列表（代理开着时就是
///   代理后的地址，见播放页 `_loadQuality`），不是主列表（单档媒体
///   列表）或拉取失败时返回空列表——调用方据此决定不显示清晰度菜单。
/// - 切档不断点由播放页做：记下当前进度、open 新档位地址、seek 回原进度。
library;

import 'package:http/http.dart' as http;

/// 一个清晰度档位。
class HlsVariant {
  /// 档位播放列表的绝对地址（相对地址已按主列表地址解析）。
  final String uri;

  /// 峰值/平均带宽（bps），主列表没写时为 null。
  final int? bandwidth;

  /// 分辨率宽/高（像素），主列表没写时为 null。
  final int? width;
  final int? height;

  const HlsVariant({required this.uri, this.bandwidth, this.width, this.height});

  /// 菜单主标签：优先分辨率，如 `1080p`；无分辨率时用带宽，
  /// 如 `约 2.5 Mbps`；两者都没有时用地址文件名兜底。
  String get label {
    if (height != null) return '${height}p';
    if (bandwidth != null) {
      return '约 ${(bandwidth! / 1000000).toStringAsFixed(1)} Mbps';
    }
    final tail = uri.split('/').last.split('?').first;
    return tail.isEmpty ? '未知清晰度' : tail;
  }

  /// 菜单副标签：分辨率 + 带宽都给，如 `720p · 2.5 Mbps`。
  String get detailLabel {
    if (height != null && bandwidth != null) {
      return '$label · ${(bandwidth! / 1000000).toStringAsFixed(1)} Mbps';
    }
    return label;
  }
}

/// 解析主列表文本。不是主列表（含 `#EXT-X-STREAM-INF` 才算）时返回空列表。
/// [baseUrl] 为主列表地址，用于解析档位相对地址。
List<HlsVariant> parseMasterPlaylist(String body, String baseUrl) {
  final lines = body.split('\n').map((l) => l.trim()).toList();
  final out = <HlsVariant>[];
  final seen = <String>{};
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (!line.startsWith('#EXT-X-STREAM-INF:')) continue;
    final attrs = _parseAttrs(line.substring('#EXT-X-STREAM-INF:'.length));
    // 极少数主列表把地址写在 URI="..." 属性里，先认它。
    var rawUri = attrs['URI'];
    if (rawUri == null) {
      for (var j = i + 1; j < lines.length; j++) {
        final next = lines[j];
        if (next.isEmpty) continue;
        if (next.startsWith('#')) break;
        rawUri = next;
        break;
      }
    }
    if (rawUri == null || rawUri.isEmpty) continue;
    final uri = Uri.parse(baseUrl).resolve(rawUri).toString();
    if (!seen.add(uri)) continue;
    final bandwidth = int.tryParse(attrs['BANDWIDTH'] ?? '');
    int? width;
    int? height;
    final res = attrs['RESOLUTION'];
    if (res != null) {
      final parts = res.split('x');
      if (parts.length == 2) {
        width = int.tryParse(parts[0]);
        height = int.tryParse(parts[1]);
      }
    }
    out.add(HlsVariant(
      uri: uri,
      bandwidth: bandwidth,
      width: width,
      height: height,
    ));
  }
  // 高分辨率在前；同分辨率带宽高的在前。
  out.sort((a, b) {
    final byHeight = (b.height ?? 0).compareTo(a.height ?? 0);
    if (byHeight != 0) return byHeight;
    return (b.bandwidth ?? 0).compareTo(a.bandwidth ?? 0);
  });
  return out;
}

/// 按 `KEY=VALUE` 拆 `#EXT-X-STREAM-INF:` 后的属性串（值上的引号去掉，
/// 逗号只在引号外分隔；CODECS 这类带逗号的引号值不会被拆散）。
Map<String, String> _parseAttrs(String raw) {
  final out = <String, String>{};
  var inQuotes = false;
  final buf = StringBuffer();
  final parts = <String>[];
  for (var i = 0; i < raw.length; i++) {
    final c = raw[i];
    if (c == '"') inQuotes = !inQuotes;
    if (c == ',' && !inQuotes) {
      parts.add(buf.toString());
      buf.clear();
    } else {
      buf.write(c);
    }
  }
  if (buf.isNotEmpty) parts.add(buf.toString());
  for (final part in parts) {
    final eq = part.indexOf('=');
    if (eq < 0) continue;
    final key = part.substring(0, eq).trim();
    var value = part.substring(eq + 1).trim();
    if (value.length >= 2 &&
        value.startsWith('"') &&
        value.endsWith('"')) {
      value = value.substring(1, value.length - 1);
    }
    out[key] = value;
  }
  return out;
}

/// 拉取主列表并解析档位。失败、非 200、非主列表时一律返回空列表
/// （调用方不显示清晰度菜单），不抛错。
Future<List<HlsVariant>> fetchVariants(
  String playlistUrl, {
  http.Client? client,
}) async {
  final httpClient = client ?? http.Client();
  final owned = client == null;
  try {
    final resp = await httpClient.get(Uri.parse(playlistUrl), headers: const {
      'User-Agent':
          'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36',
    }).timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) return const [];
    final body = resp.body;
    if (!body.contains('#EXTM3U')) return const [];
    if (!body.contains('#EXT-X-STREAM-INF')) return const [];
    return parseMasterPlaylist(body, playlistUrl);
  } catch (_) {
    return const [];
  } finally {
    if (owned) httpClient.close();
  }
}
