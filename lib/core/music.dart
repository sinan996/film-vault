import 'dart:convert';

import 'package:http/http.dart' as http;

/// 音乐源类型：
/// - meting：Meting 兼容接口（用户自备接口地址，可接网易云/QQ/酷狗等平台歌单与搜索）
/// - audio：音频直链列表（每行一个 mp3/m4a/flac 地址，或一个 .m3u 播单地址）
enum MusicSourceType { meting, audio }

/// 归一化 Meting 平台名：虾米（xiami）已停运，旧配置里残留的 server=xiami
/// 不报错、不显示为不可用，直接按网易云（netease）处理——Meting 接口的
/// server 参数只是告诉接口去哪个平台搜，换成 netease 后源仍可用。
/// 新配置里已没有 xiami 可选（音乐页下拉已去掉该项）。
String normalizeMusicServer(String server) =>
    server == 'xiami' ? 'netease' : server;

class MusicSource {
  final String key;
  final String name;
  final MusicSourceType type;

  /// meting：接口基地址，如 https://example.com/meting/api.php
  final String api;

  /// meting：平台 netease / tencent / kugou（虾米已停运，见
  /// [normalizeMusicServer]：旧配置里的 xiami 自动按 netease 处理）。
  final String server;

  /// meting：默认歌单 ID。
  final String playlistId;

  /// audio：多行文本，每行一个音频直链或 .m3u 地址。
  final String urlsText;

  const MusicSource({
    required this.key,
    required this.name,
    required this.type,
    this.api = '',
    this.server = 'netease',
    this.playlistId = '',
    this.urlsText = '',
  });

  Map<String, dynamic> toJson() => {
        'key': key,
        'name': name,
        'type': type.name,
        'api': api,
        'server': server,
        'playlistId': playlistId,
        'urlsText': urlsText,
      };

  factory MusicSource.fromJson(Map<String, dynamic> j) => MusicSource(
        key: j['key']?.toString() ?? '',
        name: j['name']?.toString() ?? '',
        type: MusicSourceType.values.firstWhere(
          (t) => t.name == j['type'],
          orElse: () => MusicSourceType.audio,
        ),
        api: j['api']?.toString() ?? '',
        server: normalizeMusicServer(j['server']?.toString() ?? 'netease'),
        playlistId: j['playlistId']?.toString() ?? '',
        urlsText: j['urlsText']?.toString() ?? '',
      );
}

class Track {
  final String title;
  final String artist;
  final String pic;
  final String url;

  /// 歌词地址（meting 返回的 lrc 接口地址）；直链源为空。
  final String lrcUrl;
  final String sourceKey;

  const Track({
    required this.title,
    this.artist = '',
    this.pic = '',
    required this.url,
    this.lrcUrl = '',
    this.sourceKey = '',
  });
}

// ---------- 通用失败分类与请求（与 lib/core/cms_api.dart 同口径） ----------

/// 音乐源失败的分类。kind 决定上层怎么展示、用户能做什么：
/// blocked=被 WAF 拦截/限流（稍后重试可能恢复）；notFound=接口不存在
/// （接口已下线或地址填错）；unavailable=连不上（远端断开/超时）；
/// serverError=服务端 5xx；badResponse=返回异常（伪成功、非法 JSON、
/// 返回了网页、曲目全部无可播放地址等）。
enum MusicFailureKind { blocked, notFound, unavailable, serverError, badResponse }

class MusicFailure implements Exception {
  final MusicFailureKind kind;
  final String sourceName;
  final String message;
  final int? statusCode;

  const MusicFailure({
    required this.kind,
    required this.sourceName,
    required this.message,
    this.statusCode,
  });

  /// 一两个字的展示标签。
  String get shortLabel => switch (kind) {
        MusicFailureKind.blocked => '被拦截',
        MusicFailureKind.notFound => '接口不存在',
        MusicFailureKind.unavailable => '连接失败',
        MusicFailureKind.serverError => '服务器错误',
        MusicFailureKind.badResponse => '返回异常',
      };

  @override
  String toString() => '音乐源 $sourceName：$message';
}

/// 最多请求次数（首次 + 2 次重试）。只对可重试失败重试。
const _maxAttempts = 3;

/// 重试退避：第 1 次重试前 300ms，第 2 次 800ms。
const _retryDelays = [
  Duration(milliseconds: 300),
  Duration(milliseconds: 800),
];

/// 可重试的状态码：WAF 间歇拦截（403）、限流（429）、服务端错误（5xx）。
/// 404 不重试（接口确定不存在）；其他 4xx 也不重试。
bool _isRetryableStatus(int status) =>
    status == 403 || status == 429 || (status >= 500 && status <= 599);

/// 浏览器级请求头：UA + Accept + Accept-Language + Referer（请求目标的
/// origin）。部分接口/WAF 无 UA 时直接 403，有 UA 才放行。
Map<String, String> _musicHeaders(Uri base) {
  final headers = <String, String>{
    'User-Agent':
        'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36',
    'Accept': 'application/json, text/plain, */*',
    'Accept-Language': 'zh-CN,zh;q=0.9',
  };
  if (base.host.isNotEmpty) {
    final port = base.hasPort ? ':${base.port}' : '';
    headers['Referer'] = '${base.scheme}://${base.host}$port/';
  }
  return headers;
}

MusicFailure _failureForStatus(int status, String sourceName) {
  if (status == 404) {
    return MusicFailure(
      kind: MusicFailureKind.notFound,
      sourceName: sourceName,
      message: '接口不存在（HTTP 404），该音乐接口可能已下线或地址填错',
      statusCode: status,
    );
  }
  if (status == 403) {
    return MusicFailure(
      kind: MusicFailureKind.blocked,
      sourceName: sourceName,
      message: '请求被拦截（HTTP 403），接口方 WAF 拦截或限流，稍后重试',
      statusCode: status,
    );
  }
  if (status == 429) {
    return MusicFailure(
      kind: MusicFailureKind.blocked,
      sourceName: sourceName,
      message: '请求被限流（HTTP 429），稍后重试',
      statusCode: status,
    );
  }
  if (status >= 500 && status <= 599) {
    return MusicFailure(
      kind: MusicFailureKind.serverError,
      sourceName: sourceName,
      message: '服务器错误（HTTP $status）',
      statusCode: status,
    );
  }
  return MusicFailure(
    kind: MusicFailureKind.badResponse,
    sourceName: sourceName,
    message: '请求失败（HTTP $status）',
    statusCode: status,
  );
}

String _shortError(Object e) {
  final s = e.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  return s.length <= 120 ? s : '${s.substring(0, 120)}…';
}

String _bodyPreview(String body) {
  final s = body.replaceAll(RegExp(r'\s+'), ' ').trim();
  return s.length <= 100 ? s : '${s.substring(0, 100)}…';
}

/// 从 HTML 错误页里提取 <title> 或 <h1> 作可读提示（域名停放页、门户页、
/// WAF 拦截页都有这类标题）；提不到时返回空串。
String _htmlHint(String body) {
  for (final pattern in [
    RegExp(r'<title[^>]*>([^<]{1,80})</title>', caseSensitive: false),
    RegExp(r'<h1[^>]*>([^<]{1,80})</h1>', caseSensitive: false),
  ]) {
    final m = pattern.firstMatch(body);
    if (m != null) {
      final hint = m.group(1)!.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (hint.isNotEmpty) return hint;
    }
  }
  return '';
}

/// 带请求头 + 有限重试的 GET，成功返回 body 字节；失败抛 [MusicFailure]。
/// 只对可重试失败（连接断开/超时、403、429、5xx）重试，默认最多 3 次；
/// 源体检传 maxAttempts: 2（失败最多重试 1 次）。
Future<List<int>> _getBytesWithRetry(
  http.Client client,
  Uri uri, {
  required String sourceName,
  Duration timeout = const Duration(seconds: 20),
  int maxAttempts = _maxAttempts,
}) async {
  Object? lastError;
  for (var attempt = 0; attempt < maxAttempts; attempt++) {
    try {
      final resp = await client
          .get(uri, headers: _musicHeaders(uri))
          .timeout(timeout);
      if (resp.statusCode == 200) return resp.bodyBytes;
      if (_isRetryableStatus(resp.statusCode) && attempt < maxAttempts - 1) {
        await Future.delayed(
          _retryDelays[attempt < _retryDelays.length
              ? attempt
              : _retryDelays.length - 1],
        );
        continue;
      }
      throw _failureForStatus(resp.statusCode, sourceName);
    } on MusicFailure {
      rethrow;
    } on Exception catch (e) {
      // 连接断开/超时/握手失败等：可重试；都失败才判连接失败。
      lastError = e;
      if (attempt == maxAttempts - 1) break;
      await Future.delayed(
        _retryDelays[attempt < _retryDelays.length
            ? attempt
            : _retryDelays.length - 1],
      );
    }
  }
  throw MusicFailure(
    kind: MusicFailureKind.unavailable,
    sourceName: sourceName,
    message: '多次连接失败（${_shortError(lastError ?? '未知错误')}），'
        '接口可能已下线或网络不通',
  );
}

/// Meting 解析结果：可播曲目 + 被丢掉的条目统计。url 为空的曲目会被丢掉
/// （以前是静默丢弃）；调用方凭统计数判断“全部无地址”时给出可读报错，
/// 而不是让用户看到一个空歌单。
class MetingParseResult {
  final List<Track> tracks;

  /// 解析到的原始条目数（含被丢掉的）。
  final int totalEntries;

  /// 因 url 为空被丢掉的条目数。
  final int droppedEmptyUrl;

  const MetingParseResult({
    required this.tracks,
    required this.totalEntries,
    required this.droppedEmptyUrl,
  });
}

/// Meting 搜索（含换源重试）的结果：曲目 + 实际返回结果的源。
/// [servedBy] 是主源或换源后的接口；曲目的 sourceKey 与之对应。
class MetingSearchOutcome {
  final List<Track> tracks;

  /// 实际返回结果的源（主源或换源后的源）。
  final MusicSource servedBy;

  /// 是否换过源。
  final bool fellBack;

  /// 主源失败/空结果的原因（换源后才有值）。
  final String? primaryNote;

  const MetingSearchOutcome({
    required this.tracks,
    required this.servedBy,
    this.fellBack = false,
    this.primaryNote,
  });
}

/// Meting 兼容接口客户端。接口约定（Meting-API 规范）：
/// GET {api}?server=netease&type=playlist&id={歌单ID} → 歌曲数组
/// GET {api}?server=netease&type=search&id={关键词}  → 歌曲数组
/// 数组元素 {title, author, pic, url, lrc}，其中 url/lrc 是接口自身的
/// 跳转地址（播放时由播放器跟随重定向拿真实文件）。
///
/// 实测过的返回格式变体（2026-12-08，见 music-fix-B 报告）：
/// - 标准数组：`[{title, author, pic, url, lrc}]`（文档写法）。
/// - 字段别名：实测的两个公开实例（qijieya / injahow 的 PHP 实现）返回的
///   是 `name` / `artist`，不是 `title` / `author`；解析时两者都认，
///   `title` 优先于 `name`，`author` 优先于 `artist`，`pic` 另认 `cover`。
/// - `{data: [...]}` 包裹：部分实现把数组包在 data 字段里，解包后解析。
/// - 单对象：`{title/name, ..., url}` 单首歌直接返回对象而非数组，按一首解析。
/// - 含 error 字段的伪成功：HTTP 200 + `{"error": "unknown playlist id"}`
///   或 `{"error": "unknown type"}`（无效歌单、接口不支持 search 时），
///   不是正常歌单，按失败抛 [MusicFailure]（badResponse），不再当空列表。
/// - url 为空的曲目：仍丢掉，但全部为空时抛 badResponse 说明原因；
///   部分为空时只丢掉空的，其余正常返回。
/// - url / pic 是 302 跳转地址：http 客户端默认跟随重定向，播放器拿真实文件。
class MetingClient {
  final MusicSource source;
  final http.Client _http;

  /// 最多请求次数（首次 + 重试）。默认 3；源体检传 2（失败最多重试 1 次）。
  final int maxAttempts;

  MetingClient(this.source, [http.Client? client, this.maxAttempts = _maxAttempts])
      : _http = client ?? http.Client();

  Uri _uri(String type, String id) {
    final base = Uri.parse(source.api);
    final params = Map<String, String>.from(base.queryParameters)
      ..['server'] = normalizeMusicServer(source.server)
      ..['type'] = type
      ..['id'] = id;
    return base.replace(queryParameters: params);
  }

  Future<List<Track>> playlist() async {
    if (source.playlistId.trim().isEmpty) return const [];
    return _fetch('playlist', source.playlistId.trim());
  }

  Future<List<Track>> search(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];
    return _fetch('search', kw);
  }

  /// 搜索 + 换源重试（只做搜索，歌单加载不换源）：
  /// 主源报错或返回空结果时，换 [fallbacks] 里的第一个其他 Meting 接口
  /// 再试一次（只换一次，不循环）。主源有结果时不换源；换源后仍无结果
  /// 返回空列表（不抛错，上层显示空态 + 换源提示）；主源与换源都报错时
  /// 抛错，消息里同时写清两个源的原因。结果里 [MetingSearchOutcome.servedBy]
  /// 标明是哪个接口返回的，曲目的 sourceKey 同样是该接口的 key。
  Future<MetingSearchOutcome> searchWithFallback(
    String keyword, {
    List<MusicSource> fallbacks = const [],
  }) async {
    final kw = keyword.trim();
    if (kw.isEmpty) {
      return MetingSearchOutcome(tracks: const [], servedBy: source);
    }
    var primaryFailed = false;
    String? primaryNote;
    try {
      final tracks = await search(kw);
      if (tracks.isNotEmpty) {
        return MetingSearchOutcome(tracks: tracks, servedBy: source);
      }
      primaryNote = '没有搜到结果';
    } on MusicFailure catch (e) {
      primaryFailed = true;
      primaryNote = e.message;
    }
    // 换源：第一个 key 不同、有接口地址的 Meting 源，只取一个。
    MusicSource? alt;
    for (final s in fallbacks) {
      if (s.key != source.key &&
          s.type == MusicSourceType.meting &&
          s.api.trim().isNotEmpty) {
        alt = s;
        break;
      }
    }
    if (alt == null) {
      if (primaryFailed) {
        // 能到这里主源一定报过错，primaryNote 已是其原因。
        throw MusicFailure(
          kind: MusicFailureKind.badResponse,
          sourceName: source.name,
          message: primaryNote,
        );
      }
      return MetingSearchOutcome(
        tracks: const [],
        servedBy: source,
        primaryNote: primaryNote,
      );
    }
    try {
      final tracks = await MetingClient(alt, _http).search(kw);
      return MetingSearchOutcome(
        tracks: tracks,
        servedBy: alt,
        fellBack: true,
        primaryNote: primaryNote,
      );
    } on MusicFailure catch (e) {
      throw MusicFailure(
        kind: MusicFailureKind.badResponse,
        sourceName: source.name,
        message: '${source.name}：$primaryNote；${alt.name}：${e.message}',
      );
    }
  }

  Future<List<Track>> _fetch(String type, String id) async {
    final bytes = await _getBytesWithRetry(
      _http,
      _uri(type, id),
      sourceName: source.name,
      maxAttempts: maxAttempts,
    );
    // 容忍个别坏字节；内容真坏时下面的 JSON 解析会按 badResponse 报错。
    final text = utf8
        .decode(bytes, allowMalformed: true)
        .replaceFirst('\uFEFF', '')
        .trimLeft();
    if (text.startsWith('<')) {
      // 返回了网页而不是 JSON：接口已下线/域名改作他用时都长这样。
      final hint = _htmlHint(text);
      throw MusicFailure(
        kind: MusicFailureKind.badResponse,
        sourceName: source.name,
        message: '返回了网页而不是 JSON'
            '${hint.isNotEmpty ? '（页面提示：$hint）' : ''}，'
            '接口可能已下线或域名已更换',
      );
    }
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      throw MusicFailure(
        kind: MusicFailureKind.badResponse,
        sourceName: source.name,
        message: '返回内容不是有效 JSON（开头：${_bodyPreview(text)}）',
      );
    }
    if (decoded is Map && decoded['error'] != null) {
      // HTTP 200 伪成功：无效歌单 / 接口不支持该 type 时的统一形态。
      throw MusicFailure(
        kind: MusicFailureKind.badResponse,
        sourceName: source.name,
        message: '接口返回错误：${decoded['error']}',
      );
    }
    if (decoded is Map &&
        !decoded.containsKey('data') &&
        !_looksLikeTrack(decoded)) {
      throw MusicFailure(
        kind: MusicFailureKind.badResponse,
        sourceName: source.name,
        message: '返回格式无法识别（字段：${decoded.keys.join('、')}），'
            '不是 Meting 兼容的歌曲数组',
      );
    }
    final result = parseDetailed(decoded, source.key);
    if (result.tracks.isEmpty && result.totalEntries > 0) {
      if (result.droppedEmptyUrl == result.totalEntries) {
        throw MusicFailure(
          kind: MusicFailureKind.badResponse,
          sourceName: source.name,
          message: '接口返回 ${result.totalEntries} 首曲目，'
              '但全部没有可播放地址（可能需要会员或版权受限）',
        );
      }
      // 其余情况（非对象条目等）丢完后为空：按空列表返回，上层显示空态。
    }
    return result.tracks;
  }

  static bool _looksLikeTrack(Map m) =>
      m.containsKey('title') ||
      m.containsKey('name') ||
      m.containsKey('url');

  Future<String> fetchLyrics(Track track) async {
    if (track.lrcUrl.isEmpty) return '';
    // 歌词是可选内容：失败（包括重试 3 次后仍失败）只返回空串，不抛错，
    // 不影响播放；请求头与重试口径与歌单请求一致。
    try {
      final bytes = await _getBytesWithRetry(
        _http,
        Uri.parse(track.lrcUrl),
        sourceName: source.name,
        timeout: const Duration(seconds: 15),
      );
      return utf8.decode(bytes, allowMalformed: true);
    } on MusicFailure {
      return '';
    } on Exception {
      return '';
    }
  }

  /// 解析 Meting 返回的歌曲数组（纯函数，供单测）。宽容版：非数组、
  /// 非对象、含 error 字段等无法解析的输入返回空列表；严格的报错
  /// （伪成功、格式无法识别）由 [_fetch] 在调用前处理。
  static List<Track> parseList(Object? json, String sourceKey) =>
      parseDetailed(json, sourceKey).tracks;

  /// 解析 Meting 返回值，附带丢弃统计。接受的形态：
  /// 数组、{data: [...]} 包裹、单曲目对象；字段认 title/name、
  /// author/artist、pic/cover 两套别名；url 为空的条目丢掉并计数。
  static MetingParseResult parseDetailed(Object? json, String sourceKey) {
    Object? raw = json;
    if (raw is Map && raw.containsKey('data')) raw = raw['data'];
    final items = <Map>[];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map) items.add(e);
      }
    } else if (raw is Map) {
      items.add(raw);
    }
    final out = <Track>[];
    var droppedEmptyUrl = 0;
    for (final e in items) {
      final url = e['url']?.toString() ?? '';
      if (url.isEmpty) {
        droppedEmptyUrl++;
        continue;
      }
      out.add(Track(
        title: (e['title'] ?? e['name'])?.toString() ?? '未知歌曲',
        artist: (e['author'] ?? e['artist'])?.toString() ?? '',
        pic: (e['pic'] ?? e['cover'])?.toString() ?? '',
        url: url,
        lrcUrl: e['lrc']?.toString() ?? '',
        sourceKey: sourceKey,
      ));
    }
    return MetingParseResult(
      tracks: out,
      totalEntries: items.length,
      droppedEmptyUrl: droppedEmptyUrl,
    );
  }
}

/// 单个 .m3u 播单拉取失败的原因（AudioSourceClient.loadDetailed 用）。
class AudioPlaylistFailure {
  /// 失败的 .m3u 地址。
  final String url;

  /// 可读原因（已含状态码/分类信息）。
  final String message;

  const AudioPlaylistFailure({required this.url, required this.message});

  @override
  String toString() => '$url：$message';
}

/// 音频直链源加载结果：曲目 + 逐个失败的播单清单。
class AudioLoadOutcome {
  final List<Track> tracks;

  /// 拉取失败的 .m3u 播单（直链行本身不发请求，不会进这里）。
  final List<AudioPlaylistFailure> failures;

  const AudioLoadOutcome({required this.tracks, required this.failures});
}

/// 音频直链源：把多行文本解析成曲目；行是 .m3u/.m3u8 时拉取并展开。
///
/// 失败不再静默：单个 .m3u 拉取失败（连接失败、404、返回网页、无曲目）
/// 记进 [AudioLoadOutcome.failures]；调用方（音乐页）据此展示原因。
/// 只有当一个曲目都没拿到、且确实有播单失败时，[load] 才抛 [MusicFailure]，
/// 让页面显示可读的整源失败原因，而不是一个空列表。
class AudioSourceClient {
  final http.Client _http;

  AudioSourceClient([http.Client? client]) : _http = client ?? http.Client();

  Future<List<Track>> load(MusicSource source) async {
    final outcome = await loadDetailed(source);
    if (outcome.tracks.isEmpty && outcome.failures.isNotEmpty) {
      throw MusicFailure(
        kind: MusicFailureKind.badResponse,
        sourceName: source.name,
        message: outcome.failures.map((f) => f.message).join('；'),
      );
    }
    return outcome.tracks;
  }

  Future<AudioLoadOutcome> loadDetailed(MusicSource source) async {
    final out = <Track>[];
    final failures = <AudioPlaylistFailure>[];
    for (final line in linesOf(source.urlsText)) {
      final lower = line.toLowerCase();
      if (lower.endsWith('.m3u') || lower.endsWith('.m3u8')) {
        final uri = Uri.tryParse(line);
        if (uri == null || !uri.hasScheme) {
          failures.add(AudioPlaylistFailure(
              url: line, message: '播单地址无效：$line'));
          continue;
        }
        List<int> bytes;
        try {
          bytes = await _getBytesWithRetry(
            _http,
            uri,
            sourceName: source.name,
            timeout: const Duration(seconds: 15),
          );
        } on MusicFailure catch (e) {
          failures.add(
              AudioPlaylistFailure(url: line, message: e.message));
          continue;
        }
        final text =
            utf8.decode(bytes, allowMalformed: true).trimLeft();
        if (text.startsWith('<')) {
          final hint = _htmlHint(text);
          failures.add(AudioPlaylistFailure(
            url: line,
            message: '播单返回了网页而不是播单文本'
                '${hint.isNotEmpty ? '（页面提示：$hint）' : ''}',
          ));
          continue;
        }
        final parsed = parseM3u(text, source.key, baseUri: uri);
        final tracks =
            await _expandNested(parsed, text, source, failures);
        if (tracks.isEmpty) {
          failures.add(AudioPlaylistFailure(
              url: line, message: '播单里没有可解析的曲目'));
          continue;
        }
        out.addAll(tracks);
      } else {
        out.add(Track(
          title: titleFromUrl(line),
          url: line,
          sourceKey: source.key,
        ));
      }
    }
    return AudioLoadOutcome(tracks: out, failures: failures);
  }

  static List<String> linesOf(String text) => text
      .split(RegExp(r'\r?\n'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty && !e.startsWith('#'))
      .toList();

  static String titleFromUrl(String url) {
    var name = url.split('/').last.split('?').first;
    try {
      name = Uri.decodeComponent(name);
    } catch (_) {}
    final dot = name.lastIndexOf('.');
    if (dot > 0) name = name.substring(0, dot);
    return name.isEmpty ? url : name;
  }

  /// #EXTINF 行的标题：取第一个不在双引号内的逗号之后的部分。
  /// 属性里可能带逗号（如 tvg-logo 的 URL），标题本身也可能带逗号；
  /// 只按引号外的第一个逗号切分，两边都不断错。
  static String? _extinfTitle(String line) {
    var inQuotes = false;
    for (var i = 0; i < line.length; i++) {
      final c = line[i];
      if (c == '"') {
        inQuotes = !inQuotes;
      } else if (c == ',' && !inQuotes) {
        return line.substring(i + 1).trim();
      }
    }
    return null;
  }

  /// 嵌套播单跟一层：普通播单里某行本身又是一个 .m3u/.m3u8 地址时，
  /// 拉取并展开它（相对地址按嵌套播单地址解析），只跟一层，不递归。
  /// 主播单（#EXT-X-STREAM-INF 多档）的各档地址本身就是可播流，
  /// 不往下跟。嵌套播单拉取/解析失败时该行丢掉并记进 [failures]。
  Future<List<Track>> _expandNested(
    List<Track> tracks,
    String parentText,
    MusicSource source,
    List<AudioPlaylistFailure> failures,
  ) async {
    if (isMasterPlaylist(parentText)) return tracks;
    final expanded = <Track>[];
    for (final t in tracks) {
      final lower = t.url.toLowerCase();
      if (!lower.endsWith('.m3u') && !lower.endsWith('.m3u8')) {
        expanded.add(t);
        continue;
      }
      final nestedUri = Uri.tryParse(t.url);
      if (nestedUri == null || !nestedUri.hasScheme) {
        failures.add(AudioPlaylistFailure(
            url: t.url, message: '嵌套播单地址无效：${t.url}'));
        continue;
      }
      List<int> bytes;
      try {
        bytes = await _getBytesWithRetry(
          _http,
          nestedUri,
          sourceName: source.name,
          timeout: const Duration(seconds: 15),
        );
      } on MusicFailure catch (e) {
        failures.add(AudioPlaylistFailure(
            url: t.url, message: '嵌套播单展开失败：${e.message}'));
        continue;
      }
      final nestedText =
          utf8.decode(bytes, allowMalformed: true).trimLeft();
      if (nestedText.startsWith('<')) {
        final hint = _htmlHint(nestedText);
        failures.add(AudioPlaylistFailure(
          url: t.url,
          message: '嵌套播单返回了网页而不是播单文本'
              '${hint.isNotEmpty ? '（页面提示：$hint）' : ''}',
        ));
        continue;
      }
      final nested =
          parseM3u(nestedText, source.key, baseUri: nestedUri);
      if (nested.isEmpty) {
        failures.add(AudioPlaylistFailure(
            url: t.url, message: '嵌套播单里没有可解析的曲目'));
        continue;
      }
      expanded.addAll(nested);
    }
    return expanded;
  }

  /// 是否主播单（多档变体）：含 #EXT-X-STREAM-INF 行。
  static bool isMasterPlaylist(String content) =>
      content.contains('#EXT-X-STREAM-INF');

  /// 解析 m3u 内容（#EXTINF 行给标题，下一行是地址）。
  ///
  /// 主播单：#EXT-X-STREAM-INF 行的下一行是某一档的地址，各档展开成
  /// 曲目，标题取该行的 RESOLUTION（无则取 BANDWIDTH 换算的 kbps，
  /// 都没有则取地址文件名）。相对地址按 [baseUri]（播单自身地址）
  /// 解析成绝对地址；不传 [baseUri] 时地址保持原样。
  static List<Track> parseM3u(String content, String sourceKey,
      {Uri? baseUri}) {
    final out = <Track>[];
    String? pendingTitle;
    String? pendingVariantTitle;
    for (final raw in content.split(RegExp(r'\r?\n'))) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXTINF')) {
        pendingTitle = _extinfTitle(line);
      } else if (line.startsWith('#EXT-X-STREAM-INF')) {
        pendingVariantTitle = _variantTitle(line);
      } else if (line.startsWith('#')) {
        continue;
      } else {
        final url =
            baseUri == null ? line : baseUri.resolve(line).toString();
        final title = pendingVariantTitle ?? pendingTitle;
        out.add(Track(
          title: (title == null || title.isEmpty)
              ? titleFromUrl(url)
              : title,
          url: url,
          sourceKey: sourceKey,
        ));
        pendingTitle = null;
        pendingVariantTitle = null;
      }
    }
    return out;
  }

  /// 主播单档位标题：优先 RESOLUTION（如 1280x720），其次 BANDWIDTH
  /// 换算 kbps（如 2000kbps），都没有返回 null（调用方取文件名）。
  static String? _variantTitle(String line) {
    final res =
        RegExp(r'RESOLUTION=(\d+x\d+)').firstMatch(line)?.group(1);
    if (res != null) return res;
    final bw = RegExp(r'BANDWIDTH=(\d+)').firstMatch(line)?.group(1);
    if (bw != null) {
      final n = int.tryParse(bw);
      if (n != null && n > 0) return '${n ~/ 1000}kbps';
    }
    return null;
  }
}

// ---------- LRC 歌词 ----------

class LrcLine {
  final Duration time;
  final String text;
  const LrcLine(this.time, this.text);
}

final _lrcTag = RegExp(r'\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]');

/// 解析 LRC 文本：一行可带多个时间标签；元信息标签（[ti:] 等）不匹配
/// 时间格式会被自然跳过。结果按时间排序。
List<LrcLine> parseLrc(String content) {
  final out = <LrcLine>[];
  for (final raw in content.split(RegExp(r'\r?\n'))) {
    final tags = _lrcTag.allMatches(raw).toList();
    if (tags.isEmpty) continue;
    final text = raw.replaceAll(_lrcTag, '').trim();
    for (final m in tags) {
      final min = int.parse(m.group(1)!);
      final sec = int.parse(m.group(2)!);
      var ms = 0;
      final frac = m.group(3);
      if (frac != null) {
        ms = int.parse(frac.padRight(3, '0').substring(0, 3));
      }
      out.add(LrcLine(
        Duration(minutes: min, seconds: sec, milliseconds: ms),
        text,
      ));
    }
  }
  out.sort((a, b) => a.time.compareTo(b.time));
  return out;
}

/// 当前播放位置对应的歌词行下标（最后一行 time <= pos），无则 -1。
int lrcIndexAt(List<LrcLine> lines, Duration pos) {
  var idx = -1;
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].time <= pos) {
      idx = i;
    } else {
      break;
    }
  }
  return idx;
}
