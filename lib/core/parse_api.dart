/// 通用解析接口调用层（TVBox 配置 parses 的二期接入）。
///
/// 背景：仓库配置里的 parses 之前只存名字（见 tvbox_config.dart），详情页
/// 拿到非直链播放页地址（如爱奇艺/腾讯视频页）时播不了。这一层按配置顺序
/// 逐个调用解析接口，把播放页地址换成可播直链。
///
/// 接口形态（先读了 8 份配置共 70 条 parses 的实际字段再定）：
/// - type 1（JSON 解析）与 type 4（自定义接口，按 JSON 尝试）：GET
///   `{url}{待解析地址}`（待解析地址 percent-encode 后拼接），返回 JSON
///   （`url` / `data.url` / `data` 本身是直链等形态）或纯文本直链；
/// - 302 跳转：Location 即直链；
/// - type 0（嗅探型，返回的是网页播放器页）、type 2（轮询型）、type 3
///   （聚合占位，url 是 Demo/Web）不是可直接调用的接口，跳过并记原因。
/// - ext.flag 是接口适用的平台标识（如 qiyi/youku）；传了线路标识且接口
///   有 flag 列表又都不匹配时跳过该接口。
///
/// 行为：单个接口超时 15 秒，失败就试下一个；全部失败返回失败清单
/// （每个接口名 + 可读原因），不静默失败，调用方决定降级策略。
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';

/// 一次解析尝试的结果（成功或失败的原因）。
class ParseAttempt {
  final String endpointName;
  final String detail;
  const ParseAttempt(this.endpointName, this.detail);
}

/// 一次解析调用的完整结果。
class ParseResult {
  /// 是否拿到了直链。
  final bool ok;

  /// 成功时的直链地址。
  final String? directUrl;

  /// 成功时用的接口名。
  final String? endpointName;

  /// 每个被试过/跳过的接口 + 原因（成功时为空）。
  final List<ParseAttempt> failures;

  const ParseResult({
    required this.ok,
    this.directUrl,
    this.endpointName,
    this.failures = const [],
  });

  /// 给用户看的一行原因（全部失败时用）。
  String get reason {
    if (ok) return '';
    if (failures.isEmpty) return '没有可用的解析接口';
    return failures.map((f) => '${f.endpointName}：${f.detail}').join('；');
  }
}

class ParseApi {
  final List<ParseEndpoint> endpoints;

  /// 可注入的 HTTP 客户端（测试时用 MockClient；不传则自建）。
  final http.Client _http;

  /// 单个接口超时（默认 15 秒）。
  final Duration timeout;

  ParseApi(
    this.endpoints, {
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 15),
  }) : _http = httpClient ?? http.Client();

  /// 是否已经是媒体直链（无需解析）。
  static bool isDirectMediaUrl(String url) {
    final u = url.toLowerCase();
    return u.contains('.m3u8') ||
        u.contains('.mp4') ||
        u.contains('.mkv') ||
        u.contains('.flv') ||
        u.contains('.avi') ||
        u.contains('.ts');
  }

  /// 按配置顺序逐个调用解析接口，把 [targetUrl]（播放页地址）换成直链。
  /// [flag] 是线路标识（如播放源名 qiyi/爱奇艺），用于 flag 过滤。
  Future<ParseResult> resolve(String targetUrl, {String? flag}) async {
    final failures = <ParseAttempt>[];
    for (final ep in endpoints) {
      if (ep.url.trim().isEmpty ||
          (!ep.url.startsWith('http://') &&
              !ep.url.startsWith('https://'))) {
        failures.add(ParseAttempt(ep.name, '接口地址无效'));
        continue;
      }
      if (ep.type == 3) {
        failures.add(ParseAttempt(ep.name, '聚合占位，非真实接口'));
        continue;
      }
      if (ep.type == 2) {
        failures.add(ParseAttempt(ep.name, '轮询型暂不支持'));
        continue;
      }
      if (ep.type == 0) {
        failures.add(ParseAttempt(ep.name, '嗅探型，需网页播放器'));
        continue;
      }
      if (!_flagMatches(ep.flags, flag)) {
        failures.add(ParseAttempt(ep.name, '不适用该线路'));
        continue;
      }
      final direct = await _tryEndpoint(ep, targetUrl, failures);
      if (direct != null) {
        return ParseResult(
          ok: true,
          directUrl: direct,
          endpointName: ep.name,
        );
      }
    }
    return ParseResult(ok: false, failures: failures);
  }

  bool _flagMatches(List<String> flags, String? flag) {
    if (flags.isEmpty) return true;
    final f = (flag ?? '').trim().toLowerCase();
    if (f.isEmpty) return true; // 线路未知时不做过滤，照常尝试
    for (final want in flags) {
      final w = want.trim().toLowerCase();
      if (w.isEmpty) continue;
      if (f.contains(w) || w.contains(f)) return true;
    }
    return false;
  }

  /// 调一个接口；成功返回直链，失败返回 null（原因追加到 [failures]）。
  Future<String?> _tryEndpoint(
    ParseEndpoint ep,
    String targetUrl,
    List<ParseAttempt> failures,
  ) async {
    final requestUrl = ep.url + Uri.encodeComponent(targetUrl);
    http.StreamedResponse resp;
    try {
      final req = http.Request('GET', Uri.parse(requestUrl));
      req.followRedirects = false;
      req.headers.addAll(ep.headers);
      resp = await _http.send(req).timeout(timeout);
    } on TimeoutException {
      failures.add(ParseAttempt(ep.name, '请求超时 ${timeout.inSeconds} 秒'));
      return null;
    } catch (e) {
      failures.add(ParseAttempt(ep.name, '网络错误：${_shortError(e)}'));
      return null;
    }
    // 302 跳转：Location 即直链。
    if (resp.statusCode >= 300 && resp.statusCode < 400) {
      final loc = _headerValue(resp.headers, 'location');
      if (loc != null && loc.isNotEmpty) {
        final direct = _resolveLocation(requestUrl, loc);
        if (_looksLikeUrl(direct)) return direct;
        failures.add(ParseAttempt(ep.name, '跳转地址无效：$loc'));
        return null;
      }
      failures.add(ParseAttempt(ep.name, 'HTTP ${resp.statusCode} 但无跳转地址'));
      return null;
    }
    List<int> bytes;
    try {
      bytes = await resp.stream.toBytes().timeout(timeout);
    } on TimeoutException {
      failures.add(ParseAttempt(ep.name, '读取响应超时'));
      return null;
    } catch (e) {
      failures.add(ParseAttempt(ep.name, '读取响应失败：${_shortError(e)}'));
      return null;
    }
    if (resp.statusCode != 200) {
      failures.add(ParseAttempt(ep.name, 'HTTP ${resp.statusCode}'));
      return null;
    }
    if (bytes.length > 1000000) {
      failures.add(ParseAttempt(ep.name, '返回内容过大（>${bytes.length} 字节）'));
      return null;
    }
    final body = utf8.decode(bytes, allowMalformed: true).trim();
    if (body.isEmpty) {
      failures.add(ParseAttempt(ep.name, '接口返回为空'));
      return null;
    }
    final fromJson = _extractFromJson(body);
    if (fromJson != null) return fromJson;
    if (_looksLikeUrl(body)) {
      // 纯文本直链（可能带引号/空白已 trim）。
      final cleaned = body.replaceAll(RegExp(r'''^["']|["']$'''), '').trim();
      if (_looksLikeUrl(cleaned)) return cleaned;
    }
    failures.add(ParseAttempt(
      ep.name,
      '接口返回无法识别（内容前 80 字：${body.length > 80 ? body.substring(0, 80) : body}）',
    ));
    return null;
  }

  String? _headerValue(Map<String, String> headers, String name) {
    for (final e in headers.entries) {
      if (e.key.toLowerCase() == name) return e.value;
    }
    return null;
  }

  String _resolveLocation(String requestUrl, String location) {
    if (location.startsWith('http://') || location.startsWith('https://')) {
      return location;
    }
    try {
      return Uri.parse(requestUrl).resolve(location).toString();
    } catch (_) {
      return location;
    }
  }

  bool _looksLikeUrl(String s) =>
      s.startsWith('http://') || s.startsWith('https://');

  /// 从 JSON 响应里找直链：顶层 url/playUrl/videoUrl/src，
  /// data.url / data.playUrl，data 本身是字符串直链，data[0].url。
  /// 不是 JSON 或找不到直链返回 null；JSON 里带错误信息时把信息记下来。
  String? _extractFromJson(String body) {
    dynamic decoded;
    try {
      decoded = jsonDecode(body);
    } catch (_) {
      return null;
    }
    if (decoded is String) {
      return _looksLikeUrl(decoded.trim()) ? decoded.trim() : null;
    }
    if (decoded is Map) {
      final m = decoded.cast<String, dynamic>();
      for (final key in const ['url', 'playUrl', 'videoUrl', 'src']) {
        final v = m[key];
        if (v is String && _looksLikeUrl(v.trim())) return v.trim();
      }
      final data = m['data'];
      if (data is String && _looksLikeUrl(data.trim())) return data.trim();
      if (data is Map) {
        final dm = data.cast<String, dynamic>();
        for (final key in const ['url', 'playUrl', 'videoUrl', 'src']) {
          final v = dm[key];
          if (v is String && _looksLikeUrl(v.trim())) return v.trim();
        }
      }
      if (data is List && data.isNotEmpty && data.first is Map) {
        final first = (data.first as Map).cast<String, dynamic>();
        for (final key in const ['url', 'playUrl', 'videoUrl', 'src']) {
          final v = first[key];
          if (v is String && _looksLikeUrl(v.trim())) return v.trim();
        }
      }
    }
    return null;
  }

  String _shortError(Object e) {
    final s = e.toString();
    return s.length > 120 ? s.substring(0, 120) : s;
  }
}
