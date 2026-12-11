/// 画中画（PiP）能力判定（v17 G1 接通 Android，v18 G1 接通 iOS）。
///
/// 接通情况（逐项核实过，不是没找）：
/// - Android：v17 已接通，不引插件——MainActivity.kt 用原生
///   MethodChannel（'film-vault/pip'）实现 enterPictureInPictureMode，
///   AndroidManifest 已声明 supportsPictureInPicture，Dart 侧见
///   lib/core/pip_channel.dart。调用方传 androidManifestEnabled=true
///   即视为本构建已声明。
/// - iOS：v18 接通，但不是换主播放器后端——主播放器仍是 media_kit/libmpv
///   （全量换 AVFoundation 要重写字幕/弹幕/倍速/清晰度/m3u8 代理等一整套
///   media_kit Player API 调用，是另一个大工程，本版不做）；PiP 走一条
///   独立的 AVPlayer 通路（ios/Runner/PipPlugin.swift）：进 PiP 时
///   AVPlayer 另起一路播同一地址、从断点续播，退出时把停下的位置报回
///   Dart，本地播放器再续播。调用方传 iosAvPlayerPipEnabled=true 即视
///   为本构建已内置该通路。
///   PiP 窗口里丢掉的东西（进 PiP 前本地播放器已暂停，窗口内只有
///   AVPlayer 这一路，须如实告诉用户，不假装全功能都在）：
///   外挂字幕（.srt/.ass 是应用自己叠的，HLS 内嵌字幕 AVPlayer 可播）、
///   弹幕（Flutter 叠加层，不进系统小窗）、倍速/清晰度切换（只带进去
///   时那一路地址与倍速，窗内不可调）、片头片尾跳过、投屏遥控。
///   另：PiP 用的是原始播放地址（与 DLNA 投屏同口径），源站若依赖应用
///   的 m3u8 代理/请求头才出流，PiP 内可能播不出，进不去时按失败提示。
/// - Web：Document PiP 只针对原生 <video> 元素，不适用于 media_kit
///   的视频渲染面，无通道。
/// - Windows / macOS / Linux：media_kit 视频没有系统画中画通道。
/// 曾评估过的插件（结论不变）：`floating` 只有 Android 且 2021 年后
/// 未更新；`pip_kit` iOS 同样要求 AVPlayerLayer；`pip`（0.0.4）
/// 版本太新且 iOS 同样要求原生视频视图。
library;

import 'package:flutter/foundation.dart';

/// 画中画在当前构建下的可用情况。
enum PipAvailability {
  /// 可以进入（本版恒不成立，留给接通插件后）。
  available,

  /// 平台本身支持，但本版缺原生声明/插件接入，改完清单即可用。
  needsNativeSetup,

  /// 平台/播放器后端不支持，无接入路径。
  unsupported,
}

/// 一次判定结果：可用性 + 给用户看的原因（入口置灰时的 tooltip/提示用）。
class PipStatus {
  final PipAvailability availability;

  /// 人话原因；可用时为空字符串。
  final String reason;

  const PipStatus(this.availability, this.reason);

  bool get canEnter => availability == PipAvailability.available;
}

/// 按平台判定画中画能力。
///
/// [casting] 为 true 时一律不可用：DLNA/Chromecast 已把画面送到电视，
/// 画中画与投屏互斥（投屏时本机画面与投屏互不感知，见播放页 `_cast`）。
/// [androidManifestEnabled]：本构建的 AndroidManifest 是否已声明
/// `supportsPictureInPicture`。v17 起本构建已声明，Android 调用方
/// 应传 true；传 false 只表示构建未声明（旧包/未接通）。
/// [iosAvPlayerPipEnabled]：本构建是否已内置 iOS 的 AVPlayer 画中画
/// 通路（ios/Runner/PipPlugin.swift）。v18 起本构建已内置，iOS 调用方
/// 应传 true；传 false 只表示旧包（未接通），仍报 unsupported 并写明
/// 缺 AVPlayerLayer（v17 的测试与提示口径不变）。
PipStatus describePipSupport({
  required TargetPlatform platform,
  bool casting = false,
  bool androidManifestEnabled = false,
  bool iosAvPlayerPipEnabled = false,
}) {
  if (casting) {
    return const PipStatus(
      PipAvailability.unsupported,
      '投屏进行中，画中画不可用（投屏已把画面送到电视）',
    );
  }
  // TargetPlatform 没有 web 枚举值，Web 走 kIsWeb。
  if (kIsWeb) {
    return const PipStatus(
      PipAvailability.unsupported,
      'Web 端画中画只针对原生 <video> 元素，media_kit 视频没有系统画中画通道',
    );
  }
  switch (platform) {
    case TargetPlatform.android:
      if (androidManifestEnabled) {
        return const PipStatus(PipAvailability.available, '');
      }
      return const PipStatus(
        PipAvailability.needsNativeSetup,
        'Android 画中画尚未启用：需在 AndroidManifest 声明 '
        'supportsPictureInPicture（本构建已声明，旧包才见此提示）',
      );
    case TargetPlatform.iOS:
      if (iosAvPlayerPipEnabled) {
        return const PipStatus(PipAvailability.available, '');
      }
      return const PipStatus(
        PipAvailability.unsupported,
        'iOS 画中画需要 AVPlayerLayer，当前播放器 media_kit/libmpv 不提供',
      );
    case TargetPlatform.windows:
    case TargetPlatform.macOS:
    case TargetPlatform.linux:
      return const PipStatus(
        PipAvailability.unsupported,
        '桌面端暂无系统画中画通道',
      );
    case TargetPlatform.fuchsia:
      return const PipStatus(
        PipAvailability.unsupported,
        '该平台暂不支持画中画',
      );
  }
}
