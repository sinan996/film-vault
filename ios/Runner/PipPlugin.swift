import AVFoundation
import AVKit
import Flutter
import UIKit

/// iOS 画中画（v18 G1）：独立的 AVPlayer 通路，不引新插件。
///
/// 背景：视频 PiP 要求 AVPlayerLayer，本应用主播放器是 media_kit/libmpv，
/// 不提供 AVPlayerLayer；把主播放器全量换成 AVFoundation 要重写字幕 /
/// 弹幕 / 倍速 / 清晰度 / m3u8 代理等一整套 media_kit Player API 调用，
/// 是另一个大工程，本版不做。所以 PiP 不复用主播放器——进 PiP 时这里
/// 另起一个 AVPlayer 播同一地址、从 Dart 传来的断点续播；Dart 侧进 PiP
/// 前先停本地播放器（免得两路声音叠加），退出 PiP 时这里把停下的位置
/// 报回 Dart，本地播放器再续播。通道名与 Android 共用 'film-vault/pip'，
/// Dart 侧见 lib/core/pip_channel.dart。
///
/// PiP 窗口里丢掉的东西（窗口内只有 AVPlayer 这一路，如实记在这里，
/// Dart 侧 picture_in_picture.dart 也有同一份清单）：外挂字幕
/// （.srt/.ass 是应用自己叠的，HLS 内嵌字幕 AVPlayer 可播）、弹幕
/// （Flutter 叠加层，不进系统小窗）、倍速/清晰度切换（只带进去时那一路
/// 地址与倍速，窗内不可调）、片头片尾跳过、投屏遥控。另：PiP 用的是
/// 原始播放地址（与 DLNA 投屏同口径），源站若依赖应用的 m3u8 代理 /
/// 请求头才出流，PiP 内可能播不出。
///
/// 实现要点：
/// - AVPictureInPictureController 要求 playerLayer 挂在一个已进窗口的
///   view 上：这里把承载 view 插到 FlutterViewController 的 view 最底层
///   （index 0，盖在 Flutter 内容之下，不可见），只借它的窗口归属。
/// - AVPlayerItem 刚建好时视频轨可能还没就绪，立即 startPictureInPicture
///   会失败：等 item status 到 .readyToPlay 再起播并进 PiP，5 秒未就绪
///   按失败回 Dart（enter 的 FlutterResult 只回一次）。
/// - Info.plist 须配 UIBackgroundModes=audio，否则切后台即停播、PiP 起不来。
public class PipPlugin: NSObject, FlutterPlugin, AVPictureInPictureControllerDelegate {
  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "film-vault/pip", binaryMessenger: registrar.messenger())
    let instance = PipPlugin(channel: channel)
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  private let channel: FlutterMethodChannel
  private var player: AVPlayer?
  private var playerLayer: AVPlayerLayer?
  private var pipController: AVPictureInPictureController?
  private var pipView: UIView?
  private var statusObservation: NSKeyValueObservation?
  private var pendingResult: FlutterResult?
  private var resultResolved = false

  init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "enter":
      enterPip(args: call.arguments as? [String: Any], result: result)
    case "stop":
      pipController?.stopPictureInPicture()
      result(true)
    case "isSupported":
      result(AVPictureInPictureController.isPictureInPictureSupported())
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func enterPip(args: [String: Any]?, result: @escaping FlutterResult) {
    guard AVPictureInPictureController.isPictureInPictureSupported() else {
      result(false)
      return
    }
    guard let urlString = args?["url"] as? String,
          let url = URL(string: urlString) else {
      result(false)
      return
    }
    // 已在 PiP 里时不再另起一路。
    if pipController?.isPictureInPictureActive == true {
      result(true)
      return
    }
    cleanupPlayer()
    pendingResult = result
    resultResolved = false

    do {
      try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    } catch {
      // 音频会话配不上不致命：继续建播放器，失败时再按失败回。
    }

    let item = AVPlayerItem(url: url)
    let player = AVPlayer(playerItem: item)
    self.player = player

    // 断点与倍速：Dart 传来的值，没有就从头 1x 播。
    let positionMs = (args?["positionMs"] as? NSNumber)?.intValue ?? 0
    if positionMs > 0 {
      player.seek(to: CMTime(value: Int64(positionMs), timescale: 1000))
    }
    let rate = (args?["rate"] as? NSNumber)?.doubleValue ?? 1.0

    guard let hostView = flutterView() else {
      resolve(false)
      cleanupPlayer()
      return
    }
    let layer = AVPlayerLayer(player: player)
    layer.frame = hostView.bounds
    let view = UIView(frame: hostView.bounds)
    view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.layer.addSublayer(layer)
    // 插最底层：只借窗口归属，Flutter 内容盖在上面，看不见这层 view。
    hostView.insertSubview(view, at: 0)
    self.playerLayer = layer
    self.pipView = view

    // 等视频轨就绪再起播并进 PiP；5 秒未就绪按失败回。
    statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
      guard let self else { return }
      if item.status == .readyToPlay {
        self.statusObservation = nil
        player.rate = Float(rate)
        player.play()
        self.startPip()
      } else if item.status == .failed {
        self.statusObservation = nil
        self.resolve(false)
        self.cleanupPlayer()
      }
    }
    if item.status == .readyToPlay {
      statusObservation = nil
      player.rate = Float(rate)
      player.play()
      startPip()
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
      guard let self, !self.resultResolved else { return }
      self.resolve(false)
      self.cleanupPlayer()
    }
  }

  private func startPip() {
    guard let layer = playerLayer else {
      resolve(false)
      cleanupPlayer()
      return
    }
    let controller = AVPictureInPictureController(playerLayer: layer)
    guard let controller else {
      resolve(false)
      cleanupPlayer()
      return
    }
    controller.delegate = self
    pipController = controller
    if !controller.startPictureInPicture() {
      // 少数系统状态下首次调用会被拒：由 delegate 的失败回调兜底，
      // 这里不立即判失败，等回调或 5 秒超时。
    }
  }

  // MARK: - AVPictureInPictureControllerDelegate

  public func pictureInPictureControllerDidStartPictureInPicture(
    _ pictureInPictureController: AVPictureInPictureController
  ) {
    resolve(true)
    channel.invokeMethod(
      "onPictureInPictureModeChanged",
      arguments: ["inPip": true]
    )
  }

  public func pictureInPictureControllerDidStopPictureInPicture(
    _ pictureInPictureController: AVPictureInPictureController
  ) {
    let ms = Int((player?.currentTime().seconds ?? 0) * 1000)
    channel.invokeMethod(
      "onPictureInPictureModeChanged",
      arguments: ["inPip": false, "positionMs": ms]
    )
    cleanupPlayer()
  }

  public func pictureInPictureController(
    _ pictureInPictureController: AVPictureInPictureController,
    failedToStartPictureInPictureWithError error: Error
  ) {
    resolve(false)
    cleanupPlayer()
  }

  public func pictureInPictureController(
    _ pictureInPictureController: AVPictureInPictureController,
    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
  ) {
    // 点 PiP 窗口回应用：Flutter 界面本来就在，直接放行。
    completionHandler(true)
  }

  // MARK: - 内部

  /// enter 的 FlutterResult 只回一次（成功/失败/超时三路都走这里）。
  private func resolve(_ value: Bool) {
    guard !resultResolved else { return }
    resultResolved = true
    pendingResult?(value)
    pendingResult = nil
  }

  private func cleanupPlayer() {
    statusObservation = nil
    pipController?.delegate = nil
    pipController = nil
    player?.pause()
    player = nil
    playerLayer?.player = nil
    playerLayer = nil
    pipView?.removeFromSuperview()
    pipView = nil
  }

  /// 找到 FlutterViewController 的 view（SceneDelegate 管窗口时
  /// AppDelegate.window 为空，须从 connectedScenes 里找）。
  private func flutterView() -> UIView? {
    for scene in UIApplication.shared.connectedScenes {
      guard let windowScene = scene as? UIWindowScene else { continue }
      for window in windowScene.windows {
        if let flutterVC = window.rootViewController as? FlutterViewController {
          return flutterVC.view
        }
      }
    }
    return nil
  }
}
