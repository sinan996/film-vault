/// 追剧提醒（v17）：只做应用内提醒，不用系统推送（本应用无推送通道）。
///
/// 流程：只对收藏里“在追”分组的片子拉详情，比对已知集数；
/// 有新集就在首页顶部出横幅、片库“在追”组卡片上打“更新 N 集”角标；
/// 点进详情页后清掉该片提醒。检查入口在首页下拉刷新与进入片库
/// （见 home_tab.dart / library_tab.dart），不在后台跑。
///
/// 更新判定与节流都是纯函数（可单测）；拉详情由调用方
/// （AppStore.checkFollowUpdates）经 SourceEngine 走现有 VodClient，
/// 单片失败静默、单个失败不影响其他，单片超时 10 秒。
library;

import 'dart:async';

import 'models.dart';

/// 同一片 1 小时内不重复拉详情。
const followCheckThrottle = Duration(hours: 1);

/// 单片详情拉取超时。
const followDetailTimeout = Duration(seconds: 10);

/// 一部在追剧的更新记录（只存本机，不进 exportState / WebDAV 同步，
/// 见 store.dart 的 _kFollowRecords）。
class FollowRecord {
  final String siteKey;
  final String id;
  final String name;

  /// 上次检查时已知的集数与最新一集的名字。
  final int lastKnownEpisodeCount;
  final String lastKnownLatestEpisodeName;

  /// 上次检查时间（毫秒时间戳），节流用。
  final int lastCheckedAt;

  /// 是否有未读更新（进详情页后清掉）。
  final bool hasUpdate;

  /// 本次发现的新增集数（hasUpdate 为假时为 0）。
  final int newEpisodeCount;

  const FollowRecord({
    required this.siteKey,
    required this.id,
    required this.name,
    this.lastKnownEpisodeCount = 0,
    this.lastKnownLatestEpisodeName = '',
    this.lastCheckedAt = 0,
    this.hasUpdate = false,
    this.newEpisodeCount = 0,
  });

  FollowRecord copyWith({
    int? lastKnownEpisodeCount,
    String? lastKnownLatestEpisodeName,
    int? lastCheckedAt,
    bool? hasUpdate,
    int? newEpisodeCount,
  }) => FollowRecord(
    siteKey: siteKey,
    id: id,
    name: name,
    lastKnownEpisodeCount:
        lastKnownEpisodeCount ?? this.lastKnownEpisodeCount,
    lastKnownLatestEpisodeName:
        lastKnownLatestEpisodeName ?? this.lastKnownLatestEpisodeName,
    lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
    hasUpdate: hasUpdate ?? this.hasUpdate,
    newEpisodeCount: newEpisodeCount ?? this.newEpisodeCount,
  );

  Map<String, dynamic> toJson() => {
    'siteKey': siteKey,
    'id': id,
    'name': name,
    'lastKnownEpisodeCount': lastKnownEpisodeCount,
    'lastKnownLatestEpisodeName': lastKnownLatestEpisodeName,
    'lastCheckedAt': lastCheckedAt,
    'hasUpdate': hasUpdate,
    'newEpisodeCount': newEpisodeCount,
  };

  factory FollowRecord.fromJson(Map<String, dynamic> j) => FollowRecord(
    siteKey: (j['siteKey'] ?? '').toString(),
    id: (j['id'] ?? '').toString(),
    name: (j['name'] ?? '').toString(),
    lastKnownEpisodeCount:
        int.tryParse((j['lastKnownEpisodeCount'] ?? '0').toString()) ?? 0,
    lastKnownLatestEpisodeName:
        (j['lastKnownLatestEpisodeName'] ?? '').toString(),
    lastCheckedAt: int.tryParse((j['lastCheckedAt'] ?? '0').toString()) ?? 0,
    hasUpdate: j['hasUpdate'] == true,
    newEpisodeCount:
        int.tryParse((j['newEpisodeCount'] ?? '0').toString()) ?? 0,
  );
}

/// 详情里集数最多的那条线路的集数与最新一集名。
/// 各线路是同一剧的不同镜像，取最长的一条，不累加。
({int count, String latestName}) latestEpisodeInfo(VodDetail? detail) {
  if (detail == null) return (count: 0, latestName: '');
  var bestCount = 0;
  var bestName = '';
  for (final src in detail.sources) {
    if (src.episodes.length > bestCount) {
      bestCount = src.episodes.length;
      bestName = src.episodes.isEmpty ? '' : src.episodes.last.name;
    }
  }
  return (count: bestCount, latestName: bestName);
}

/// 纯函数：拿旧记录 + 最新集数算新记录。
/// [finished] 为真（历史里已看到最后一集）时不提醒，只更新已知集数。
/// 首次检查（[old] 为空）只建基线，不报更新——没有旧集数可比，
/// 第一次就报“更新 N 集”是假提醒。
/// [nowMs] 注入时钟，方便测试。
FollowRecord checkUpdate(
  VodItem item,
  FollowRecord? old, {
  required int latestEpisodeCount,
  required String latestEpisodeName,
  required bool finished,
  required int nowMs,
}) {
  if (old == null) {
    return FollowRecord(
      siteKey: item.siteKey,
      id: item.id,
      name: item.name,
      lastKnownEpisodeCount: latestEpisodeCount,
      lastKnownLatestEpisodeName: latestEpisodeName,
      lastCheckedAt: nowMs,
    );
  }
  final grew = latestEpisodeCount > old.lastKnownEpisodeCount;
  // 提醒只由两件事清掉：进详情页（clearFollowUpdate）或已看完。
  // 没长新集但上一波提醒还没看：保留提醒与新增数，别让一次
  // 空检查把未读提醒吞掉。
  final hasUpdate = (grew && !finished) || (old.hasUpdate && !finished);
  final newCount = grew && !finished
      ? (old.hasUpdate
            ? old.newEpisodeCount +
                  (latestEpisodeCount - old.lastKnownEpisodeCount)
            : latestEpisodeCount - old.lastKnownEpisodeCount)
      : (old.hasUpdate && !finished ? old.newEpisodeCount : 0);
  return old.copyWith(
    lastKnownEpisodeCount: latestEpisodeCount,
    lastKnownLatestEpisodeName: latestEpisodeName,
    lastCheckedAt: nowMs,
    hasUpdate: hasUpdate,
    newEpisodeCount: newCount,
  );
}

/// 该片现在要不要拉详情：没记录要拉；1 小时内查过的不重复拉。
bool shouldCheck(FollowRecord? record, int nowMs) {
  if (record == null) return true;
  return nowMs - record.lastCheckedAt >= followCheckThrottle.inMilliseconds;
}

/// 对“在追”分组的收藏逐个拉详情、算更新，返回全量新记录表。
/// 单片失败（拉不到/超时/抛错）静默：保留旧记录，不影响其他片；
/// 失败不更新 lastCheckedAt，下次进入片库/下拉刷新会再试。
/// [fetchDetail] 由调用方提供（经 SourceEngine 走现有 VodClient）。
Future<List<FollowRecord>> checkWatchingUpdates({
  required List<VodItem> watching,
  required List<FollowRecord> existing,
  required List<HistoryEntry> history,
  required Future<VodDetail?> Function(VodItem item) fetchDetail,
  required int nowMs,
}) async {
  final byKey = <String, FollowRecord>{
    for (final r in existing) '${r.siteKey}/${r.id}': r,
  };
  final out = <FollowRecord>[];
  for (final item in watching) {
    final key = '${item.siteKey}/${item.id}';
    final old = byKey[key];
    if (!shouldCheck(old, nowMs)) {
      if (old != null) out.add(old);
      continue;
    }
    VodDetail? detail;
    try {
      detail = await fetchDetail(item).timeout(followDetailTimeout);
    } catch (_) {
      detail = null;
    }
    if (detail == null) {
      // 拉失败：旧记录原样保留（也没建基线），不阻塞后面的片。
      if (old != null) out.add(old);
      continue;
    }
    final info = latestEpisodeInfo(detail);
    // 已看完：历史里进度到最后一集（≥95%），或看到的那集就是最新一集。
    var finished = false;
    for (final h in history) {
      if (h.item.siteKey == item.siteKey && h.item.id == item.id) {
        finished =
            h.isFinished ||
            (info.latestName.isNotEmpty &&
                h.episodeName == info.latestName);
        break;
      }
    }
    out.add(
      checkUpdate(
        item,
        old,
        latestEpisodeCount: info.count,
        latestEpisodeName: info.latestName,
        finished: finished,
        nowMs: nowMs,
      ),
    );
  }
  return out;
}
