/// JAR 桥（v18 G2）：Android 上经 MethodChannel 执行用户自选的 JAR。
///
/// 通路：Dart 侧 `JarBridge` → 通道 `'film-vault/jar'` → 原生侧
/// `MainActivity.kt` 用 `DexClassLoader` 加载 JAR（TVBox 的 csp JAR 是
/// 含 classes.dex 的 dex JAR，普通 JVM .class JAR 在 Android 上加载不了，
/// 原生侧会如实返回失败），实例化指定类（无参构造），反射调用其 spider
/// 入口方法（优先单 String 参数，缺省无参），返回 String 结果。
///
/// 约束（v17 开关文案延续并加码，见 [riskNotice]）：
/// - 仅 Android 可用：iOS / Web / 桌面跑 [run] 抛 [UnsupportedError]，
///   [isAvailable] 返回 false，设置页上开关置灰并写明；
/// - JAR 文件来源只允许用户自己选文件/填路径：应用不内置任何 JAR，
///   不自动下载、不自动执行；桥只接受调用方给的本地路径；
/// - 默认关闭（`store.jarBridgeEnabled` 默认 false），开前弹风险说明；
/// - 执行失败不崩应用：Android 上失败返回 [JarRunResult.ok] == false
///   的结果，不抛错；原生通道不存在也一样。
///
/// 未验证：沙箱无 Android SDK、无真机，原生侧只经过代码审阅，
/// 需在有 Android SDK 的机器上 `flutter build apk` + 真机实测
/// （见回传未验证清单）。
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 一次 JAR 调用的结果：成功时 [data] 为原生返回的字符串，
/// 失败时 [ok] 为 false 且 [error] 有可读原因，不抛错。
class JarRunResult {
  final bool ok;
  final String? data;
  final String? error;

  const JarRunResult({required this.ok, this.data, this.error});

  factory JarRunResult.fromMap(Map<Object?, Object?> map) => JarRunResult(
        ok: map['ok'] == true,
        data: (map['result'] ?? map['data'])?.toString(),
        error: map['error']?.toString(),
      );

  factory JarRunResult.failure(String error) =>
      JarRunResult(ok: false, error: error);
}

/// JAR 桥可用状态（纯函数 [describeJarSupport] 用，供设置页与测试）。
enum JarSupport {
  /// Android 且开关已开：可用。
  available,

  /// Android 但开关未开：需先开开关（开前弹风险说明）。
  disabled,

  /// 非 Android：不支持。
  unsupportedPlatform,
}

/// 按平台与开关判定 JAR 桥状态；附可读原因（设置页置灰时展示）。
({JarSupport support, String reason}) describeJarSupport({
  required TargetPlatform platform,
  required bool enabled,
}) {
  if (platform != TargetPlatform.android) {
    return (
      support: JarSupport.unsupportedPlatform,
      reason: 'JAR 桥仅 Android 可用，iOS、Web 与桌面端不支持。',
    );
  }
  if (!enabled) {
    return (support: JarSupport.disabled, reason: 'JAR 桥未开启。');
  }
  return (support: JarSupport.available, reason: '');
}

class JarBridge {
  JarBridge({MethodChannel? channel, TargetPlatform? platform})
      : _channel = channel ?? const MethodChannel('film-vault/jar'),
        _platform = platform ?? defaultTargetPlatform;

  static final JarBridge instance = JarBridge();

  final MethodChannel _channel;
  final TargetPlatform _platform;

  static bool isSupportedPlatform(TargetPlatform platform) =>
      platform == TargetPlatform.android;

  bool get isSupported => isSupportedPlatform(_platform);

  /// 风险说明（v17 设置页文案延续并加码）：设置页开前弹窗与开关副标题
  /// 用同一份文案，测试断言其关键句都在。
  static const String riskNotice = 'JAR 桥仅 Android 可用，'
      'iOS、Web 与桌面端不支持。\n\n'
      'JAR 是第三方字节码：来源不可控，可能含有恶意代码'
      '（窃取数据、后台联网、消耗流量）；只加载你自己选择的文件，'
      '应用不会内置 JAR，也不会自动下载执行。\n\n'
      '运行 JAR 可能耗电、发热；JAR 与应用版本升级后可能失效。\n\n'
      '开启即表示你已知晓上述风险并自行承担。';

  /// 原生 JAR 通道是否就绪（Android 且新版应用才 true）。
  /// 非 Android、无原生实现、调用失败都返回 false，不抛错。
  Future<bool> isAvailable() async {
    if (!isSupported || kIsWeb) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('isAvailable');
      return ok == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 在 JAR 里调用 spider 入口：加载 [jarPath]（调用方给的本地路径，
  /// 须为 .jar 文件），实例化 [className]（无参构造），调 [method]
  /// （优先单 String 参数，缺省无参），[arg] 为传给方法的 JSON 串（可空）。
  ///
  /// 非 Android（含 Web/桌面/iOS）抛 [UnsupportedError]；
  /// Android 上执行失败（文件不存在、类/方法找不到、方法内抛错、
  /// 通道不存在）返回 ok == false 的结果，不抛错。
  Future<JarRunResult> run({
    required String jarPath,
    required String className,
    required String method,
    String? arg,
  }) async {
    if (!isSupported || kIsWeb) {
      throw UnsupportedError('JAR 桥仅 Android 可用（当前平台：$_platform）');
    }
    if (jarPath.isEmpty) {
      return JarRunResult.failure('JAR 路径为空');
    }
    if (!jarPath.toLowerCase().endsWith('.jar')) {
      return JarRunResult.failure('只支持 .jar 文件：$jarPath');
    }
    if (className.isEmpty || method.isEmpty) {
      return JarRunResult.failure('缺少类名或方法名');
    }
    try {
      final res =
          await _channel.invokeMethod<Map<Object?, Object?>>('runJar', {
        'jarPath': jarPath,
        'className': className,
        'method': method,
        'arg': arg,
      });
      if (res == null) return JarRunResult.failure('原生未返回结果');
      return JarRunResult.fromMap(res);
    } on MissingPluginException {
      return JarRunResult.failure('原生 JAR 通道不存在（请确认已安装新版应用）');
    } on PlatformException catch (e) {
      return JarRunResult.failure('调用 JAR 失败：${e.message ?? e.code}');
    }
  }
}
