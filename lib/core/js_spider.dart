/// JS Spider（type=3、api 以 .js 结尾）：脚本在 QuickJS 沙箱里运行，
/// 影视仓 JS Spider 协议 v1（异步版）：
///   脚本定义全局对象 spider（或同名全局函数），方法均为 async：
///     init(ext)                    可选，ext 为站点 ext 配置串
///     home()                       -> {class:[{type_id,type_name}], list:[vod...]}
///     category(tid, pg)            -> {list:[vod...], page, pagecount, total}
///     search(wd, pg)               -> 同 category
///     detail(id)                   -> {list:[vod（含 vod_play_from/vod_play_url）]}
///     play(flag, id)               -> {parse:0, url:"真实地址"}（可选）
///   vod 字段与苹果 CMS V10 相同（vod_id/vod_name/vod_pic/...）。
///   宿主 API：await fv.fetch(url, {method, headers, body})
///             -> {status, text, json()}；fv.log(msg)。
/// 与 drpy 的同步 req() 协议不兼容（沙箱桥是异步的），这是有意的取舍。
library;

import 'dart:convert';

import 'js_engine.dart';
import 'package:http/http.dart' as http;

import 'adult_filter.dart';
import 'cms_api.dart' show CmsClient, CmsPage;
import 'models.dart';
import 'vod_client.dart';

/// JS 引擎抽象：QuickJS 实现在下方，单测用假引擎替换。
abstract class JsEngine {
  Future<void> load(String code);
  Future<Object?> call(String fn, List<Object?> args);
  void dispose();
}

/// JS Spider 客户端：脚本按 api 地址拉取一次并缓存，方法结果按 CMS 形状映射。
class JsSpiderClient implements VodClient {
  @override
  final SiteConfig site;
  final http.Client _http;
  final JsEngine Function() _engineFactory;
  JsEngine? _engine;
  Future<void>? _loading;

  JsSpiderClient(
    this.site, {
    http.Client? httpClient,
    JsEngine Function()? engineFactory,
  })  : _http = httpClient ?? http.Client(),
        _engineFactory = engineFactory ?? (() => createJsEngine(httpClient));

  Future<void> _ensureLoaded() {
    return _loading ??= () async {
      final resp = await _http
          .get(Uri.parse(site.api))
          .timeout(const Duration(seconds: 25));
      if (resp.statusCode != 200) {
        throw Exception('Spider 脚本下载失败：HTTP ${resp.statusCode}');
      }
      final engine = _engineFactory();
      await engine.load(utf8.decode(resp.bodyBytes, allowMalformed: true));
      _engine = engine;
      if (site.ext.isNotEmpty) {
        try {
          await engine.call('init', [site.ext]);
        } catch (_) {
          // init 可选，失败不阻断（有些脚本没有 init）。
        }
      }
    }();
  }

  Future<Object?> _call(String fn, List<Object?> args) async {
    await _ensureLoaded();
    return _engine!.call(fn, args);
  }

  Map<String, dynamic> _asMap(Object? v) =>
      v is Map ? v.cast<String, dynamic>() : <String, dynamic>{};

  List<VodItem> _itemsOf(Map<String, dynamic> j) {
    final out = <VodItem>[];
    final raw = j['list'];
    if (raw is List) {
      for (final v in raw) {
        if (v is Map) {
          out.add(VodItem.fromCmsJson(site.key, v.cast<String, dynamic>()));
        }
      }
    }
    return filterAdultItems(out);
  }

  CmsPage _pageOf(Map<String, dynamic> j) {
    final items = _itemsOf(j);
    return CmsPage(
      items: items,
      page: int.tryParse((j['page'] ?? '1').toString()) ?? 1,
      pageCount: int.tryParse((j['pagecount'] ?? '1').toString()) ?? 1,
      total: int.tryParse((j['total'] ?? items.length).toString()) ??
          items.length,
    );
  }

  @override
  Future<List<VodClass>> classes() async {
    final home = _asMap(await _call('home', []));
    final out = <VodClass>[];
    final raw = home['class'];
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
    if (keyword != null && keyword.isNotEmpty) {
      return _pageOf(_asMap(await _call('search', [keyword, page])));
    }
    if (typeId != null && typeId.isNotEmpty) {
      return _pageOf(_asMap(await _call('category', [typeId, page])));
    }
    final home = _asMap(await _call('home', []));
    if (home['list'] is List) return _pageOf(home);
    return _pageOf(_asMap(await _call('category', ['', page])));
  }

  @override
  Future<CmsPage> search(String keyword, {int page = 1}) =>
      videolist(keyword: keyword, page: page);

  bool _looksDirect(String url) {
    final u = url.toLowerCase();
    return u.contains('.m3u8') || u.contains('.mp4') || u.contains('.flv');
  }

  @override
  Future<VodDetail?> detail(String vodId) async {
    final j = _asMap(await _call('detail', [vodId]));
    final raw = j['list'];
    if (raw is! List || raw.isEmpty) return null;
    final first = raw.first;
    if (first is! Map) return null;
    final v = first.cast<String, dynamic>();
    final item = VodItem.fromCmsJson(site.key, v);
    var sources = CmsClient.parsePlay(
      (v['vod_play_from'] ?? '').toString(),
      (v['vod_play_url'] ?? '').toString(),
    );
    // 剧集地址不是直链时，逐个问 spider 的 play() 换真实地址（上限 60 个）。
    var budget = 60;
    final resolved = <PlaySource>[];
    for (final src in sources) {
      final eps = <Episode>[];
      for (final ep in src.episodes) {
        if (budget > 0 && !_looksDirect(ep.url)) {
          budget--;
          try {
            final r = _asMap(await _call('play', [src.name, ep.url]));
            final real = (r['url'] ?? '').toString();
            eps.add(Episode(ep.name, real.isNotEmpty ? real : ep.url));
            continue;
          } catch (_) {
            // 没有 play() 就原样保留，播放时再由嗅探/直连兜底。
          }
        }
        eps.add(ep);
      }
      resolved.add(PlaySource(src.name, eps));
    }
    sources = resolved;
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
