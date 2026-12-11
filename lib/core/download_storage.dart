/// 下载存储位置（v18 G3，第 8 项）：
///
/// 三档：应用内（默认）、SD 卡/外置存储、自定义目录。
/// - 应用内：沿用旧行为（应用缓存目录下的 film-vault-downloads），
///   系统可能清理，见 download_cache.dart 文件头；
/// - SD 卡/外置存储：Android 用 path_provider 的
///   getExternalStorageDirectories()，首个是内置存储的外置分区，
///   之后的才是 SD 卡等第二存储——取最后一个；拿不到（非 Android /
///   无外置存储）时回落应用内并提示；
/// - 自定义目录：用户填路径（设置页文本框；本版未引入 file_picker，
///   系统目录选择器须另加依赖，见文件尾说明），目录不存在或不可写
///   时回落应用内并提示。
///
/// 位置变更只影响新下载：每条下载记录记下自己入队时的根目录
/// （DownloadItem.storageRoot），已下载的不搬家；删除、断点续下
/// 都按记录自己的根目录找文件。
library;

import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// 下载存储位置三档。
enum DownloadStorageMode {
  /// 应用内（默认）：应用缓存目录。
  appInternal,

  /// SD 卡/外置存储：Android 外置存储分区。
  external,

  /// 自定义目录：用户填写的绝对路径。
  custom,
}

extension DownloadStorageModeLabel on DownloadStorageMode {
  String get label => switch (this) {
        DownloadStorageMode.appInternal => '应用内（默认）',
        DownloadStorageMode.external => 'SD 卡 / 外置存储',
        DownloadStorageMode.custom => '自定义目录',
      };

  String get hint => switch (this) {
        DownloadStorageMode.appInternal =>
          '存在应用缓存目录，系统可能清理；换机需重新下载。',
        DownloadStorageMode.external =>
          '存在外置存储的应用专属目录；无外置存储时自动回落应用内。',
        DownloadStorageMode.custom =>
          '存在你填写的目录；目录不存在或无写入权限时自动回落应用内。',
      };
}

/// 下载存储设置（持久化，见 DownloadCache 的 fv_download_storage_v1）。
class DownloadStorageSettings {
  final DownloadStorageMode mode;

  /// 自定义目录的绝对路径（mode 为 custom 时才用）。
  final String customPath;

  const DownloadStorageSettings({
    this.mode = DownloadStorageMode.appInternal,
    this.customPath = '',
  });

  Map<String, dynamic> toJson() => {
        'mode': mode.name,
        'customPath': customPath,
      };

  factory DownloadStorageSettings.fromJson(Map<String, dynamic> j) {
    DownloadStorageMode mode;
    try {
      mode = DownloadStorageMode.values.byName(
        (j['mode'] ?? '').toString(),
      );
    } catch (_) {
      mode = DownloadStorageMode.appInternal;
    }
    return DownloadStorageSettings(
      mode: mode,
      customPath: (j['customPath'] ?? '').toString().trim(),
    );
  }

  DownloadStorageSettings copyWith({
    DownloadStorageMode? mode,
    String? customPath,
  }) =>
      DownloadStorageSettings(
        mode: mode ?? this.mode,
        customPath: customPath ?? this.customPath,
      );
}

/// 根目录解析结果：[root] 为实际用的根目录；
/// [notice] 非空表示回落到了应用内，内容即要展示给用户的提示。
class DownloadStorageResolution {
  final Directory root;
  final String? notice;

  const DownloadStorageResolution(this.root, this.notice);
}

/// 解析本次下载该用的根目录（纯函数，可单测）：
/// - [appInternalRoot]：应用内根目录（默认档与回落目标）；
/// - [externalRoots]：外置存储目录列表（getExternalStorageDirectories
///   的结果；首个是内置存储分区，之后的是 SD 卡等）；
/// - [canWrite]：目录可写探针（默认真实探针；测试可注入）。
/// 外置存储取列表最后一个（SD 卡优先）；不可写/拿不到时回落应用内。
DownloadStorageResolution resolveDownloadRoot({
  required Directory appInternalRoot,
  required List<Directory> externalRoots,
  required DownloadStorageSettings settings,
  bool Function(Directory dir)? canWrite,
}) {
  final probe = canWrite ?? defaultCanWrite;
  switch (settings.mode) {
    case DownloadStorageMode.appInternal:
      return DownloadStorageResolution(appInternalRoot, null);
    case DownloadStorageMode.external:
      if (externalRoots.isEmpty) {
        return DownloadStorageResolution(
          appInternalRoot,
          '未找到外置存储，已回落到应用内目录',
        );
      }
      final target = externalRoots.last;
      // 系统给的外置应用目录可能还没建出来：先建，建不出才算不可写。
      try {
        target.createSync(recursive: true);
      } catch (_) {
        return DownloadStorageResolution(
          appInternalRoot,
          '外置存储不可写，已回落到应用内目录',
        );
      }
      if (!probe(target)) {
        return DownloadStorageResolution(
          appInternalRoot,
          '外置存储不可写，已回落到应用内目录',
        );
      }
      return DownloadStorageResolution(target, null);
    case DownloadStorageMode.custom:
      final path = settings.customPath.trim();
      if (path.isEmpty) {
        return DownloadStorageResolution(
          appInternalRoot,
          '未填写自定义目录，已回落到应用内目录',
        );
      }
      final target = Directory(path);
      if (!probe(target)) {
        return DownloadStorageResolution(
          appInternalRoot,
          '自定义目录不可用（不存在或无写入权限），已回落到应用内目录',
        );
      }
      return DownloadStorageResolution(target, null);
  }
}

/// 默认可写探针：建目录并写一个探测文件再删掉；任何失败都算不可写。
/// 注意：探针会在目标目录留下一个瞬间存在的空文件然后删掉，
/// 不留垃圾；目录不存在时尝试创建（自定义目录不存在即视为不可用
/// ——由 resolveDownloadRoot 的调用方决定，不在这里静默建目录）。
bool defaultCanWrite(Directory dir) {
  try {
    if (!dir.existsSync()) return false;
    final probe = File(
      '${dir.path}/.fv_write_probe_${DateTime.now().millisecondsSinceEpoch}',
    );
    probe.writeAsStringSync('ok');
    probe.deleteSync();
    return true;
  } catch (_) {
    return false;
  }
}

/// 拿外置存储目录列表（Android）：失败/非 Android 时返回空列表，
/// 调用方按“无外置存储”回落。只在需要解析根目录时调用一次，
/// 不在每次下载时都调。
Future<List<Directory>> getExternalDownloadRoots() async {
  try {
    final dirs = await getExternalStorageDirectories();
    if (dirs == null) return const [];
    return dirs.where((d) => d.path.isNotEmpty).toList();
  } catch (_) {
    return const [];
  }
}
