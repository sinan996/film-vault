/// 崩溃恢复（v16 稳定性）：播一半闪退 / 被杀掉后重进应用，
/// 直接回上次在播的详情页（带断点续播），而不是首页。
/// 复用现有断点数据（AppStore.history），不另存一份。
library;

import 'models.dart';
import 'source_engine.dart';
import 'store.dart';

/// 恢复前核实的结果。
enum CrashRecoveryVerdict {
  /// 片子与线路都在，可以恢复。
  ok,

  /// 片子不在了（站点已删 / 详情拉不到 / 没有一条有集数的线路），
  /// 不要恢复，应回首页并给可读提示。
  itemGone,
}

class CrashRecovery {
  /// 一条历史可续播吗：有进度、没看完、片子定位信息完整。
  /// isFinished（进度 ≥95%）算看完，不恢复。
  static bool entryResumable(HistoryEntry e) =>
      e.item.siteKey.isNotEmpty &&
      e.item.id.isNotEmpty &&
      e.positionMs > 0 &&
      !e.isFinished;

  /// 启动时恢复候选：两个条件缺一不可——
  /// 1. 上次是非正常退出（dirtyExit）：播放页进页时立脏标记，
  ///    正常退出（pop 走 dispose）时清掉；闪退 / 被杀不会走
  ///    dispose，标记留下来。
  /// 2. 有未播完断点：最新一条历史可续播。
  /// 正常播完退出：标记已清（且记录 isFinished），不恢复。
  /// 正常中途退出：标记已清，不自动跳回（首页“继续观看”仍可一键续播）。
  /// 只看最新一条：播完一部又看另一部时，旧断点不是本次会话的。
  static HistoryEntry? decide({
    required bool dirtyExit,
    required List<HistoryEntry> history,
  }) {
    if (!dirtyExit || history.isEmpty) return null;
    final latest = history.first;
    return entryResumable(latest) ? latest : null;
  }

  /// 恢复前核实：站点还在、详情能拉到、至少有一条有集数的线路。
  /// 录下的源名不在了、但别的源有集数也算可恢复（详情页会回落首源）。
  /// 拉详情抛错按“不在了”处理：别卡在恢复页。
  static Future<CrashRecoveryVerdict> verify({
    required AppStore store,
    required HistoryEntry entry,
    SourceEngine Function(List<SiteConfig> sites)? engineBuilder,
  }) async {
    if (store.siteByKey(entry.item.siteKey) == null) {
      return CrashRecoveryVerdict.itemGone;
    }
    try {
      final engine = engineBuilder != null
          ? engineBuilder(store.allSites)
          : SourceEngine(store.allSites);
      final client = engine.clientFor(entry.item.siteKey);
      final detail = client == null
          ? null
          : await client.detail(entry.item.id);
      if (detail == null) return CrashRecoveryVerdict.itemGone;
      final hasEpisodes = detail.sources.any((s) => s.episodes.isNotEmpty);
      return hasEpisodes
          ? CrashRecoveryVerdict.ok
          : CrashRecoveryVerdict.itemGone;
    } catch (_) {
      return CrashRecoveryVerdict.itemGone;
    }
  }
}

/// 启动恢复编排（供 AppShell 调）：decide → 消费脏标记 → verify →
/// 可恢复调 onRecover（调用方推详情页），不在了调 onGone（调用方给提示）。
/// 编排本身不碰 Navigator / ScaffoldMessenger，所以不用 widget 就能测；
/// 推页与提示的接线只剩 AppShell 里几行，走 Web 实测验。
class CrashRecoveryFlow {
  static Future<void> run({
    required AppStore store,
    SourceEngine Function(List<SiteConfig> sites)? engineBuilder,
    required Future<void> Function(HistoryEntry entry) onRecover,
    required void Function(HistoryEntry entry) onGone,
  }) async {
    final entry = CrashRecovery.decide(
      dirtyExit: store.playbackDirty,
      history: store.history,
    );
    // 标记只消费一次：无论恢复与否，下次启动不再重复弹回。
    await store.clearPlaybackDirty();
    if (entry == null) return;
    final verdict = await CrashRecovery.verify(
      store: store,
      entry: entry,
      engineBuilder: engineBuilder,
    );
    if (verdict == CrashRecoveryVerdict.ok) {
      await onRecover(entry);
      return;
    }
    onGone(entry);
  }
}
