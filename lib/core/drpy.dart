/// drpy 站客户端（type=3、api 是 drpy 引擎脚本、规则在 ext 里）。
///
/// 不加载 drpy2.min.js：它是 ES module，还依赖宿主注入的同步全局
/// `req/local/pdfa/pdfh/pd`，QuickJS 里一个都没有（见 docs/js-spider.md）。
/// 这里只下载规则文件（site.ext），交给 `drpy_adapter.dart` 里的适配脚本，
/// 由它把规则翻译成 v1 `spider` 对象，再按 JsSpiderClient 同款映射
/// 落到 VodClient（classes/videolist/search/detail，播放串走 CmsClient.parsePlay）。
///
/// 相对路径：TvBoxConfigParser.parse 时已按仓库配置地址把 ext 展开成绝对地址；
/// 粘贴 JSON 导入的仓库没有 baseUrl，相对 ext 会在这里明确报错。
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'adult_filter.dart';
import 'cms_api.dart' show CmsClient, CmsPage;
import 'drpy_adapter.dart';
import 'js_engine.dart' show createJsEngine;
import 'js_spider.dart' show JsEngine;
import 'models.dart';
import 'vod_client.dart';

class DrpySpiderClient implements VodClient {
  @override
  final SiteConfig site;
  final http.Client _http;
  final JsEngine Function() _engineFactory;
  JsEngine? _engine;
  Future<void>? _loading;

  DrpySpiderClient(
    this.site, {
    http.Client? httpClient,
    JsEngine Function()? engineFactory,
  })  : _http = httpClient ?? http.Client(),
        _engineFactory = engineFactory ?? (() => createJsEngine(httpClient));

  /// 规则文件可能是 base64+gzip 压缩的（如 chitue 腾腾视频的 TXSP.js，
  /// 文件本身是 base64 文本，解码后是 gzip 流）。
  /// 检测：内容里没有 `var rule` 且 base64 解码后是 gzip 魔数（0x1f 0x8b）；
  /// 原始 gzip 字节也直接处理。解不开就原样返回，让 init 按原逻辑报错。
  static String decodeRuleText(List<int> bytes) {
    if (bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
      final plain = _gunzipBytes(bytes);
      if (plain != null) return utf8.decode(plain, allowMalformed: true);
    }
    final text = utf8.decode(bytes, allowMalformed: true);
    if (text.contains('var rule')) return text;
    final trimmed = text.trim();
    if (trimmed.length < 100) return text;
    if (!RegExp(r'^[A-Za-z0-9+/=\s]+$').hasMatch(trimmed)) return text;
    try {
      final raw = base64Decode(trimmed.replaceAll(RegExp(r'\s+'), ''));
      if (raw.length >= 2 && raw[0] == 0x1f && raw[1] == 0x8b) {
        final plain = _gunzipBytes(raw);
        if (plain != null) return utf8.decode(plain, allowMalformed: true);
      }
    } catch (_) {}
    return text;
  }

  Future<void> _ensureLoaded() {
    return _loading ??= () async {
      final ruleUrl = site.ext.trim();
      if (ruleUrl.isEmpty) {
        throw Exception('drpy 站 ${site.name} 缺少规则地址（ext 为空）');
      }
      if (!ruleUrl.startsWith('http://') &&
          !ruleUrl.startsWith('https://')) {
        throw Exception(
            'drpy 站 ${site.name} 的规则地址是相对路径（$ruleUrl），'
            '请用配置地址导入仓库，让解析器按仓库地址展开，或把 ext 改成绝对地址');
      }
      final resp = await _http
          .get(Uri.parse(ruleUrl))
          .timeout(const Duration(seconds: 25));
      if (resp.statusCode != 200) {
        throw Exception('drpy 规则下载失败：HTTP ${resp.statusCode}（$ruleUrl）');
      }
      final engine = _engineFactory();
      await engine.load(drpyAdapterJs);
      _engine = engine;
      try {
        await engine.call('init', [decodeRuleText(resp.bodyBytes)]);
      } catch (e) {
        throw Exception('drpy 规则 ${site.name} 加载失败：$e');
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
      total: int.tryParse((j['total'] ?? items.length.toString()).toString()) ??
          items.length,
    );
  }

  @override
  Future<List<VodClass>> classes() async {
    // home(false)：只要分类，不拉首页推荐。
    final home = _asMap(await _call('home', [false]));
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
  Future<CmsPage> videolist(
      {String? typeId, String? keyword, int page = 1}) async {
    if (keyword != null && keyword.isNotEmpty) {
      return _pageOf(_asMap(await _call('search', [keyword, page])));
    }
    if (typeId != null && typeId.isNotEmpty) {
      return _pageOf(_asMap(await _call('category', [typeId, page])));
    }
    final home = _asMap(await _call('home', [true]));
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
    // 剧集地址不是直链时，逐个问 spider 的 play()（即规则的 lazy）换真实地址（上限 60 个）。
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
            // 没有 lazy 或 lazy 失败就原样保留，播放时再由嗅探/直连兜底。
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

/// 最小 gzip 解压（纯 Dart，不引 dart:io——drpy.dart 要能在 Web 端编译）。
/// 只支持单个 gzip member 的 deflate 流；解不开返回 null，调用方回落原文。
List<int>? _gunzipBytes(List<int> bytes) {
  try {
    return _GunzipReader(bytes).decode();
  } catch (_) {
    return null;
  }
}

class _GunzipReader {
  final List<int> _b;
  int _pos = 0;
  int _bitBuf = 0;
  int _bitCnt = 0;

  _GunzipReader(this._b);

  List<int> decode() {
    if (_b.length < 18) throw const FormatException('gzip 太短');
    if (_b[0] != 0x1f || _b[1] != 0x8b || _b[2] != 8) {
      throw const FormatException('不是 gzip');
    }
    final flags = _b[3];
    _pos = 10;
    if (flags & 0x04 != 0) {
      final xlen = _b[_pos] | (_b[_pos + 1] << 8);
      _pos += 2 + xlen;
    }
    if (flags & 0x08 != 0) {
      while (_b[_pos] != 0) {
        _pos++;
      }
      _pos++;
    }
    if (flags & 0x10 != 0) {
      while (_b[_pos] != 0) {
        _pos++;
      }
      _pos++;
    }
    if (flags & 0x02 != 0) _pos += 2;
    return _inflate();
  }

  int _bits(int n) {
    while (_bitCnt < n) {
      _bitBuf |= _b[_pos++] << _bitCnt;
      _bitCnt += 8;
    }
    final v = _bitBuf & ((1 << n) - 1);
    _bitBuf >>= n;
    _bitCnt -= n;
    return v;
  }

  void _alignByte() {
    _bitBuf = 0;
    _bitCnt = 0;
  }

  List<int> _inflate() {
    final out = <int>[];
    while (true) {
      final finalBlock = _bits(1);
      final type = _bits(2);
      if (type == 0) {
        _alignByte();
        final len = _b[_pos] | (_b[_pos + 1] << 8);
        _pos += 4;
        out.addAll(_b.sublist(_pos, _pos + len));
        _pos += len;
      } else {
        late _Huffman lit;
        late _Huffman dist;
        if (type == 1) {
          lit = _Huffman.fixedLit();
          dist = _Huffman.fixedDist();
        } else if (type == 2) {
          final hlit = _bits(5) + 257;
          final hdist = _bits(5) + 1;
          final hclen = _bits(4) + 4;
          const order = [
            16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15
          ];
          final clLens = List<int>.filled(19, 0);
          for (var i = 0; i < hclen; i++) {
            clLens[order[i]] = _bits(3);
          }
          final cl = _Huffman(clLens);
          final lens = List<int>.filled(hlit + hdist, 0);
          var i = 0;
          while (i < hlit + hdist) {
            final sym = cl.decode(this);
            if (sym < 16) {
              lens[i++] = sym;
            } else if (sym == 16) {
              final rep = _bits(2) + 3;
              final prev = lens[i - 1];
              for (var k = 0; k < rep; k++) {
                lens[i++] = prev;
              }
            } else if (sym == 17) {
              i += _bits(3) + 3;
            } else {
              i += _bits(7) + 11;
            }
          }
          lit = _Huffman(lens.sublist(0, hlit));
          dist = _Huffman(lens.sublist(hlit));
        } else {
          throw const FormatException('deflate 类型错误');
        }
        while (true) {
          final sym = lit.decode(this);
          if (sym < 256) {
            out.add(sym);
          } else if (sym == 256) {
            break;
          } else {
            final li = sym - 257;
            final length = _lengthBase[li] + _bits(_lengthExtra[li]);
            final dsym = dist.decode(this);
            final d = _distBase[dsym] + _bits(_distExtra[dsym]);
            var from = out.length - d;
            for (var k = 0; k < length; k++) {
              out.add(out[from++]);
            }
          }
        }
      }
      if (finalBlock == 1) break;
    }
    return out;
  }

  static const _lengthBase = [
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
  ];
  static const _lengthExtra = [
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
  ];
  static const _distBase = [
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193,
    12289, 16385, 24577
  ];
  static const _distExtra = [
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
    7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
  ];
}

/// 规范 Huffman 码表（按码长分组、组内按符号升序，与 deflate 规范一致）。
class _Huffman {
  final List<int> _counts;
  final List<int> _symbols;

  _Huffman(List<int> lengths)
      : _counts = _countsFor(lengths),
        _symbols = _build(lengths, _countsFor(lengths));

  static List<int> _countsFor(List<int> lengths) {
    final counts = List<int>.filled(16, 0);
    for (final l in lengths) {
      if (l > 15) throw const FormatException('Huffman 码长超限');
      if (l != 0) counts[l]++;
    }
    return counts;
  }

  static List<int> _build(List<int> lengths, List<int> counts) {
    var total = 0;
    for (var i = 1; i < 16; i++) {
      total += counts[i];
    }
    final offs = List<int>.filled(16, 0);
    for (var i = 1; i < 16; i++) {
      offs[i] = offs[i - 1] + counts[i - 1];
    }
    final symbols = List<int>.filled(total, 0);
    for (var i = 0; i < lengths.length; i++) {
      final l = lengths[i];
      if (l != 0) symbols[offs[l]++] = i;
    }
    return symbols;
  }

  factory _Huffman.fixedLit() {
    final lens = List<int>.filled(288, 8);
    for (var i = 144; i < 256; i++) {
      lens[i] = 9;
    }
    for (var i = 256; i < 280; i++) {
      lens[i] = 7;
    }
    return _Huffman(lens);
  }

  factory _Huffman.fixedDist() => _Huffman(List<int>.filled(30, 5));

  int decode(_GunzipReader r) {
    var code = 0;
    var first = 0;
    var index = 0;
    for (var len = 1; len < 16; len++) {
      code |= r._bits(1);
      final count = _counts[len];
      if (code - first < count) return _symbols[index + (code - first)];
      index += count;
      first = (first + count) << 1;
      code <<= 1;
    }
    throw const FormatException('Huffman 解码失败');
  }
}
