/// 省流量/低端机模式（v18 G5-15）：设置页一个总开关（默认关），开后：
/// - 启动提速：首页不预拉非首屏数据（home_tab._ensureRows 跳过）、
///   海报解码降质（cacheWidth 320，见 poster_card；只降解码尺寸，
///   不减少下载字节，省流量主要靠停预拉 + 下面的 Wi-Fi 门）；
/// - 图片缓存上限可调（默认 200MB）：直接落在 Flutter 的 imageCache 上
///   （maximumSizeBytes，超了由 imageCache 按 LRU 自动清最旧的；
///   CacheEvictor 是同一策略的可单测模型）+ 一键清理缓存按钮；
/// - 只在 Wi-Fi 下预加载：沿用 v17 预加载逻辑（shouldPrefetch），再加
///   网络类型判断——移动网络/未知网络下不预加载、不自动切高清；
///   关后恢复原行为（预加载与自动切档不再看网络类型）。
///
/// 网络类型判断（v19）：优先用 connectivity_plus（已接，见 pubspec，
/// [probeNetworkKindAccurate]）直接问系统当前联网方式；插件不可用
/// （如测试环境缺 MethodChannel、个别平台未注册）时回落到
/// [probeNetworkKind] 的网卡名启发式判断（wlan/wifi → Wi-Fi，
/// rmnet/wwan/pdp → 移动，eth/en → 有线按不限量计；Web / 拿不到时为未知）。
/// 未知网络在省流量模式下按“不预加载”处理（fail closed，宁可少预拉，
/// 不在移动网络下偷跑流量）。
library;

import 'dart:io' show NetworkInterface;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/painting.dart';

import 'playback_settings.dart';

enum NetworkKind { wifi, mobile, ethernet, unknown }

extension NetworkKindX on NetworkKind {
  /// 是否不限量（Wi-Fi / 有线）：省流量模式下只有这类网络才预加载/自动切高清。
  bool get isUnmetered => this == NetworkKind.wifi || this == NetworkKind.ethernet;
}

/// 省流量模式下的海报降质开关：store.setDataSaver 同步改写，
/// poster_card 的 Image.network 按它取 cacheWidth。
bool saverLowResPosters = false;

/// 图片缓存默认上限（MB），设置页可调（100 / 200 / 500）。
const int defaultImageCacheLimitMb = 200;

/// 把上限落到 Flutter 图片缓存（超了自动按 LRU 清最旧的）。
void applyImageCacheLimitMb(int mb) {
  PaintingBinding.instance.imageCache.maximumSizeBytes =
      mb * 1024 * 1024;
}

/// 当前图片缓存占用（字节），设置页展示用。
int currentImageCacheBytes() =>
    PaintingBinding.instance.imageCache.currentSizeBytes;

/// 一键清理图片缓存（内存 + 活图）。
Future<void> clearFlutterImageCache() async {
  PaintingBinding.instance.imageCache.clear();
  PaintingBinding.instance.imageCache.clearLiveImages();
}

/// 预加载门：先过 v17 的时机判断（shouldPrefetch），再过网络门。
/// 省流量关 → 原行为（只看时机）；省流量开 → 仅不限量网络才预拉。
bool shouldPrefetchNow({
  required bool saverOn,
  required NetworkKind network,
  required Duration position,
  required Duration duration,
  required bool nextUrlKnown,
}) {
  if (!shouldPrefetch(
    position: position,
    duration: duration,
    nextUrlKnown: nextUrlKnown,
  )) {
    return false;
  }
  if (!saverOn) return true;
  return network.isUnmetered;
}

/// 自动切高清门：省流量关 → 原行为（按偏好自动切档）；
/// 省流量开 → 仅不限量网络才自动切，移动网络下留在自动档（不切高清）。
bool shouldAutoSwitchQuality({
  required bool saverOn,
  required NetworkKind network,
}) {
  if (!saverOn) return true;
  return network.isUnmetered;
}

/// 图片缓存淘汰模型（与 Flutter imageCache 的 LRU 同策略的可单测版）：
/// 给定一批条目（字节数 + 上次使用时间），返回为回到上限内应清掉的 key
///（最旧的先清）。应用内真实淘汰由 imageCache 自动做，这里只做策略单测
/// 与“一键清理/上限换算”的依据，不另起一套缓存。
class CacheEvictor {
  /// 超限时按 lastUsedMs 从旧到新清，直到剩余 <= 限额；不限返回空。
  static List<String> evict({
    required Map<String, ({int bytes, int lastUsedMs})> entries,
    required int limitBytes,
  }) {
    var total = 0;
    for (final e in entries.values) {
      total += e.bytes;
    }
    if (total <= limitBytes) return const [];
    final sorted = entries.entries.toList()
      ..sort((a, b) => a.value.lastUsedMs.compareTo(b.value.lastUsedMs));
    final out = <String>[];
    for (final e in sorted) {
      if (total <= limitBytes) break;
      out.add(e.key);
      total -= e.value.bytes;
    }
    return out;
  }

  static int totalBytes(Map<String, ({int bytes, int lastUsedMs})> entries) {
    var total = 0;
    for (final e in entries.values) {
      total += e.bytes;
    }
    return total;
  }
}

/// 网卡名启发式探查网络类型（见文件头说明；失败/不支持时返回未知）。
Future<NetworkKind> probeNetworkKind() async {
  try {
    final interfaces = await NetworkInterface.list();
    final names = interfaces.map((i) => i.name.toLowerCase()).join(' ');
    if (names.contains('wlan') ||
        names.contains('wifi') ||
        names.contains('wi-fi')) {
      return NetworkKind.wifi;
    }
    if (names.contains('rmnet') ||
        names.contains('wwan') ||
        names.contains('pdp') ||
        names.contains('cellular')) {
      return NetworkKind.mobile;
    }
    if (names.contains('eth') ||
        names.contains('en0') ||
        names.contains('en1')) {
      return NetworkKind.ethernet;
    }
  } catch (_) {
    // Web / 无权限：拿不到网卡信息，按未知处理。
  }
  return NetworkKind.unknown;
}

/// 把 connectivity_plus 的结果映射到 [NetworkKind]：
/// 含 Wi-Fi → Wi-Fi（vpn 叠加在 Wi-Fi 上时仍算 Wi-Fi）；
/// 含以太网 → 有线；含移动 → 移动；其余（none / 仅 vpn /
/// 蓝牙 / other）→ 未知。
NetworkKind networkKindFromConnectivity(
  List<ConnectivityResult> results,
) {
  if (results.contains(ConnectivityResult.wifi)) return NetworkKind.wifi;
  if (results.contains(ConnectivityResult.ethernet)) {
    return NetworkKind.ethernet;
  }
  if (results.contains(ConnectivityResult.mobile)) return NetworkKind.mobile;
  return NetworkKind.unknown;
}

/// 准确探查当前网络类型（v19）：优先 connectivity_plus；
/// 插件抛错/不可用时回落网卡名启发式，绝不抛错。
/// [checkConnectivity] 仅测试注入，生产调用不传。
Future<NetworkKind> probeNetworkKindAccurate({
  Future<List<ConnectivityResult>> Function()? checkConnectivity,
}) async {
  try {
    final results = await (checkConnectivity?.call() ??
        Connectivity().checkConnectivity());
    return networkKindFromConnectivity(results);
  } catch (_) {
    return probeNetworkKind();
  }
}
