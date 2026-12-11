import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // v18 G1：iOS 画中画（AVPlayer 通路，见 PipPlugin.swift），与 Android
    // 共用 'film-vault/pip' 通道；不经过 pub 插件，手动注册。
    PipPlugin.register(with: engineBridge.pluginRegistry.registrar(forPlugin: "PipPlugin"))
  }
}
