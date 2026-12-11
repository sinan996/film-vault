import 'dart:math' as math;

/// 集数分组：每 50 集一组，不足 50 集的剧只有一组（不展示分组 chips）。
/// 分组按集在列表里的位置切（第 1 集起），与集名无关。
class EpisodeGroup {
  /// 组内第一集在集列表里的下标（0-based）。
  final int startIndex;

  /// 组内最后一集的下一个下标（exclusive），即子列表的 end。
  final int endIndex;

  const EpisodeGroup(this.startIndex, this.endIndex);

  /// 展示用：第 1 集起的集号区间，如 "1-50"、"51-100"、"101-120"。
  String get label => '${startIndex + 1}-$endIndex';

  /// 该集（列表下标）是否在本组。
  bool contains(int index) => index >= startIndex && index < endIndex;
}

/// 按 [perGroup] 集一组切分 [count] 集。count<=0 返回空列表。
List<EpisodeGroup> episodeGroups(int count, {int perGroup = 50}) {
  if (count <= 0) return const [];
  final out = <EpisodeGroup>[];
  for (var start = 0; start < count; start += perGroup) {
    out.add(EpisodeGroup(start, math.min(start + perGroup, count)));
  }
  return out;
}

/// [index] 集（列表下标）落在第几组。
int groupIndexForEpisode(List<EpisodeGroup> groups, int index) {
  for (var i = 0; i < groups.length; i++) {
    if (groups[i].contains(index)) return i;
  }
  return 0;
}
