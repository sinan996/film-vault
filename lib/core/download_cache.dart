/// 下载缓存（最小可用第一版）：详情/选集可下载到本地，缓存列表可看、可播、可删。
///
/// 支持两种直链：
/// - m3u8：先拉播放列表；是主列表时按清晰度取最高档（复用 m3u8_quality 的
///   parseMasterPlaylist），再逐个下载分片与加密 KEY；分片与改写后的本地
///   播单一起存本地，播缓存时走本地地址。已下载的分片（文件存在且非空）
///   不重下，断点续下靠分片文件本身 + segments.json 清单。
/// - mp4 直链：流式写文件，HTTP Range 断点续下（服务端不支持 Range 时
///   从头重下）。
///
/// 存放位置：应用缓存目录（`Directory.systemTemp` 下的
/// `film-vault-downloads`；Flutter 在移动端把 TMPDIR 指到应用缓存目录）。
/// 系统可能清理缓存目录——列表加载时发现本地文件丢失会把该项标为失败并
/// 提示重新下载。如需“下载永不被系统清理”，须改用 documents 目录
/// （要加 path_provider 依赖），见 section-D 的遗留说明。
///
/// 播放：本地播单文件特意不带 `.m3u8` 后缀（就叫 `playlist`），因为播放页
/// 见到 `.m3u8` 会把地址交给去广告代理走 HTTP 拉取，`file://` 地址过不了
/// 代理；无后缀的本地播单直接交给 media_kit/mpv，由内容嗅探识别为 HLS。
/// mp4 本地文件保留 `.mp4` 后缀。播缓存不走解析接口：下载列表页构造的
/// VodItem siteKey 为空，播放页跳过解析与嗅探。播放缓存本身不同步
/// （WebDAV 只同步配置与历史），见 webdav.dart。
///
/// 只做应用内下载：无后台下载服务；切后台/杀进程会中断，回来后可断点续下。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'download_storage.dart';
import 'm3u8_quality.dart';
import 'partial_playback.dart';

enum DownloadStatus { queued, downloading, paused, completed, failed }

extension DownloadStatusLabel on DownloadStatus {
  String get label => switch (this) {
        DownloadStatus.queued => '排队中',
        DownloadStatus.downloading => '下载中',
        DownloadStatus.paused => '已暂停',
        DownloadStatus.completed => '已完成',
        DownloadStatus.failed => '下载失败',
      };
}

class DownloadItem {
  final String id;
  final String title;
  final String episodeName;
  final String sourceUrl;
  final String kind; // 'hls' | 'mp4'
  final DownloadStatus status;
  final int totalSegments;
  final int doneSegments;
  final int downloadedBytes;
  final int? totalBytes;
  final String? error;
  final String? localPath; // 本地可播地址（file://…；hls 为播单，mp4 为文件）
  final int createdAt;

  /// 队列顺序（v17）：排队中按它升序依次下载；数字越小越先下。
  /// 0 = v17 之前存下的旧记录（无顺序），按创建时间兜底。
  final int queueOrder;

  /// 下载时选的清晰度档位标签（如 '720p'、'自动'），v17 详情页选档后记入；
  /// 未选档（直接下载）时为 null，下载逻辑仍按原规则（主列表取最高档）。
  final String? qualityLabel;

  /// 本条记录入队时的下载根目录（v18 G3，第 8 项）：位置变更只影响
  /// 新下载，已下载的不搬家——删除、断点续下都按这个根目录找文件。
  /// null = v18 之前存下的旧记录，调用方按 localPath 的父目录回填，
  /// 再没有就回落当前根目录。
  final String? storageRoot;

  const DownloadItem({
    required this.id,
    required this.title,
    required this.episodeName,
    required this.sourceUrl,
    required this.kind,
    required this.status,
    this.totalSegments = 0,
    this.doneSegments = 0,
    this.downloadedBytes = 0,
    this.totalBytes,
    this.error,
    this.localPath,
    required this.createdAt,
    this.queueOrder = 0,
    this.qualityLabel,
    this.storageRoot,
  });

  double get progress {
    if (totalSegments > 0) return doneSegments / totalSegments;
    if (totalBytes != null && totalBytes! > 0) {
      return (downloadedBytes / totalBytes!).clamp(0.0, 1.0);
    }
    return 0;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'episodeName': episodeName,
        'sourceUrl': sourceUrl,
        'kind': kind,
        'status': status.name,
        'totalSegments': totalSegments,
        'doneSegments': doneSegments,
        'downloadedBytes': downloadedBytes,
        'totalBytes': totalBytes,
        'error': error,
        'localPath': localPath,
        'createdAt': createdAt,
        'queueOrder': queueOrder,
        'qualityLabel': qualityLabel,
        'storageRoot': storageRoot,
      };

  factory DownloadItem.fromJson(Map<String, dynamic> j) {
    DownloadStatus status;
    try {
      status = DownloadStatus.values.byName(j['status']?.toString() ?? '');
    } catch (_) {
      status = DownloadStatus.failed;
    }
    int intOf(Object? v) => int.tryParse(v?.toString() ?? '') ?? 0;
    return DownloadItem(
      id: (j['id'] ?? '').toString(),
      title: (j['title'] ?? '').toString(),
      episodeName: (j['episodeName'] ?? '').toString(),
      sourceUrl: (j['sourceUrl'] ?? '').toString(),
      kind: (j['kind'] ?? 'hls').toString(),
      status: status,
      totalSegments: intOf(j['totalSegments']),
      doneSegments: intOf(j['doneSegments']),
      downloadedBytes: intOf(j['downloadedBytes']),
      totalBytes: j['totalBytes'] == null ? null : intOf(j['totalBytes']),
      error: j['error']?.toString(),
      localPath: j['localPath']?.toString(),
      createdAt: intOf(j['createdAt']),
      queueOrder: intOf(j['queueOrder']),
      qualityLabel: j['qualityLabel']?.toString(),
      storageRoot: j['storageRoot']?.toString(),
    );
  }

  DownloadItem copyWith({
    String? kind,
    DownloadStatus? status,
    int? totalSegments,
    int? doneSegments,
    int? downloadedBytes,
    int? totalBytes,
    String? error,
    String? localPath,
    bool clearError = false,
    int? queueOrder,
    String? qualityLabel,
    String? storageRoot,
  }) =>
      DownloadItem(
        id: id,
        title: title,
        episodeName: episodeName,
        sourceUrl: sourceUrl,
        kind: kind ?? this.kind,
        status: status ?? this.status,
        totalSegments: totalSegments ?? this.totalSegments,
        doneSegments: doneSegments ?? this.doneSegments,
        downloadedBytes: downloadedBytes ?? this.downloadedBytes,
        totalBytes: totalBytes ?? this.totalBytes,
        error: clearError ? null : (error ?? this.error),
        localPath: localPath ?? this.localPath,
        createdAt: createdAt,
        queueOrder: queueOrder ?? this.queueOrder,
        qualityLabel: qualityLabel ?? this.qualityLabel,
        storageRoot: storageRoot ?? this.storageRoot,
      );
}

class _Segment {
  final String uri;
  final String file;
  _Segment(this.uri, this.file);
  Map<String, dynamic> toJson() => {'uri': uri, 'file': file};
}

/// 下载缓存管理器：单线程串行队列，一次只下一个；记录落 SharedPreferences，
/// 分片/播单落应用缓存目录。client / prefs / rootDir 均可注入（测试用）。
class DownloadCache {
  static const String _prefsKey = 'fv_downloads_v1';
  static const String _storagePrefsKey = 'fv_download_storage_v1';
  static const String _dirName = 'film-vault-downloads';

  final http.Client _http;
  final SharedPreferences? _prefsOverride;
  final Directory? _rootOverride;

  SharedPreferences? _prefs;
  late final Directory _root;

  /// setStorageSettings 换位置后的新根目录（_root 是 late final，
  /// 换位置不重建它，改走这个覆盖引用；新下载用 _effectiveRoot）。
  Directory? _resolvedRoot;
  final _items = <String, DownloadItem>{};
  final _changes = StreamController<List<DownloadItem>>.broadcast();
  bool _ready = false;
  bool _pumping = false;
  bool _cancelCurrent = false;
  StreamSubscription<List<int>>? _mp4Sub;

  /// 下载存储设置（v18 G3，第 8 项）：三档，默认应用内；只影响新下载。
  DownloadStorageSettings storageSettings = const DownloadStorageSettings();

  /// 最近一次根目录解析的回落提示（null = 没回落，直接用的就是所选位置）。
  String? lastStorageNotice;

  /// 当前新下载用的根目录绝对路径（供下载设置页展示）。
  String get currentRootPath => _ready ? _root.path : ''; 

  DownloadCache({http.Client? client, SharedPreferences? prefs, Directory? rootDir})
      : _http = client ?? http.Client(),
        _prefsOverride = prefs,
        _rootOverride = rootDir;

  /// 全部下载记录（按创建时间倒序），供列表页用；每次变动都会再推一次。
  Stream<List<DownloadItem>> get watchItems async* {
    await _ensureReady();
    yield sortedItems;
    yield* _changes.stream;
  }

  List<DownloadItem> get sortedItems {
    final list = _items.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return list;
  }

  /// 按 id 取一条记录（v18 G3，第 7 项：播放页边下边播轮询用）；
  /// 没有时返回 null。
  Future<DownloadItem?> getItem(String id) async {
    await _ensureReady();
    return _items[id];
  }

  /// 排队中的任务，按队列顺序（queueOrder 升序，同值按入队时间）排列；
  /// 下载器每次取首个。旧记录 queueOrder 均为 0 时按创建时间兜底。
  List<DownloadItem> get queueItems {
    final list = _items.values
        .where((e) => e.status == DownloadStatus.queued)
        .toList()
      ..sort((a, b) {
        final byOrder = a.queueOrder.compareTo(b.queueOrder);
        if (byOrder != 0) return byOrder;
        return a.createdAt.compareTo(b.createdAt);
      });
    return list;
  }

  int _nextQueueOrder() {
    var max = 0;
    for (final item in _items.values) {
      if (item.queueOrder > max) max = item.queueOrder;
    }
    return max + 1;
  }

  Future<void> _ensureReady() async {
    if (_ready) return;
    _prefs = _prefsOverride ?? await SharedPreferences.getInstance();
    // 存储位置设置先读出来，再解析新下载用的根目录（第 8 项）；
    // 测试注入了 rootDir 时直接用注入值，不解析设置。
    final rawStorage = _prefs!.getString(_storagePrefsKey);
    if (rawStorage != null) {
      try {
        storageSettings = DownloadStorageSettings.fromJson(
          jsonDecode(rawStorage) as Map<String, dynamic>,
        );
      } catch (_) {
        storageSettings = const DownloadStorageSettings();
      }
    }
    if (_rootOverride != null) {
      _root = _rootOverride;
    } else {
      final appInternal =
          Directory('${Directory.systemTemp.path}/$_dirName');
      final external = await getExternalDownloadRoots();
      final resolved = resolveDownloadRoot(
        appInternalRoot: appInternal,
        externalRoots: external,
        settings: storageSettings,
      );
      _root = resolved.root;
      lastStorageNotice = resolved.notice;
    }
    await _root.create(recursive: true);
    final raw = _prefs!.getString(_prefsKey);
    if (raw != null) {
      try {
        final list = jsonDecode(raw) as List;
        for (final e in list) {
          if (e is Map) {
            final item =
                DownloadItem.fromJson(e.cast<String, dynamic>());
            _items[item.id] = item;
          }
        }
      } catch (_) {
        // 旧记录损坏就丢弃，不影响新下载。
        _items.clear();
      }
    }
    // 正在进行的下载在重启后不可能还活着，标回“已暂停”可续下；
    // 已完成的要核对本地文件还在不在（系统可能清过缓存目录）。
    for (final item in _items.values.toList()) {
      var fixed = item;
      if (item.status == DownloadStatus.downloading ||
          item.status == DownloadStatus.queued) {
        fixed = fixed.copyWith(status: DownloadStatus.paused, clearError: true);
      } else if (item.status == DownloadStatus.completed) {
        final ok = item.localPath != null &&
            await _localFile(item).exists();
        if (!ok) {
          fixed = fixed.copyWith(
            status: DownloadStatus.failed,
            error: '本地缓存文件已被清理，请重新下载',
          );
        }
      }
      // v18 旧记录回填 storageRoot：按 localPath 的父目录（就是它自己的
      // 下载目录）回填，位置变更后这些记录仍按原位置找文件、不搬家。
      if (fixed.storageRoot == null && fixed.localPath != null) {
        try {
          fixed = fixed.copyWith(
            storageRoot:
                File.fromUri(Uri.parse(fixed.localPath!)).parent.path,
          );
        } catch (_) {}
      }
      _items[item.id] = fixed;
    }
    await _persist();
    _ready = true;
  }

  File _localFile(DownloadItem item) =>
      File.fromUri(Uri.parse(item.localPath!));

  Future<void> _persist() async {
    await _prefs?.setString(
      _prefsKey,
      jsonEncode(sortedItems.map((e) => e.toJson()).toList()),
    );
  }

  void _emit() {
    if (!_changes.isClosed) _changes.add(sortedItems);
  }

  Future<void> _update(DownloadItem item) async {
    _items[item.id] = item;
    await _persist();
    _emit();
  }

  /// 改下载存储位置（v18 G3，第 8 项）：只影响新下载，已下载的不搬家。
  /// 返回回落提示（null = 直接用的就是所选位置）；调用方有提示时
  /// 展示给用户。测试注入了 rootDir 时只记设置、不解析根目录。
  Future<String?> setStorageSettings(DownloadStorageSettings settings) async {
    await _ensureReady();
    storageSettings = settings;
    await _prefs?.setString(_storagePrefsKey, jsonEncode(settings.toJson()));
    if (_rootOverride != null) return null;
    final appInternal = Directory('${Directory.systemTemp.path}/$_dirName');
    final external = await getExternalDownloadRoots();
    final resolved = resolveDownloadRoot(
      appInternalRoot: appInternal,
      externalRoots: external,
      settings: settings,
    );
    // _root 是 late final：解析结果换根目录时重建一个 Directory 引用。
    // （_root 只在 _ensureReady 里赋值一次，这里用 _resolvedRoot 覆盖。）
    _resolvedRoot = resolved.root;
    lastStorageNotice = resolved.notice;
    await _resolvedRoot!.create(recursive: true);
    return resolved.notice;
  }

  /// 新下载实际用的根目录：setStorageSettings 换过位置时用换后的，
  /// 否则用 _ensureReady 解析的。
  Directory get _effectiveRoot => _resolvedRoot ?? _root;

  Directory _dirFor(DownloadItem item) =>
      Directory('${item.storageRoot ?? _effectiveRoot.path}/${item.id}');

  /// 边下边播可播地址（v18 G3，第 7 项）：
  /// - 已完成：就是 localPath；
  /// - 下载中 HLS：至少下了 1 个分片时，重写一份只含已下分片的局部播单
  ///   `playlist_partial`（不带 .m3u8 后缀，绕过播放页去广告代理）
  ///   并返回它的 file:// 地址；0 分片时返回 null（还没法播）；
  /// - 下载中 mp4：已下字节 > 0 时返回下载中的 video.mp4 文件地址
  ///   （moov 在文件头的片子能播，moov 在文件尾的播不起来——mp4 封装
  ///   的限制，调用方播失败时按提示处理）；
  /// - 排队中/已暂停/失败：返回 null（没在下，没有新的已下部分可播；
  ///   已暂停的仍可播上次已下部分？暂停时分片文件都在，但局部播单
  ///   只在下载中刷新——为简单起见，已暂停也返回局部播单地址，
  ///   播的是上次已下部分，播到末端即停在片尾前，不会误提示下载中）。
  Future<String?> partialPlayUrl(DownloadItem item) async {
    await _ensureReady();
    final current = _items[item.id] ?? item;
    if (current.status == DownloadStatus.completed) {
      return current.localPath;
    }
    if (current.kind == 'mp4') {
      if (current.downloadedBytes <= 0) return null;
      final file = File('${_dirFor(current).path}/video.mp4');
      if (!await file.exists()) return null;
      return Uri.file(file.path).toString();
    }
    // HLS：读媒体播单 + 分片清单，重写局部播单。
    final dir = _dirFor(current);
    final mediaFile = File('${dir.path}/media_playlist');
    final segFile = File('${dir.path}/segments.json');
    if (!await mediaFile.exists() || !await segFile.exists()) return null;
    try {
      final mediaBody = await mediaFile.readAsString();
      final segList = jsonDecode(await segFile.readAsString()) as List;
      final filesInOrder = <String>[];
      final downloaded = <String>{};
      for (final e in segList) {
        if (e is Map) {
          final name = e['file']?.toString() ?? '';
          filesInOrder.add(name);
          final f = File('${dir.path}/$name');
          if (await f.exists() && await f.length() > 0) {
            downloaded.add(name);
          }
        }
      }
      if (downloaded.isEmpty) return null;
      final partial = buildPartialPlaylist(
        mediaPlaylistBody: mediaBody,
        segmentFilesInOrder: filesInOrder,
        downloadedFiles: downloaded,
      );
      final outFile = File('${dir.path}/playlist_partial');
      await outFile.writeAsString(partial.text);
      return Uri.file(outFile.path).toString();
    } catch (_) {
      return null;
    }
  }

  /// 已下载时长（v18 G3，第 7 项，HLS 才有）：从头起连续已下分片的
  /// #EXTINF 之和；媒体播单没存下（旧记录）或 0 分片时返回 null。
  /// mp4 返回 null（总时长未知，播放页不做末端钳制）。
  Future<Duration?> downloadedDurationFor(DownloadItem item) async {
    await _ensureReady();
    final current = _items[item.id] ?? item;
    if (current.kind != 'hls') return null;
    final dir = _dirFor(current);
    final mediaFile = File('${dir.path}/media_playlist');
    final segFile = File('${dir.path}/segments.json');
    if (!await mediaFile.exists() || !await segFile.exists()) return null;
    try {
      final mediaBody = await mediaFile.readAsString();
      final segList = jsonDecode(await segFile.readAsString()) as List;
      final filesInOrder = <String>[];
      final downloaded = <String>{};
      for (final e in segList) {
        if (e is Map) {
          final name = e['file']?.toString() ?? '';
          filesInOrder.add(name);
          final f = File('${dir.path}/$name');
          if (await f.exists() && await f.length() > 0) {
            downloaded.add(name);
          }
        }
      }
      if (downloaded.isEmpty) return null;
      return buildPartialPlaylist(
        mediaPlaylistBody: mediaBody,
        segmentFilesInOrder: filesInOrder,
        downloadedFiles: downloaded,
      ).downloadedDuration;
    } catch (_) {
      return null;
    }
  }

  /// 入队下载。同一地址已有记录时直接返回旧记录（已完成的不重下，
  /// 下载中的不重复入队）；返回新建或已有的记录。
  /// [qualityLabel] 为详情页选档后记入的档位标签（如下 '720p'）；
  /// 只做记录用，下载地址本身由调用方按所选档位传入（主列表取最高档
  /// 的旧行为不变：调用方不选档时直接传原地址）。
  Future<DownloadItem> enqueue({
    required String title,
    required String episodeName,
    required String sourceUrl,
    String? qualityLabel,
  }) async {
    await _ensureReady();
    for (final item in _items.values) {
      if (item.sourceUrl == sourceUrl) {
        if (item.status == DownloadStatus.completed) return item;
        if (item.status == DownloadStatus.downloading ||
            item.status == DownloadStatus.queued) {
          return item;
        }
        // 失败/暂停的重新入队：排到队尾，档位有新选的就更新。
        final again = item.copyWith(
          status: DownloadStatus.queued,
          clearError: true,
          queueOrder: _nextQueueOrder(),
          qualityLabel: qualityLabel,
        );
        await _update(again);
        _pump();
        return again;
      }
    }
    final id =
        'dl_${DateTime.now().millisecondsSinceEpoch}_${sourceUrl.hashCode.abs()}';
    final item = DownloadItem(
      id: id,
      title: title,
      episodeName: episodeName,
      sourceUrl: sourceUrl,
      kind: 'hls',
      status: DownloadStatus.queued,
      createdAt: DateTime.now().millisecondsSinceEpoch,
      queueOrder: _nextQueueOrder(),
      qualityLabel: qualityLabel,
      // 记下入队时的根目录：之后换存储位置也不搬家（第 8 项）。
      storageRoot: _effectiveRoot.path,
    );
    _items[id] = item;
    await _persist();
    _emit();
    _pump();
    return item;
  }

  Future<void> pause(String id) async {
    await _ensureReady();
    final item = _items[id];
    if (item == null) return;
    if (item.status == DownloadStatus.downloading) {
      _cancelCurrent = true;
      await _mp4Sub?.cancel();
      _mp4Sub = null;
    }
    if (item.status == DownloadStatus.downloading ||
        item.status == DownloadStatus.queued) {
      await _update(item.copyWith(status: DownloadStatus.paused));
    }
  }

  Future<void> resume(String id) async {
    await _ensureReady();
    final item = _items[id];
    if (item == null) return;
    if (item.status == DownloadStatus.paused ||
        item.status == DownloadStatus.failed) {
      // 断点续下：重新排到队尾；已下载的分片/字节不重下——HLS 靠
      // _downloadHlsBody 开头的文件存在性扫描，mp4 靠 HTTP Range
      // （见两个下载函数的注释与单测“断点续下”组）。
      await _update(item.copyWith(
          status: DownloadStatus.queued,
          clearError: item.status == DownloadStatus.failed,
          queueOrder: _nextQueueOrder()));
      _pump();
    }
  }

  /// 排队中的任务上移一位（与上一条排队任务换 queueOrder）。
  /// 只有排队中的任务能调顺序；已是第一条或不在队列里时什么都不做。
  Future<void> moveUp(String id) async {
    await _ensureReady();
    final queue = queueItems;
    final idx = queue.indexWhere((e) => e.id == id);
    if (idx <= 0) return;
    final a = queue[idx];
    final b = queue[idx - 1];
    await _update(a.copyWith(queueOrder: b.queueOrder));
    await _update(b.copyWith(queueOrder: a.queueOrder));
  }

  /// 排队中的任务下移一位（与下一条排队任务换 queueOrder）。
  Future<void> moveDown(String id) async {
    await _ensureReady();
    final queue = queueItems;
    final idx = queue.indexWhere((e) => e.id == id);
    if (idx < 0 || idx >= queue.length - 1) return;
    final a = queue[idx];
    final b = queue[idx + 1];
    await _update(a.copyWith(queueOrder: b.queueOrder));
    await _update(b.copyWith(queueOrder: a.queueOrder));
  }

  /// 取消排队：排队中的任务改回“已暂停”，记录与已下载部分保留，
  /// 之后点“继续下载”可重新排队续下；不是删除。
  Future<void> cancelQueue(String id) async {
    await _ensureReady();
    final item = _items[id];
    if (item == null) return;
    if (item.status == DownloadStatus.queued) {
      await _update(item.copyWith(status: DownloadStatus.paused));
    }
  }

  /// 一键清理已完成：先删本地文件再清记录（逐项走 remove，
  /// 删目录在删记录之前，与单项删除同一顺序）。
  Future<void> clearCompleted() async {
    await _ensureReady();
    final ids = _items.values
        .where((e) => e.status == DownloadStatus.completed)
        .map((e) => e.id)
        .toList();
    for (final id in ids) {
      await remove(id);
    }
  }

  /// 一键清理失败：先删本地文件再清记录（同 clearCompleted）。
  Future<void> clearFailed() async {
    await _ensureReady();
    final ids = _items.values
        .where((e) => e.status == DownloadStatus.failed)
        .map((e) => e.id)
        .toList();
    for (final id in ids) {
      await remove(id);
    }
  }

  Future<void> remove(String id) async {
    await _ensureReady();
    final item = _items[id];
    if (item == null) return;
    if (item.status == DownloadStatus.downloading) {
      _cancelCurrent = true;
      await _mp4Sub?.cancel();
      _mp4Sub = null;
    }
    final dir = _dirFor(item);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
    _items.remove(id);
    await _persist();
    _emit();
  }

  /// 串行跑队列：取队列顺序最靠前的一条 queued 开始下。
  void _pump() {
    if (_pumping) return;
    final next = queueItems.firstOrNull;
    if (next == null) return;
    _pumping = true;
    _run(next).whenComplete(() {
      _pumping = false;
      _pump();
    });
  }

  static String readableError(Object e) {
    if (e is SocketException) return '网络连接失败：${e.message}';
    if (e is HttpException) return '网络请求失败：${e.message}';
    if (e is TimeoutException) return '下载超时，请检查网络后重试';
    if (e is DownloadException) return e.message;
    return '下载失败：$e';
  }

  Future<void> _run(DownloadItem item) async {
    _cancelCurrent = false;
    var current = item.copyWith(status: DownloadStatus.downloading);
    await _update(current);
    try {
      final dir = _dirFor(item);
      await dir.create(recursive: true);
      final lower = item.sourceUrl.toLowerCase();
      if (lower.contains('.m3u8')) {
        await _downloadHls(current, dir);
      } else if (lower.contains('.mp4')) {
        await _downloadMp4(current, dir);
      } else {
        // 后缀看不出的：先拉一次看是不是 m3u8 文本。
        final resp = await _http
            .get(Uri.parse(item.sourceUrl))
            .timeout(const Duration(seconds: 30));
        if (resp.statusCode != 200) {
          throw DownloadException('服务器返回 HTTP ${resp.statusCode}');
        }
        final body = utf8.decode(resp.bodyBytes, allowMalformed: true);
        if (body.contains('#EXTM3U')) {
          await _downloadHlsBody(current, dir, body, item.sourceUrl);
        } else {
          throw DownloadException('不支持的下载地址（仅支持 m3u8 与 mp4 直链）');
        }
      }
    } on Object catch (e) {
      if (_cancelCurrent) {
        // 暂停/删除触发的中断：状态已在 pause/remove 里改过，不覆盖。
        final latest = _items[item.id];
        if (latest != null && latest.status == DownloadStatus.downloading) {
          await _update(latest.copyWith(status: DownloadStatus.paused));
        }
        return;
      }
      await _update(
        (_items[item.id] ?? current).copyWith(
          status: DownloadStatus.failed,
          error: readableError(e),
        ),
      );
    }
  }

  Future<String> _fetchText(String url) async {
    final resp = await _http
        .get(Uri.parse(url))
        .timeout(const Duration(seconds: 30));
    if (resp.statusCode != 200) {
      throw DownloadException('服务器返回 HTTP ${resp.statusCode}');
    }
    return utf8.decode(resp.bodyBytes, allowMalformed: true);
  }

  Future<void> _downloadHls(DownloadItem item, Directory dir) async {
    final body = await _fetchText(item.sourceUrl);
    await _downloadHlsBody(item, dir, body, item.sourceUrl);
  }

  /// 下载一条媒体播单（含主列表选档、分片、KEY）并写出本地播单。
  Future<void> _downloadHlsBody(
    DownloadItem item,
    Directory dir,
    String body,
    String playlistUrl,
  ) async {
    var mediaBody = body;
    var mediaUrl = playlistUrl;
    if (body.contains('#EXT-X-STREAM-INF')) {
      final variants = parseMasterPlaylist(body, playlistUrl);
      if (variants.isEmpty) {
        throw DownloadException('主列表里没有找到清晰度档位');
      }
      mediaUrl = variants.first.uri; // 已按分辨率/带宽排好序，首个最高。
      mediaBody = await _fetchText(mediaUrl);
    }
    if (_cancelCurrent) return;
    final base = Uri.parse(mediaUrl);
    final segments = <_Segment>[];
    final keyUris = <String, String>{}; // 远端 URI -> 本地文件名
    var segIndex = 0;
    String fileNameFor(String uri) {
      final path = Uri.tryParse(uri)?.path ?? uri;
      final tail = path.split('/').last;
      final ext = tail.contains('.')
          ? tail.substring(tail.lastIndexOf('.'))
          : '.ts';
      final safeExt = RegExp(r'^\.[A-Za-z0-9]{1,5}$').hasMatch(ext)
          ? ext
          : '.ts';
      return 'seg_${(segIndex++).toString().padLeft(5, '0')}$safeExt';
    }

    // 先扫一遍：定分片清单与 KEY 清单（断点续下靠 segments.json + 文件存在性）。
    final lines = mediaBody.split('\n');
    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXT-X-KEY')) {
        final m = RegExp(r'URI="([^"]+)"').firstMatch(line);
        if (m != null) {
          final abs = base.resolve(m.group(1)!).toString();
          keyUris.putIfAbsent(abs, () => 'key_${keyUris.length}.bin');
        }
        continue;
      }
      if (!line.startsWith('#')) {
        final abs = base.resolve(line).toString();
        segments.add(_Segment(abs, fileNameFor(abs)));
      }
    }
    if (segments.isEmpty) {
      throw DownloadException('播单里没有找到媒体分片');
    }
    var current = (_items[item.id] ?? item).copyWith(
      kind: 'hls',
      totalSegments: segments.length,
    );
    await _update(current);
    // 恢复已下载进度：文件存在且非空即算已下。
    var done = 0;
    var bytes = 0;
    for (final s in segments) {
      final f = File('${dir.path}/${s.file}');
      if (await f.exists() && await f.length() > 0) {
        done++;
        bytes += await f.length();
      }
    }
    current = current.copyWith(doneSegments: done, downloadedBytes: bytes);
    await _update(current);

    await File('${dir.path}/segments.json')
        .writeAsString(jsonEncode(segments.map((s) => s.toJson()).toList()));
    // 媒体播单原文也存一份（v18 G3，第 7 项）：边下边播时用它重建
    // 只含已下分片的局部播单、算已下时长；不带 .m3u8 后缀，防播放页
    // 把它当在线地址走代理（同 playlist 的处理）。
    await File('${dir.path}/media_playlist').writeAsString(mediaBody);

    // KEY 先下（分片解密要用）。
    for (final entry in keyUris.entries) {
      final f = File('${dir.path}/${entry.value}');
      if (await f.exists() && await f.length() > 0) continue;
      final resp = await _http
          .get(Uri.parse(entry.key))
          .timeout(const Duration(seconds: 30));
      if (resp.statusCode != 200) {
        throw DownloadException('加密密钥下载失败：HTTP ${resp.statusCode}');
      }
      await f.writeAsBytes(resp.bodyBytes);
      if (_cancelCurrent) return;
    }
    // 分片逐个下。
    for (var i = 0; i < segments.length; i++) {
      if (_cancelCurrent) return;
      final s = segments[i];
      final f = File('${dir.path}/${s.file}');
      if (await f.exists() && await f.length() > 0) continue;
      final resp = await _http
          .get(Uri.parse(s.uri))
          .timeout(const Duration(seconds: 30));
      if (resp.statusCode != 200) {
        throw DownloadException(
            '分片下载失败：HTTP ${resp.statusCode}（第 ${i + 1}/${segments.length} 个）');
      }
      await f.writeAsBytes(resp.bodyBytes);
      done++;
      bytes += resp.bodyBytes.length;
      current = (_items[item.id] ?? current).copyWith(
        doneSegments: done,
        downloadedBytes: bytes,
      );
      await _update(current);
    }
    // 写本地播单：分片与 KEY 地址改成本地文件名。
    // 文件名特意不带 .m3u8 后缀（见文件头注释：绕过播放页的去广告代理）。
    final out = <String>[];
    for (final raw in lines) {
      final line = raw.trimRight();
      final trimmed = line.trim();
      if (trimmed.startsWith('#EXT-X-KEY')) {
        out.add(trimmed.replaceAllMapped(
          RegExp(r'URI="([^"]+)"'),
          (m) => 'URI="${keyUris[base.resolve(m.group(1)!).toString()] ?? m.group(1)}"',
        ));
        continue;
      }
      if (trimmed.isEmpty || trimmed.startsWith('#')) {
        out.add(line);
        continue;
      }
      final abs = base.resolve(trimmed).toString();
      final seg = segments.firstWhere(
        (s) => s.uri == abs,
        orElse: () => _Segment(abs, trimmed),
      );
      out.add(seg.file);
    }
    final playlistFile = File('${dir.path}/playlist');
    await playlistFile.writeAsString(out.join('\n'));
    final playUrl = Uri.file(playlistFile.path).toString();
    await _update(
      (_items[item.id] ?? current).copyWith(
        status: DownloadStatus.completed,
        doneSegments: segments.length,
        downloadedBytes: bytes,
        localPath: playUrl,
        clearError: true,
      ),
    );
  }

  Future<void> _downloadMp4(DownloadItem item, Directory dir) async {
    final file = File('${dir.path}/video.mp4');
    var downloaded = 0;
    if (await file.exists()) downloaded = await file.length();
    final request = http.Request('GET', Uri.parse(item.sourceUrl));
    if (downloaded > 0) {
      request.headers['Range'] = 'bytes=$downloaded-';
    }
    final streamed = await _http
        .send(request)
        .timeout(const Duration(seconds: 30));
    if (_cancelCurrent) return;
    if (streamed.statusCode != 200 && streamed.statusCode != 206) {
      throw DownloadException('服务器返回 HTTP ${streamed.statusCode}');
    }
    // 服务端无视 Range 回了 200 全量：从头重下。
    final isResume = streamed.statusCode == 206 && downloaded > 0;
    if (!isResume) downloaded = 0;
    final total = streamed.contentLength != null && streamed.contentLength! > 0
        ? (isResume
            ? downloaded + streamed.contentLength!
            : streamed.contentLength!)
        : null;
    var current = (_items[item.id] ?? item).copyWith(
      kind: 'mp4',
      downloadedBytes: downloaded,
      totalBytes: total,
    );
    await _update(current);
    final sink = file.openWrite(mode: isResume ? FileMode.append : FileMode.write);
    var lastPersist = DateTime.now();
    try {
      final completer = Completer<void>();
      _mp4Sub = streamed.stream.listen(
        (chunk) {
          sink.add(chunk);
          downloaded += chunk.length;
          final now = DateTime.now();
          if (now.difference(lastPersist).inMilliseconds >= 1000) {
            lastPersist = now;
            final snap = _items[item.id];
            if (snap != null) {
              _update(snap.copyWith(downloadedBytes: downloaded));
            }
          }
        },
        onError: (Object e) {
          if (!completer.isCompleted) completer.completeError(e);
        },
        onDone: () {
          if (!completer.isCompleted) completer.complete();
        },
        cancelOnError: true,
      );
      await completer.future;
    } finally {
      await sink.flush();
      await sink.close();
    }
    if (_cancelCurrent) return;
    final playUrl = Uri.file(file.path).toString();
    await _update(
      (_items[item.id] ?? current).copyWith(
        status: DownloadStatus.completed,
        downloadedBytes: downloaded,
        localPath: playUrl,
        clearError: true,
      ),
    );
  }
}

class DownloadException implements Exception {
  final String message;
  DownloadException(this.message);
  @override
  String toString() => message;
}
