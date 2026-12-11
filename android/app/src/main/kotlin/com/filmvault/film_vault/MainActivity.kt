package com.filmvault.film_vault

import android.app.PictureInPictureParams
import android.os.Build
import android.util.Rational
import dalvik.system.DexClassLoader
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/// 画中画（v17 G1）：原生 MethodChannel，不引新插件。
///
/// Dart 侧见 lib/core/pip_channel.dart，通道名 'film-vault/pip'。
/// - `enter`：API 26+ 才有 enterPictureInPictureMode，宽高比 16:9；
///   全屏下直接进会被系统拒绝，Dart 侧先退全屏再调（见 player_page）。
/// - `isSupported`：API 26+ 且系统允许画中画（电视等设备可能禁掉）。
/// - 进入/退出画中画时回推 `onPictureInPictureModeChanged`（bool）
///   给 Dart，播放页据此收起控制层。
/// iOS 不走这里：iOS 画中画要 AVPlayerLayer，media_kit/libmpv 不提供，
/// v18 起走独立的 AVPlayer 通路（ios/Runner/PipPlugin.swift），与
/// Android 共用 'film-vault/pip' 通道；Dart 侧 enter 带的地址/位置/
/// 倍速参数只 iOS 用，Android 忽略。
///
/// JAR 桥（v18 G2）：原生 MethodChannel，不引新插件。
///
/// Dart 侧见 lib/core/jar_bridge.dart，通道名 'film-vault/jar'。
/// - `isAvailable`：本机恒 true（Android 自带 DexClassLoader）。
/// - `runJar`：参数 jarPath / className / method / arg（可空 JSON 串）；
///   用 DexClassLoader 加载调用方给的本地 JAR，实例化指定类（无参构造），
///   反射调其 spider 入口方法（优先单 String 参数，缺省无参），返回
///   {ok: true, result: String}；任何失败都返回 {ok: false, error: String}，
///   绝不抛到 Flutter 侧、不崩应用。加载与反射在后台线程跑，结果回主线程。
/// 约束：只加载调用方给的本地文件，不内置 JAR、不下载、不自动执行；
/// 文件须存在、以后缀 .jar 结尾、不超过 50MB。注意：DexClassLoader
/// 只能加载含 classes.dex 的 dex JAR（TVBox 的 csp JAR 就是这种），
/// 普通 JVM .class JAR 在 Android 上加载不了，会如实返回失败。
/// 未验证：沙箱无 Android SDK、无真机，本文件只经过代码审阅，
/// 需在有 Android SDK 的机器上 flutter build apk + 真机实测。
class MainActivity : FlutterActivity() {
    private var pipChannel: MethodChannel? = null
    private var jarChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        pipChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "film-vault/pip",
        ).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "enter" -> result.success(enterPip())
                    "isSupported" -> result.success(isPipSupported())
                    else -> result.notImplemented()
                }
            }
        }
        jarChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "film-vault/jar",
        ).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "isAvailable" -> result.success(true)
                    "runJar" -> {
                        val jarPath = call.argument<String>("jarPath")
                        val className = call.argument<String>("className")
                        val method = call.argument<String>("method")
                        val arg = call.argument<String>("arg")
                        if (jarPath.isNullOrBlank() ||
                            className.isNullOrBlank() ||
                            method.isNullOrBlank()
                        ) {
                            result.success(
                                mapOf(
                                    "ok" to false,
                                    "error" to "缺少 jarPath/className/method",
                                ),
                            )
                            return@setMethodCallHandler
                        }
                        Thread {
                            val out = runJarMethod(jarPath, className, method, arg)
                            runOnUiThread { result.success(out) }
                        }.start()
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun runJarMethod(
        jarPath: String,
        className: String,
        method: String,
        arg: String?,
    ): Map<String, Any?> {
        return try {
            val file = File(jarPath)
            if (!file.isFile) {
                return mapOf("ok" to false, "error" to "JAR 文件不存在：$jarPath")
            }
            if (!jarPath.endsWith(".jar", ignoreCase = true)) {
                return mapOf("ok" to false, "error" to "只支持 .jar 文件")
            }
            if (file.length() > 50L * 1024 * 1024) {
                return mapOf("ok" to false, "error" to "JAR 文件过大（超过 50MB）")
            }
            val dexDir = getDir("jar_dex", MODE_PRIVATE)
            val loader = DexClassLoader(
                jarPath,
                dexDir.absolutePath,
                null,
                javaClass.classLoader,
            )
            val clazz = loader.loadClass(className)
            val instance = clazz.getDeclaredConstructor().newInstance()
            val m = try {
                clazz.getMethod(method, String::class.java)
            } catch (_: NoSuchMethodException) {
                clazz.getMethod(method)
            }
            val ret = if (m.parameterTypes.isEmpty()) {
                m.invoke(instance)
            } else {
                m.invoke(instance, arg ?: "")
            }
            mapOf("ok" to true, "result" to (ret?.toString() ?: ""))
        } catch (t: Throwable) {
            mapOf("ok" to false, "error" to (t.message ?: t.javaClass.simpleName))
        }
    }

    private fun isPipSupported(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        return try {
            packageManager.hasSystemFeature(
                android.content.pm.PackageManager.FEATURE_PICTURE_IN_PICTURE,
            )
        } catch (_: Exception) {
            false
        }
    }

    private fun enterPip(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        return try {
            val params = PictureInPictureParams.Builder()
                .setAspectRatio(Rational(16, 9))
                .build()
            enterPictureInPictureMode(params)
        } catch (_: Exception) {
            false
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode)
        pipChannel?.invokeMethod(
            "onPictureInPictureModeChanged",
            isInPictureInPictureMode,
        )
    }
}
