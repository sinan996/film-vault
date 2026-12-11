/// 画质按网速自动切（v18 G3，第 9 项；v19 只改降档一侧）纯逻辑：
///
/// 测量方式（实测带宽，非估算）：播放页每隔一段时间对当前档位的
/// 媒体播单取一个分片，用 HTTP Range 只拉前 256KB 并计时，
/// 得到本次实测带宽；[BandwidthEstimator] 对最近若干次采样取中位数
/// 平滑抖动。探针只拉 256KB、间隔 ≥ 15 秒，额外流量可忽略；
/// 探针失败（超时/非 200/206）时本次不采样，不触发切档。
/// v19 另加卡顿触发：播放页监听到缓冲停滞时立即探针一次，
/// 不等下一个 15 秒周期（见 player_page 的 buffering 监听）。
///
/// 决策规则（[pickAutoVariant] / [AutoQualityController]）：
/// - 开关关、单档源、无实测值 → 不切；
/// - 降档：实测 < 当前档带宽 × 0.8 → 切到带宽 ≤ 实测 × 0.9 的最高档
///   （弱网降档不断播：切档复用播放页 _switchQuality，不断点续播）；
/// - 升档：实测 > 当前档带宽 × 1.5 → 切到带宽 ≤ 实测 × 0.8 的最高档；
/// - 分级确认（v19）：降档分两档——实测 < 当前档 × 0.5 为严重，
///   1 次确认即降；实测在 0.5–0.8 倍之间仍需同一决策连续出现 2 次
///   才执行；升档仍需 2 次。切档后 20 秒内不再评估，避免横跳；
/// - 手动保护（v19）：用户手动切到具体档位后 60 秒内不再自动降档，
///   尊重手动选择；严重降档除外（手动档位确实撑不住时仍降），
///   手动切回“自动”则立即解除保护。
/// - 带宽未知的档位（主列表没写 BANDWIDTH）不参与升档目标选择，
///   只在降档且它是更低档时可作为目标（按分辨率排，见 HlsVariant 排序）。
library;

import 'package:http/http.dart' as http;

import 'm3u8_quality.dart';

/// 探针单次拉取字节数：256KB，够测出 Mbps 级带宽又不浪费流量。
const kAutoQualityProbeBytes = 256 * 1024;

/// 两次带宽探针之间的最短间隔（秒）。
const kAutoQualityProbeIntervalSec = 15;

/// 切档后的冷静期（秒）：期间不评估，避免档位边界横跳。
const kAutoQualityCooldownSec = 20;

/// 同一决策连续出现几次才执行（迟滞）。
const kAutoQualityConfirmCount = 2;

/// 手动切档保护期（秒，v19）：用户手动切到具体档位后，60 秒内不再
/// 自动降档（严重降档除外）。
const kAutoQualityManualProtectSec = 60;

/// 严重降档阈值（v19）：实测 < 当前档带宽 × 0.5 时为严重，1 次确认
/// 即降，且可突破手动切档保护期。
const kAutoQualitySevereRatio = 0.5;

/// 实测带宽估计器：保留最近 [window] 次采样，取中位数抗抖动。
/// 采样不足时返回已有的中位数；无采样返回 null（不触发切档）。
class BandwidthEstimator {
  final int window;
  final _samples = <int>[];

  BandwidthEstimator({this.window = 5});

  void addSample(int bps) {
    if (bps <= 0) return;
    _samples.add(bps);
    if (_samples.length > window) _samples.removeAt(0);
  }

  int? get estimatedBps {
    if (_samples.isEmpty) return null;
    final sorted = [..._samples]..sort();
    return sorted[sorted.length ~/ 2];
  }

  int get sampleCount => _samples.length;

  void reset() => _samples.clear();
}

/// 探针：对 [segmentUrl] 用 Range 拉前 [maxBytes] 字节并计时，
/// 返回实测带宽（bps）；失败/超时/非 200·206 返回 null。
/// [now] 可注入（测试用），默认 DateTime.now。
Future<int?> probeBandwidth(
  String segmentUrl, {
  http.Client? client,
  int maxBytes = kAutoQualityProbeBytes,
  Duration timeout = const Duration(seconds: 10),
  DateTime Function()? now,
}) async {
  final httpClient = client ?? http.Client();
  final owned = client == null;
  final clock = now ?? DateTime.now;
  try {
    final start = clock();
    final request = http.Request('GET', Uri.parse(segmentUrl));
    request.headers['Range'] = 'bytes=0-${maxBytes - 1}';
    final streamed = await httpClient
        .send(request)
        .timeout(timeout);
    if (streamed.statusCode != 200 && streamed.statusCode != 206) {
      return null;
    }
    var bytes = 0;
    await for (final chunk in streamed.stream) {
      bytes += chunk.length;
      if (bytes >= maxBytes) break;
    }
    final elapsedMs = clock().difference(start).inMilliseconds;
    if (bytes <= 0 || elapsedMs <= 0) return null;
    return (bytes * 8 * 1000 / elapsedMs).round();
  } catch (_) {
    return null;
  } finally {
    if (owned) httpClient.close();
  }
}

/// 从媒体播单文本里取分片地址（非 # 行），按播单地址解析成绝对地址。
/// 返回中间位置的分片（贴近当前播放点附近，探针代表性更好）；
/// 没有分片行返回 null。
String? pickProbeSegmentUrl(String mediaPlaylistBody, String baseUrl) {
  final segments = <String>[];
  for (final raw in mediaPlaylistBody.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    segments.add(Uri.parse(baseUrl).resolve(line).toString());
  }
  if (segments.isEmpty) return null;
  return segments[segments.length ~/ 2];
}

/// 自动切档决策（单次，无状态）：返回应切到的目标档位，null = 不切。
/// [variants] 须按 HlsVariant 既定顺序（分辨率/带宽从高到低）；
/// [current] 为当前在播档位（null = 自动档/未知，按最高档的带宽算，
/// 目标只会往下降，不会误升）。
/// [measuredBps] 为实测带宽（bps），null 时不切。
HlsVariant? pickAutoVariant({
  required List<HlsVariant> variants,
  required int? measuredBps,
  required HlsVariant? current,
}) {
  if (variants.length < 2) return null;
  final measured = measuredBps;
  if (measured == null || measured <= 0) return null;
  final currentBandwidth = current?.bandwidth;
  // 当前档带宽未知：只按“实测能否撑住最高档”判断——撑不住就降到
  // 带宽 ≤ 实测 × 0.9 的最高档；撑得住就不动（不猜升档）。
  if (currentBandwidth == null || currentBandwidth <= 0) {
    final top = variants.first;
    if (top.bandwidth != null && measured < top.bandwidth! * 0.8) {
      return _highestFitting(variants, (measured * 0.9).round());
    }
    return null;
  }
  // 降档：实测 < 当前档 × 0.8，只考虑比当前档低的档位。
  if (measured < currentBandwidth * 0.8) {
    final target = _highestFitting(
      variants,
      (measured * 0.9).round(),
      exclude: current,
      belowBps: currentBandwidth,
    );
    if (target != null && target != current) return target;
    return null;
  }
  // 升档：实测 > 当前档 × 1.5，只考虑比当前档高的档位。
  if (measured > currentBandwidth * 1.5) {
    final target = _highestFitting(
      variants,
      (measured * 0.8).round(),
      exclude: current,
      aboveBps: currentBandwidth,
    );
    if (target != null && target != current) return target;
  }
  return null;
}

/// 在 [variants]（已按高到低排好）里找带宽 ≤ [capBps] 的最高档；
/// 带宽未知的档位不参与选择。[aboveBps] 非空时只考虑带宽高于它的
/// 档位（升档用），[belowBps] 非空时只考虑低于它的档位（降档用）。
/// 找不到返回 null（例如连最低档都撑不住时留在当前档不断播）。
HlsVariant? _highestFitting(
  List<HlsVariant> variants,
  int capBps, {
  HlsVariant? exclude,
  int? aboveBps,
  int? belowBps,
}) {
  HlsVariant? best;
  for (final v in variants) {
    if (v == exclude) continue;
    final bw = v.bandwidth;
    if (bw == null || bw <= 0) continue;
    if (aboveBps != null && bw <= aboveBps) continue;
    if (belowBps != null && bw >= belowBps) continue;
    if (bw <= capBps) {
      best ??= v; // 列表已按高到低排，第一个命中的就是最高的。
    }
  }
  return best;
}

/// 自动切档控制器（带迟滞 + 冷静期 + 手动保护，供播放页持有）：
/// - 降档/升档各有开关：[downgradeEnabled]（v19 默认开）、
///   [upgradeEnabled]（v19 默认关）；方向关时该方向一律不切；
/// - 分级确认：严重降档 1 次即降，一般降档与升档同一目标连续出现
///   [kAutoQualityConfirmCount] 次才返回目标；
/// - 切档后调用 [noteSwitched]，[kAutoQualityCooldownSec] 秒内不评估；
/// - 手动切档后调用 [noteManualSwitch]，60 秒内不再自动降档
///   （严重降档除外）；手动切回自动档调 [clearManualProtection]。
class AutoQualityController {
  /// 网速慢自动降档开关（v19：默认开）。
  bool downgradeEnabled;

  /// 网速好自动升档开关（v19：默认关，升档仍需用户手动开）。
  bool upgradeEnabled;

  DateTime _lastSwitchAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastManualSwitchAt = DateTime.fromMillisecondsSinceEpoch(0);
  HlsVariant? _pendingTarget;
  int _pendingCount = 0;

  AutoQualityController({
    this.downgradeEnabled = true,
    this.upgradeEnabled = false,
    bool? enabled,
  }) {
    if (enabled != null) {
      // 旧版单开关兼容：enabled 同时控制升降（v18 测试沿用此口径）。
      downgradeEnabled = enabled;
      upgradeEnabled = enabled;
    }
  }

  /// 旧版统一开关：读 = 任一方向开；写 = 同时改两个方向。
  bool get enabled => downgradeEnabled || upgradeEnabled;
  set enabled(bool value) {
    downgradeEnabled = value;
    upgradeEnabled = value;
  }

  /// 评估一次：返回应切到的目标档位，null = 本次不切。
  /// [now] 可注入（测试用），默认 DateTime.now。
  HlsVariant? evaluate({
    required List<HlsVariant> variants,
    required int? measuredBps,
    required HlsVariant? current,
    DateTime? now,
  }) {
    final at = now ?? DateTime.now();
    if (at.difference(_lastSwitchAt).inSeconds < kAutoQualityCooldownSec) {
      return null;
    }
    final target = pickAutoVariant(
      variants: variants,
      measuredBps: measuredBps,
      current: current,
    );
    if (target == null) {
      _pendingTarget = null;
      _pendingCount = 0;
      return null;
    }
    final isDown = _isDowngrade(
      target: target,
      current: current,
      variants: variants,
    );
    if (isDown && !downgradeEnabled) {
      _pendingTarget = null;
      _pendingCount = 0;
      return null;
    }
    if (!isDown && !upgradeEnabled) {
      _pendingTarget = null;
      _pendingCount = 0;
      return null;
    }
    final severe = isDown &&
        _isSevere(
          measuredBps: measuredBps,
          current: current,
          variants: variants,
        );
    // 手动切档保护：60 秒内不自动降档，严重降档除外。
    if (isDown &&
        !severe &&
        at.difference(_lastManualSwitchAt).inSeconds <
            kAutoQualityManualProtectSec) {
      return null;
    }
    // 分级确认：严重降档 1 次即降，其余仍需连续 2 次。
    final required =
        severe ? 1 : kAutoQualityConfirmCount;
    if (_pendingTarget == target) {
      _pendingCount++;
    } else {
      _pendingTarget = target;
      _pendingCount = 1;
    }
    if (_pendingCount >= required) {
      _pendingTarget = null;
      _pendingCount = 0;
      return target;
    }
    return null;
  }

  /// 目标档位是否比当前档低（当前档带宽未知时 pick 只会往下降，
  /// 一律按降档算）。
  bool _isDowngrade({
    required HlsVariant target,
    required HlsVariant? current,
    required List<HlsVariant> variants,
  }) {
    final currentBw = current?.bandwidth;
    if (currentBw == null || currentBw <= 0) return true;
    final targetBw = target.bandwidth;
    if (targetBw == null || targetBw <= 0) return true;
    return targetBw < currentBw;
  }

  /// 是否严重降档：实测 < 当前档带宽 × 0.5；当前档带宽未知时按
  /// 最高档带宽算。
  bool _isSevere({
    required int? measuredBps,
    required HlsVariant? current,
    required List<HlsVariant> variants,
  }) {
    final measured = measuredBps;
    if (measured == null || measured <= 0) return false;
    final ref = current?.bandwidth;
    if (ref != null && ref > 0) {
      return measured < ref * kAutoQualitySevereRatio;
    }
    final top = variants.isNotEmpty ? variants.first.bandwidth : null;
    if (top != null && top > 0) {
      return measured < top * kAutoQualitySevereRatio;
    }
    return false;
  }

  /// 用户手动切到具体档位：进 60 秒保护期，清掉待确认的决策。
  void noteManualSwitch({DateTime? now}) {
    _lastManualSwitchAt = now ?? DateTime.now();
    _pendingTarget = null;
    _pendingCount = 0;
  }

  /// 用户手动切回“自动”档：立即解除手动保护。
  void clearManualProtection() {
    _lastManualSwitchAt = DateTime.fromMillisecondsSinceEpoch(0);
    _pendingTarget = null;
    _pendingCount = 0;
  }

  /// 切档已执行：进冷静期，清掉待确认的决策。
  void noteSwitched({DateTime? now}) {
    _lastSwitchAt = now ?? DateTime.now();
    _pendingTarget = null;
    _pendingCount = 0;
  }

  void reset() {
    _pendingTarget = null;
    _pendingCount = 0;
    _lastSwitchAt = DateTime.fromMillisecondsSinceEpoch(0);
    _lastManualSwitchAt = DateTime.fromMillisecondsSinceEpoch(0);
  }
}
