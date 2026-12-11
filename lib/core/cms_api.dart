/// 苹果 CMS V10 接口客户端，JSON（type=1）与 XML（type=0）两种输出都支持。
/// 约定接口：
///   分类： {api}?ac=list
///   列表： {api}?ac=videolist&t={typeId}&pg={page}
///   搜索： {api}?ac=videolist&wd={keyword}&pg={page}
///   详情： {api}?ac=detail&ids={vodId}
/// 播放串：vod_play_from 以 $$$ 分隔线路，vod_play_url 同序，
/// 每线路内以 # 分隔集数，每集为「名称$地址」；XML 版在 <dd flag="线路"> 里。
///
/// 健壮性（2026-12-08，CMS 5 站复核后加）：
/// - 浏览器级请求头：UA + Accept + Accept-Language + Referer（api 的 origin）。
///   部分站点的 WAF 无 UA 时直接 403，有 UA 才放行，缺头不是可有可无的装饰。
/// - 有限重试：只对可重试失败（连接断开/超时、403、429、5xx）重试，最多 3 次；
///   404 与解析失败是确定性失败，不重试。
/// - 失败分类：所有失败都以 [CmsFailure] 抛出，带 kind（被拦截/接口不存在/
///   连接失败/服务器错误/返回异常）与可读原因；HTML 错误页会提取
///   <title>/<h1> 作提示（例如域名停放页、门户页），不再只报“不是 JSON 对象”。
///   上层（聚合搜索）可以按站展示失败原因，而不是静默丢站。
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import 'adult_filter.dart';
import 'models.dart';
import 'vod_client.dart';

class CmsPage {
  final List<VodItem> items;
  final int page;
  final int pageCount;
  final int total;

  const CmsPage({
    required this.items,
    required this.page,
    required this.pageCount,
    required this.total,
  });
}

/// CMS 站点失败的分类。kind 决定上层怎么展示、用户能做什么：
/// blocked=被 WAF 拦截/限流（稍后重试可能恢复）；notFound=接口不存在
/// （采集接口已下线）；unavailable=连不上（远端断开/超时，站点可能已下线）；
/// serverError=服务端 5xx；badResponse=返回了网页/非法 JSON/XML 或 code != 1。
enum CmsFailureKind { blocked, notFound, unavailable, serverError, badResponse }

class CmsFailure implements Exception {
  final CmsFailureKind kind;
  final String siteName;
  final String message;
  final int? statusCode;

  const CmsFailure({
    required this.kind,
    required this.siteName,
    required this.message,
    this.statusCode,
  });

  /// 一两个字的展示标签（搜索页“部分站点不可用”一行用）。
  String get shortLabel => switch (kind) {
        CmsFailureKind.blocked => '被拦截',
        CmsFailureKind.notFound => '接口不存在',
        CmsFailureKind.unavailable => '连接失败',
        CmsFailureKind.serverError => '服务器错误',
        CmsFailureKind.badResponse => '返回异常',
      };

  @override
  String toString() => '站点 $siteName：$message';
}

class CmsClient implements VodClient {
  @override
  final SiteConfig site;
  final http.Client _http;

  /// 最多请求次数（首次 + 重试）。默认 3（首次 + 2 次重试）；
  /// 源体检会把它下调到 2（失败最多重试 1 次），避免体检本身被重试拖慢。
  /// 非常量：clientFor 每次新建客户端，体检改的是本次新建的实例。
  int maxAttempts;

  CmsClient(this.site, [http.Client? client, this.maxAttempts = 3])
      : _http = client ?? http.Client();

  /// 重试退避：第 1 次重试前 300ms，第 2 次 800ms（再多按 800ms 计）。
  static const _retryDelays = [
    Duration(milliseconds: 300),
    Duration(milliseconds: 800),
  ];

  /// 可重试的状态码：WAF 间歇拦截（403）、限流（429）、服务端错误（5xx）。
  /// 404 不重试（接口确定不存在）；其他 4xx 也不重试。
  static bool _isRetryableStatus(int status) =>
      status == 403 || status == 429 || (status >= 500 && status <= 599);

  Map<String, String> get _headers {
    final headers = <String, String>{
      'User-Agent':
          'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36',
      'Accept': 'application/json, text/plain, */*',
      'Accept-Language': 'zh-CN,zh;q=0.9',
    };
    // Referer 取 api 的 origin（scheme + host）；api 解析失败时不带。
    try {
      final base = Uri.parse(site.api);
      if (base.host.isNotEmpty) {
        final port = base.hasPort ? ':${base.port}' : '';
        headers['Referer'] = '${base.scheme}://${base.host}$port/';
      }
    } catch (_) {}
    return headers;
  }

  CmsFailure _failureForStatus(int status) {
    if (status == 404) {
      return CmsFailure(
        kind: CmsFailureKind.notFound,
        siteName: site.name,
        message: '接口不存在（HTTP 404），该站点的采集接口可能已下线',
        statusCode: status,
      );
    }
    if (status == 403) {
      return CmsFailure(
        kind: CmsFailureKind.blocked,
        siteName: site.name,
        message: '请求被拦截（HTTP 403），站点 WAF 拦截或限流，稍后重试',
        statusCode: status,
      );
    }
    if (status == 429) {
      return CmsFailure(
        kind: CmsFailureKind.blocked,
        siteName: site.name,
        message: '请求被限流（HTTP 429），稍后重试',
        statusCode: status,
      );
    }
    if (status >= 500 && status <= 599) {
      return CmsFailure(
        kind: CmsFailureKind.serverError,
        siteName: site.name,
        message: '服务器错误（HTTP $status）',
        statusCode: status,
      );
    }
    return CmsFailure(
      kind: CmsFailureKind.badResponse,
      siteName: site.name,
      message: '请求失败（HTTP $status）',
      statusCode: status,
    );
  }

  static String _shortError(Object e) {
    final s = e.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    return s.length <= 120 ? s : '${s.substring(0, 120)}…';
  }

  Future<String> _getText(Map<String, String> params) async {
    final uri = _uri(params);
    Object? lastError;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        final resp = await _http
            .get(uri, headers: _headers)
            .timeout(const Duration(seconds: 20));
        if (resp.statusCode == 200) {
          // 容忍个别坏字节（否则一个坏字节就会让整站报“连接失败”）；
          // 内容真坏时 _getJson/_parseXml 会按 badResponse 报错。
          return utf8.decode(resp.bodyBytes, allowMalformed: true);
        }
        if (_isRetryableStatus(resp.statusCode) &&
            attempt < maxAttempts - 1) {
          await Future.delayed(
            _retryDelays[attempt < _retryDelays.length
                ? attempt
                : _retryDelays.length - 1],
          );
          continue;
        }
        throw _failureForStatus(resp.statusCode);
      } on CmsFailure {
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
    throw CmsFailure(
      kind: CmsFailureKind.unavailable,
      siteName: site.name,
      message: '多次连接失败（${_shortError(lastError ?? '未知错误')}），'
          '站点可能已下线或网络不通',
    );
  }

  Uri _uri(Map<String, String> params) {
    final base = Uri.parse(site.api);
    return base.replace(
      queryParameters: {...base.queryParameters, ...params},
    );
  }

  /// 从 HTML 错误页里提取 <title> 或 <h1> 作可读提示（域名停放页、门户页、
  /// WAF 拦截页都有这类标题）；提不到时返回空串。
  static String _htmlHint(String body) {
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

  static String _bodyPreview(String body) {
    final s = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    return s.length <= 100 ? s : '${s.substring(0, 100)}…';
  }

  Future<Map<String, dynamic>> _getJson(Map<String, String> params) async {
    final body = await _getText(params);
    final trimmed = body.replaceFirst(RegExp('^\uFEFF'), '').trimLeft();
    if (trimmed.startsWith('<')) {
      // 返回了网页而不是 JSON：域名停放/门户/WAF 页都长这样。
      final hint = _htmlHint(body);
      throw CmsFailure(
        kind: CmsFailureKind.badResponse,
        siteName: site.name,
        message: '返回了网页而不是 JSON'
            '${hint.isNotEmpty ? '（页面提示：$hint）' : ''}，'
            '接口可能已下线或域名已更换',
      );
    }
    Map<String, dynamic> decoded;
    try {
      final raw = jsonDecode(body);
      if (raw is! Map) {
        throw const FormatException('CMS 返回不是 JSON 对象');
      }
      decoded = raw.cast<String, dynamic>();
    } on FormatException {
      throw CmsFailure(
        kind: CmsFailureKind.badResponse,
        siteName: site.name,
        message: '返回内容不是有效 JSON（开头：${_bodyPreview(body)}）',
      );
    }
    // 苹果 CMS V10 约定 code=1 成功；code != 1 时 msg 就是错误原因，
    // 以前会被当成空列表静默处理。
    if (decoded.containsKey('code')) {
      final code = decoded['code'];
      if (code != 1 && code != '1') {
        final msg = (decoded['msg'] ?? '').toString().trim();
        throw CmsFailure(
          kind: CmsFailureKind.badResponse,
          siteName: site.name,
          message: '接口返回错误 code=$code${msg.isNotEmpty ? '：$msg' : ''}',
        );
      }
    }
    return decoded;
  }

  XmlDocument _parseXml(String body) {
    try {
      return XmlDocument.parse(body);
    } catch (e) {
      throw CmsFailure(
        kind: CmsFailureKind.badResponse,
        siteName: site.name,
        message: '返回的不是有效 XML（${_shortError(e)}）',
      );
    }
  }

  @override
  Future<List<VodClass>> classes() async {
    if (site.isCmsXml) {
      final doc = _parseXml(await _getText({'ac': 'list'}));
      final out = <VodClass>[];
      for (final ty in doc.findAllElements('ty')) {
        out.add(VodClass(ty.getAttribute('id') ?? '', ty.innerText.trim()));
      }
      return filterAdultClasses(out);
    }
    final j = await _getJson({'ac': 'list'});
    final out = <VodClass>[];
    final raw = j['class'];
    if (raw is List) {
      for (final c in raw) {
        if (c is Map) {
          out.add(VodClass(
            (c['type_id'] ?? '').toString(),
            (c['type_name'] ?? '').toString(),
          ));
        }
      }
    }
    return filterAdultClasses(out);
  }

  @override
  Future<CmsPage> videolist({String? typeId, String? keyword, int page = 1}) async {
    final params = <String, String>{
      'ac': 'videolist',
      'pg': page.toString(),
    };
    if (typeId != null && typeId.isNotEmpty) params['t'] = typeId;
    if (keyword != null && keyword.isNotEmpty) params['wd'] = keyword;
    if (site.isCmsXml) {
      final doc = _parseXml(await _getText(params));
      return _parseXmlPage(doc);
    }
    final j = await _getJson(params);
    return _parseJsonPage(j);
  }

  @override
  Future<CmsPage> search(String keyword, {int page = 1}) =>
      videolist(keyword: keyword, page: page);

  CmsPage _parseJsonPage(Map<String, dynamic> j) {
    final items = <VodItem>[];
    final raw = j['list'];
    if (raw is List) {
      for (final v in raw) {
        if (v is Map) {
          items.add(VodItem.fromCmsJson(site.key, v.cast<String, dynamic>()));
        }
      }
    }
    // 成人自动隐藏：列表进页面前先过一遍（源引擎/发现层统一口径）。
    final visible = filterAdultItems(items);
    return CmsPage(
      items: visible,
      page: int.tryParse((j['page'] ?? '1').toString()) ?? 1,
      pageCount: int.tryParse((j['pagecount'] ?? '1').toString()) ?? 1,
      total: int.tryParse((j['total'] ?? items.length.toString()).toString()) ??
          items.length,
    );
  }

  VodItem _xmlItem(XmlElement v) {
    String text(String tag) {
      final el = v.getElement(tag);
      return el == null ? '' : el.innerText.trim();
    }

    return VodItem(
      siteKey: site.key,
      id: text('id'),
      name: text('name'),
      pic: text('pic'),
      remarks: text('note'),
      year: text('year'),
      area: text('area'),
      typeName: text('type'),
    );
  }

  CmsPage _parseXmlPage(XmlDocument doc) {
    final items = <VodItem>[];
    for (final v in doc.findAllElements('video')) {
      items.add(_xmlItem(v));
    }
    final visible = filterAdultItems(items);
    var page = 1, pageCount = 1, total = visible.length;
    final listEls = doc.findAllElements('list');
    if (listEls.isNotEmpty) {
      final el = listEls.first;
      page = int.tryParse(el.getAttribute('page') ?? '') ?? 1;
      pageCount = int.tryParse(el.getAttribute('pagecount') ?? '') ?? 1;
      total = int.tryParse(el.getAttribute('recordcount') ?? '') ?? visible.length;
    }
    return CmsPage(items: visible, page: page, pageCount: pageCount, total: total);
  }

  /// 播放串解析（JSON/XML 共用）：from 以 $$$ 分线路，url 同序对应。
  static List<PlaySource> parsePlay(String fromRaw, String urlRaw) {
    final froms = fromRaw.isEmpty ? <String>[] : fromRaw.split(r'$$$');
    final urlGroups = urlRaw.isEmpty ? <String>[] : urlRaw.split(r'$$$');
    final sources = <PlaySource>[];
    for (var i = 0; i < urlGroups.length; i++) {
      final name = i < froms.length && froms[i].isNotEmpty ? froms[i] : '线路${i + 1}';
      final episodes = <Episode>[];
      for (final part in urlGroups[i].split('#')) {
        if (part.trim().isEmpty) continue;
        final idx = part.indexOf(r'$');
        if (idx < 0) {
          episodes.add(Episode('正片', part.trim()));
        } else {
          episodes.add(Episode(
            part.substring(0, idx),
            part.substring(idx + 1).trim(),
          ));
        }
      }
      if (episodes.isNotEmpty) sources.add(PlaySource(name, episodes));
    }
    return sources;
  }

  @override
  Future<VodDetail?> detail(String vodId) async {
    if (site.isCmsXml) {
      final doc = _parseXml(await _getText({'ac': 'detail', 'ids': vodId}));
      final videos = doc.findAllElements('video');
      if (videos.isEmpty) return null;
      final v = videos.first;
      final item = _xmlItem(v);
      if (isAdultItem(item)) return null;
      String text(String tag) {
        final el = v.getElement(tag);
        return el == null ? '' : el.innerText.trim();
      }

      final froms = <String>[];
      final urls = <String>[];
      for (final dd in v.findAllElements('dd')) {
        froms.add(dd.getAttribute('flag') ?? '');
        urls.add(dd.innerText.trim());
      }
      final sources = parsePlay(froms.join(r'$$$'), urls.join(r'$$$'));
      var content = text('des');
      content = content.replaceAll(RegExp(r'<[^>]*>'), '').trim();
      return VodDetail(
        item: item,
        content: content,
        actor: text('actor'),
        director: text('director'),
        sources: sources,
      );
    }

    final j = await _getJson({'ac': 'detail', 'ids': vodId});
    final raw = j['list'];
    if (raw is! List || raw.isEmpty) return null;
    final first = raw.first;
    if (first is! Map) return null;
    final v = first.cast<String, dynamic>();
    final item = VodItem.fromCmsJson(site.key, v);
    if (isAdultItem(
      item,
      actors: [(v['vod_actor'] ?? '').toString()],
      directors: [(v['vod_director'] ?? '').toString()],
    )) {
      return null;
    }
    final sources = parsePlay(
      (v['vod_play_from'] ?? '').toString(),
      (v['vod_play_url'] ?? '').toString(),
    );
    var content = (v['vod_content'] ?? '').toString();
    content = content.replaceAll(RegExp(r'<[^>]*>'), '').trim();
    return VodDetail(
      item: item,
      content: content,
      actor: (v['vod_actor'] ?? '').toString(),
      director: (v['vod_director'] ?? '').toString(),
      sources: sources,
    );
  }
}
