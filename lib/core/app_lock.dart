/// 应用锁（v18 G5-14）：4 位 PIN，锁设置页、退出儿童模式、清除数据。
///
/// 与访客模式不同：访客是“藏”（历史/收藏/搜索历史不显示也不记），
/// 应用锁是“锁”（没 PIN 进不去设置、出不了儿童模式、清不了数据）。
/// - PIN 只存本机（SharedPreferences），永不进 exportState、不走 WebDAV；
/// - 不存明文：盐 + SHA-256 迭代 1000 次存哈希（见 hashPin）；
/// - 连续错 5 次锁定 1 分钟，锁定期间任何校验都返回 locked；
/// - 忘 PIN 没有后门：设置页只给“清除应用数据重设”的说明
///   （系统设置 → 应用 → 影视仓 → 存储 → 清除数据）。
/// 纯逻辑类（时钟可注入），UI 对话框见 lib/ui/pin_dialog.dart。
library;

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

enum PinVerifyResult {
  /// 校验通过。
  ok,

  /// PIN 错误（未到锁定次数）。
  wrong,

  /// 锁定中（连续错 5 次后 1 分钟内）。
  locked,

  /// 尚未设置 PIN。
  noPin,
}

class PinLock {
  static const int maxAttempts = 5;
  static const int lockoutMs = 60000;

  final int Function() _nowMs;

  String? salt;
  String? hashHex;
  int failedAttempts = 0;
  int lockedUntilMs = 0;

  PinLock({int Function()? nowMs})
    : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  bool get hasPin => salt != null && hashHex != null;

  bool get isLockedOut => lockedUntilMs > _nowMs();

  /// 剩余锁定秒数（未锁定为 0）。
  int get lockoutRemainingSec {
    final left = lockedUntilMs - _nowMs();
    return left <= 0 ? 0 : (left / 1000).ceil();
  }

  /// PIN 格式：恰好 4 位数字。
  static bool isValidPinFormat(String pin) =>
      pin.length == 4 && pin.codeUnits.every((c) => c >= 0x30 && c <= 0x39);

  /// 盐 + SHA-256 迭代 1000 次。输入 PIN 本身绝不落盘。
  static String hashPin(String pin, String salt) {
    List<int> bytes = utf8.encode('$salt:$pin');
    for (var i = 0; i < 1000; i++) {
      bytes = sha256.convert(bytes).bytes;
    }
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static String newSalt() {
    final rnd = Random.secure();
    final bytes = List<int>.generate(16, (_) => rnd.nextInt(256));
    return base64Url.encode(bytes);
  }

  /// 设置 / 修改 PIN：只存盐与哈希。
  void setPin(String pin) {
    salt = newSalt();
    hashHex = hashPin(pin, salt!);
    failedAttempts = 0;
    lockedUntilMs = 0;
  }

  void clear() {
    salt = null;
    hashHex = null;
    failedAttempts = 0;
    lockedUntilMs = 0;
  }

  /// 校验一次。错 5 次即锁定 1 分钟（第 5 次返回 locked）；
  /// 锁定期间不校验、不累计；通过后清掉失败计数。
  PinVerifyResult verify(String pin) {
    if (!hasPin) return PinVerifyResult.noPin;
    if (isLockedOut) return PinVerifyResult.locked;
    if (hashPin(pin, salt!) == hashHex) {
      failedAttempts = 0;
      return PinVerifyResult.ok;
    }
    failedAttempts++;
    if (failedAttempts >= maxAttempts) {
      failedAttempts = 0;
      lockedUntilMs = _nowMs() + lockoutMs;
      return PinVerifyResult.locked;
    }
    return PinVerifyResult.wrong;
  }

  /// 剩余可试次数（锁定后为 0）。
  int get remainingAttempts =>
      isLockedOut ? 0 : maxAttempts - failedAttempts;

  Map<String, dynamic> toJson() => {
    'salt': salt,
    'hash': hashHex,
    'failedAttempts': failedAttempts,
    'lockedUntilMs': lockedUntilMs,
  };

  factory PinLock.fromJson(
    Map<String, dynamic> j, {
    int Function()? nowMs,
  }) {
    final lock = PinLock(nowMs: nowMs);
    lock.salt = (j['salt'] ?? '').toString().isEmpty
        ? null
        : (j['salt'] ?? '').toString();
    lock.hashHex = (j['hash'] ?? '').toString().isEmpty
        ? null
        : (j['hash'] ?? '').toString();
    lock.failedAttempts =
        int.tryParse((j['failedAttempts'] ?? '0').toString()) ?? 0;
    lock.lockedUntilMs =
        int.tryParse((j['lockedUntilMs'] ?? '0').toString()) ?? 0;
    return lock;
  }
}
