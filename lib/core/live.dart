/// 直播：频道列表解析（M3U / TVBox TXT）与 XMLTV 节目单。
library;

import 'package:xml/xml.dart';

import 'adult_filter.dart';

class LiveChannel {
  final String name;
  final String group;
  final String url;
  final String logo;
  final String tvgId;

  const LiveChannel({
    required this.name,
    required this.url,
    this.group = '',
    this.logo = '',
    this.tvgId = '',
  });
}

class LiveListParser {
  /// 自动识别格式：含 #EXTM3U/#EXTINF 按 M3U，否则按 TXT（分组行以 ,#genre# 结尾）。
  static List<LiveChannel> parse(String content) {
    if (content.contains('#EXTINF')) return parseM3u(content);
    return parseTxt(content);
  }

  static List<LiveChannel> parseM3u(String content) {
    final out = <LiveChannel>[];
    String? name, group, logo, tvgId;
    for (final rawLine in content.split('\n')) {
      final line = rawLine.trim();
      if (line.startsWith('#EXTINF')) {
        final comma = line.lastIndexOf(',');
        name = comma >= 0 ? line.substring(comma + 1).trim() : '';
        String attr(String key) {
          final m = RegExp('$key="([^"]*)"').firstMatch(line);
          return m?.group(1) ?? '';
        }

        tvgId = attr('tvg-id');
        logo = attr('tvg-logo');
        group = attr('group-title');
      } else if (line.isNotEmpty && !line.startsWith('#')) {
        if (name != null && name.isNotEmpty) {
          out.add(LiveChannel(
            name: name,
            url: line,
            group: group ?? '',
            logo: logo ?? '',
            tvgId: tvgId ?? '',
          ));
        }
        name = null;
        group = logo = tvgId = null;
      }
    }
    return out;
  }

  static List<LiveChannel> parseTxt(String content) {
    final out = <LiveChannel>[];
    var group = '';
    for (final rawLine in content.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      if (line.endsWith(',#genre#')) {
        group = line.substring(0, line.length - ',#genre#'.length).trim();
        continue;
      }
      final idx = line.indexOf(',');
      if (idx <= 0) continue;
      final name = line.substring(0, idx).trim();
      final url = line.substring(idx + 1).trim();
      if (name.isEmpty || url.isEmpty) continue;
      out.add(LiveChannel(name: name, url: url, group: group));
    }
    return out;
  }
}

class EpgProgram {
  final DateTime start;
  final DateTime stop;
  final String title;
  const EpgProgram(this.start, this.stop, this.title);
}

/// 直播列表的一组频道（一段）：收藏组标题固定为「收藏频道」，
/// 其余段标题为原分组名，无分组的频道组成标题为空的一段。
class LiveChannelSection {
  final String title;
  final List<LiveChannel> channels;
  const LiveChannelSection(this.title, this.channels);
}

/// 直播列表分组：收藏的频道单独成「收藏频道」组置顶，
/// 未收藏的频道按原有分组与顺序排在下面（收藏过的频道不再出现在原分组里）。
/// 没有收藏时不产生收藏组；无分组的频道排在最后一段。
List<LiveChannelSection> groupLiveChannels(
  List<LiveChannel> channels,
  bool Function(LiveChannel) isFavorite,
) {
  final favorites = <LiveChannel>[];
  final groups = <String>[];
  final byGroup = <String, List<LiveChannel>>{};
  final ungrouped = <LiveChannel>[];
  for (final ch in channels) {
    // 成人自动隐藏：频道名/分组名命中即整频道不展示。
    if (isAdultText(ch.name) || isAdultText(ch.group)) continue;
    if (isFavorite(ch)) {
      favorites.add(ch);
      continue;
    }
    if (ch.group.isEmpty) {
      ungrouped.add(ch);
      continue;
    }
    if (!byGroup.containsKey(ch.group)) {
      groups.add(ch.group);
      byGroup[ch.group] = [];
    }
    byGroup[ch.group]!.add(ch);
  }
  final sections = <LiveChannelSection>[];
  if (favorites.isNotEmpty) {
    sections.add(LiveChannelSection('收藏频道', favorites));
  }
  for (final g in groups) {
    sections.add(LiveChannelSection(g, byGroup[g]!));
  }
  if (ungrouped.isNotEmpty) {
    sections.add(LiveChannelSection('', ungrouped));
  }
  return sections;
}

/// 节目单展示行：有当前节目显示「正在播：X」，有下一档显示「下一档：Y」。
/// 只有下一档时只返回下一档；完全没有节目数据返回空列表——
/// 调用方此时只显示频道名，不编节目单、不写占位文案。
List<String> epgDisplayLines(XmltvGuide? guide, String tvgId, [DateTime? at]) {
  if (guide == null || tvgId.isEmpty) return const [];
  final lines = <String>[];
  final now = guide.now(tvgId, at);
  // 成人自动隐藏：节目单标题命中即该行不展示（不写“正在播成人节目”）。
  if (now != null && !isAdultText(now.title)) {
    lines.add('正在播：${now.title}');
  }
  final next = guide.next(tvgId, at);
  if (next != null && !isAdultText(next.title)) {
    lines.add('下一档：${next.title}');
  }
  return lines;
}

/// XMLTV 节目单：按 channel id 索引节目，提供「正在播/下一档」查询。
class XmltvGuide {
  final Map<String, List<EpgProgram>> byChannel;

  const XmltvGuide(this.byChannel);

  static DateTime? _parseTime(String raw) {
    // 形如 20261116120000 +0800
    final m = RegExp(r'^(\d{14})\s*([+-]\d{4})?').firstMatch(raw.trim());
    if (m == null) return null;
    final s = m.group(1)!;
    final base = DateTime.utc(
      int.parse(s.substring(0, 4)),
      int.parse(s.substring(4, 6)),
      int.parse(s.substring(6, 8)),
      int.parse(s.substring(8, 10)),
      int.parse(s.substring(10, 12)),
      int.parse(s.substring(12, 14)),
    );
    final tz = m.group(2);
    if (tz == null) return base.toLocal();
    final sign = tz.startsWith('-') ? -1 : 1;
    final off = Duration(
      hours: int.parse(tz.substring(1, 3)),
      minutes: int.parse(tz.substring(3, 5)),
    );
    return base.subtract(off * sign).toLocal();
  }

  factory XmltvGuide.parse(String xmlText) {
    final doc = XmlDocument.parse(xmlText);
    final map = <String, List<EpgProgram>>{};
    for (final p in doc.findAllElements('programme')) {
      final channel = p.getAttribute('channel') ?? '';
      final start = _parseTime(p.getAttribute('start') ?? '');
      final stop = _parseTime(p.getAttribute('stop') ?? '');
      if (channel.isEmpty || start == null || stop == null) continue;
      final title = p.getElement('title')?.innerText.trim() ?? '';
      map.putIfAbsent(channel, () => []).add(EpgProgram(start, stop, title));
    }
    for (final list in map.values) {
      list.sort((a, b) => a.start.compareTo(b.start));
    }
    return XmltvGuide(map);
  }

  EpgProgram? now(String channelId, [DateTime? at]) {
    final list = byChannel[channelId];
    if (list == null) return null;
    final t = at ?? DateTime.now();
    for (final p in list) {
      if (!t.isBefore(p.start) && t.isBefore(p.stop)) return p;
    }
    return null;
  }

  EpgProgram? next(String channelId, [DateTime? at]) {
    final list = byChannel[channelId];
    if (list == null) return null;
    final t = at ?? DateTime.now();
    for (final p in list) {
      if (p.start.isAfter(t)) return p;
    }
    return null;
  }
}
