/// 影视仓 MVP 核心数据模型。空壳设计：应用不内置任何源，
/// 所有站点都来自用户填入的 TVBox 配置 / CMS 接口 / 网站规则。
library;

/// 一个站点（TVBox 配置里的 sites[] 一项，或用户手动添加的 CMS 站）。
class SiteConfig {
  final String key;
  final String name;

  /// TVBox type：0=XML CMS，1=JSON CMS，3=Spider(JAR/JS/Py)，4=扩展型。
  /// MVP 支持 1（JSON CMS）；0 在二期补 XML 解析；3 仅安卓端可跑 JAR，
  /// 跨端走 JS Spider（二期 QuickJS）。
  final int type;
  final String api;
  final bool searchable;
  final String ext;

  /// 仓库配置地址（TvBoxConfigParser.parse 传入的 baseUrl）。
  /// 站点的相对 api/ext 已在解析时按它展开；手动添加的站点为空。
  final String baseUrl;

  /// 所属仓库的解析接口（TVBox 配置 parses[]，见 parse_api.dart）。
  /// 仓库级数据，这里是解析器随站点附带的副本——SourceEngine 只从站点
  /// 列表构建，解析接口要经过站点才能到达播放管线；不进 toJson（否则
  /// 每个站点都重复存一份），由 SavedWarehouse.fromJson 从 config.parses
  /// 重新挂上。
  final List<ParseEndpoint> parses;

  const SiteConfig({
    required this.key,
    required this.name,
    required this.type,
    required this.api,
    this.searchable = true,
    this.ext = '',
    this.baseUrl = '',
    this.parses = const [],
  });

  bool get isCmsJson => type == 1;
  bool get isCmsXml => type == 0;

  /// 网站规则站：本应用自定义约定——type=4、api=站点根地址、ext=WebRule 的 JSON。
  bool get isWebRule => type == 4;

  /// JS Spider 站：type=3 且 api 指向 .js 脚本（QuickJS 沙箱运行）。
  /// type=3 的 .jar 是安卓原生 Spider，本应用不接入（无原生桥）。
  bool get isJsSpider => type == 3 && api.toLowerCase().endsWith('.js');

  /// drpy 站：JS Spider 的一种，api 是 drpy 引擎脚本（如 drpy2.min.js），
  /// 真正的规则在 ext（相对/绝对路径的规则 .js 文件）里。
  /// 走 DrpySpiderClient + drpy 适配层，不走 v1 spider，更不加载 drpy2.min.js。
  bool get isDrpy {
    if (!isJsSpider) return false;
    final file = api.toLowerCase().split('/').last;
    if (file.contains('drpy')) return true;
    return ext.trim().toLowerCase().endsWith('.js');
  }

  /// 引擎可直接接入的站点（CMS JSON/XML、网站规则、JS Spider）。
  bool get isSupported => isCmsJson || isCmsXml || isWebRule || isJsSpider;

  factory SiteConfig.fromJson(
    Map<String, dynamic> j, {
    List<ParseEndpoint> parses = const [],
  }) {
    return SiteConfig(
      key: (j['key'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
      type: int.tryParse((j['type'] ?? '1').toString()) ?? 1,
      api: (j['api'] ?? '').toString(),
      searchable: (j['searchable'] ?? 1).toString() != '0',
      ext: j['ext'] is String ? j['ext'] as String : '',
      baseUrl: (j['baseUrl'] ?? '').toString(),
      parses: parses,
    );
  }

  Map<String, dynamic> toJson() => {
    'key': key,
    'name': name,
    'type': type,
    'api': api,
    'searchable': searchable ? 1 : 0,
    'ext': ext,
    'baseUrl': baseUrl,
  };
}

/// TVBox 配置 parses[] 的一条解析接口（调用层见 parse_api.dart）。
class ParseEndpoint {
  final String name;

  /// TVBox 解析类型：0=嗅探型（网页播放器页，需 WebView）、1=JSON 解析、
  /// 2=轮询型、3=聚合占位（Demo/Web，非真实接口）、4=自定义接口（按 JSON 尝试）。
  final int type;
  final String url;

  /// 请求头（配置里顶层 header 与 ext.header 合并，ext 优先）。
  final Map<String, String> headers;

  /// 适用的平台标识（如 qiyi/youku）；空表示不限线路。
  final List<String> flags;

  const ParseEndpoint({
    required this.name,
    required this.type,
    required this.url,
    this.headers = const {},
    this.flags = const [],
  });

  factory ParseEndpoint.fromJson(Map<String, dynamic> j) {
    final headers = <String, String>{};
    final rawHeaders = j['headers'];
    if (rawHeaders is Map) {
      rawHeaders.forEach((k, v) => headers[k.toString()] = v.toString());
    }
    return ParseEndpoint(
      name: (j['name'] ?? '').toString(),
      type: int.tryParse((j['type'] ?? '1').toString()) ?? 1,
      url: (j['url'] ?? '').toString(),
      headers: headers,
      flags: ((j['flags'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(),
    );
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'type': type,
    'url': url,
    'headers': headers,
    'flags': flags,
  };
}

/// 一个直播源（TVBox 配置 lives[] 一项，或用户手动添加）。
class LiveSource {
  final String name;
  final String url;

  /// XMLTV 节目单地址（可空）。
  final String epg;

  const LiveSource({required this.name, required this.url, this.epg = ''});

  Map<String, dynamic> toJson() => {'name': name, 'url': url, 'epg': epg};

  factory LiveSource.fromJson(Map<String, dynamic> j) => LiveSource(
    name: (j['name'] ?? '').toString(),
    url: (j['url'] ?? '').toString(),
    epg: (j['epg'] ?? '').toString(),
  );
}

/// 网站规则（Kazumi 式 CSS 选择器规则，把普通影视网站变成一个「站点」）。
/// searchUrl / homeUrl 可为相对路径（相对 baseUrl），{wd}=关键词，{pg}=页码。
class WebRule {
  final String name;
  final String baseUrl;
  final String searchUrl;
  final String homeUrl;
  final String listSelector;
  final String nameSelector;
  final String picSelector;
  final String linkSelector;
  final String remarksSelector;

  /// 详情页里选集链接的选择器（取 a 的 href 与文本）。
  final String episodeSelector;
  final String playFrom;

  const WebRule({
    required this.name,
    required this.baseUrl,
    this.searchUrl = '',
    this.homeUrl = '',
    this.listSelector = '',
    this.nameSelector = '',
    this.picSelector = 'img',
    this.linkSelector = 'a',
    this.remarksSelector = '',
    this.episodeSelector = '',
    this.playFrom = '默认线路',
  });

  Map<String, dynamic> toJson() => {
    'name': name,
    'baseUrl': baseUrl,
    'searchUrl': searchUrl,
    'homeUrl': homeUrl,
    'listSelector': listSelector,
    'nameSelector': nameSelector,
    'picSelector': picSelector,
    'linkSelector': linkSelector,
    'remarksSelector': remarksSelector,
    'episodeSelector': episodeSelector,
    'playFrom': playFrom,
  };

  factory WebRule.fromJson(Map<String, dynamic> j) => WebRule(
    name: (j['name'] ?? '').toString(),
    baseUrl: (j['baseUrl'] ?? '').toString(),
    searchUrl: (j['searchUrl'] ?? '').toString(),
    homeUrl: (j['homeUrl'] ?? '').toString(),
    listSelector: (j['listSelector'] ?? '').toString(),
    nameSelector: (j['nameSelector'] ?? '').toString(),
    picSelector: (j['picSelector'] ?? 'img').toString(),
    linkSelector: (j['linkSelector'] ?? 'a').toString(),
    remarksSelector: (j['remarksSelector'] ?? '').toString(),
    episodeSelector: (j['episodeSelector'] ?? '').toString(),
    playFrom: (j['playFrom'] ?? '默认线路').toString(),
  );
}

/// 一份 TVBox 配置（一个「仓」）。
class WarehouseConfig {
  final String spider;
  final List<SiteConfig> sites;
  final List<String> parseNames;

  /// 解析接口全量（TVBox 配置 parses[]，调用层见 parse_api.dart）。
  final List<ParseEndpoint> parses;

  /// 配置自带的广告域名黑名单（TVBox 的 ads 字段），去广告第一层要用。
  final List<String> ads;
  final List<LiveSource> lives;

  const WarehouseConfig({
    this.spider = '',
    this.sites = const [],
    this.parseNames = const [],
    this.parses = const [],
    this.ads = const [],
    this.lives = const [],
  });

  int get liveCount => lives.length;

  List<SiteConfig> get cmsSites => sites.where((s) => s.isCmsJson).toList();
}

/// 标签解析：CMS 的 vod_tag / vod_class 是逗号类分隔的题材标签串，
/// 统一拆成列表（去重、限长、最多 8 个）。
List<String> parseTagString(String raw) {
  final out = <String>[];
  for (final part in raw.split(RegExp(r'[,，、/;；]'))) {
    final t = part.trim();
    if (t.isEmpty || t.length > 24 || out.contains(t)) continue;
    out.add(t);
    if (out.length >= 8) break;
  }
  return out;
}

/// 收藏分组（v17）：watching 在追 / want 想看 / done 已看完。
/// 只用这三个固定分组，不做自由标签（见 recommend.dart 顶部的取舍说明）。
class FavoriteGroup {
  static const watching = 'watching';
  static const want = 'want';
  static const done = 'done';

  static const all = [watching, want, done];

  static String label(String group) => switch (group) {
    watching => '在追',
    done => '已看完',
    _ => '想看',
  };

  /// 归一化：未知/空/旧数据缺字段一律落到想看。
  static String normalize(String? group) =>
      all.contains(group) ? group! : want;
}

/// 影视条目（列表/搜索结果）。
class VodItem {
  final String siteKey;
  final String id;
  final String name;
  final String pic;
  final String remarks;
  final String year;
  final String area;
  final String typeName;

  /// 题材标签（来自 CMS vod_tag / vod_class），详情页可点搜。
  final List<String> tags;

  /// 收藏分组（v17，见 [FavoriteGroup]）：只在收藏里有意义，
  /// 列表/搜索结果里为空串；旧数据无此字段时读出来也是空串，
  /// 用 [FavoriteGroup.normalize] 时落到想看。
  final String group;

  const VodItem({
    required this.siteKey,
    required this.id,
    required this.name,
    this.pic = '',
    this.remarks = '',
    this.year = '',
    this.area = '',
    this.typeName = '',
    this.tags = const [],
    this.group = '',
  });

  VodItem copyWith({String? group}) => VodItem(
    siteKey: siteKey,
    id: id,
    name: name,
    pic: pic,
    remarks: remarks,
    year: year,
    area: area,
    typeName: typeName,
    tags: tags,
    group: group ?? this.group,
  );

  factory VodItem.fromCmsJson(String siteKey, Map<String, dynamic> j) {
    final tags = <String>[
      ...parseTagString((j['vod_tag'] ?? '').toString()),
      ...parseTagString((j['vod_class'] ?? '').toString()),
    ];
    return VodItem(
      siteKey: siteKey,
      id: (j['vod_id'] ?? '').toString(),
      name: (j['vod_name'] ?? '').toString(),
      pic: (j['vod_pic'] ?? '').toString(),
      remarks: (j['vod_remarks'] ?? '').toString(),
      year: (j['vod_year'] ?? '').toString(),
      area: (j['vod_area'] ?? '').toString(),
      typeName: (j['type_name'] ?? '').toString(),
      tags: tags.toSet().toList(),
    );
  }

  Map<String, dynamic> toJson() => {
    'siteKey': siteKey,
    'id': id,
    'name': name,
    'pic': pic,
    'remarks': remarks,
    'year': year,
    'area': area,
    'typeName': typeName,
    'tags': tags,
    'group': group,
  };

  factory VodItem.fromStoredJson(Map<String, dynamic> j) {
    return VodItem(
      siteKey: (j['siteKey'] ?? '').toString(),
      id: (j['id'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
      pic: (j['pic'] ?? '').toString(),
      remarks: (j['remarks'] ?? '').toString(),
      year: (j['year'] ?? '').toString(),
      area: (j['area'] ?? '').toString(),
      typeName: (j['typeName'] ?? '').toString(),
      tags: ((j['tags'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(),
      // 旧数据无 group 字段：读成空串，调用方用
      // FavoriteGroup.normalize 落到想看，不在这里改写。
      group: (j['group'] ?? '').toString(),
    );
  }
}

class Episode {
  final String name;
  final String url;
  const Episode(this.name, this.url);
}

class PlaySource {
  final String name;
  final List<Episode> episodes;
  const PlaySource(this.name, this.episodes);
}

/// 详情：条目 + 简介 + 播放源。
class VodDetail {
  final VodItem item;
  final String content;
  final String actor;
  final String director;
  final List<PlaySource> sources;

  const VodDetail({
    required this.item,
    this.content = '',
    this.actor = '',
    this.director = '',
    this.sources = const [],
  });
}

/// CMS 分类。
class VodClass {
  final String id;
  final String name;
  const VodClass(this.id, this.name);
}

/// 一个已保存的仓库（用户填入的配置地址 + 缓存下来的解析结果）。
class SavedWarehouse {
  final String name;
  final String url;
  final WarehouseConfig config;

  const SavedWarehouse({
    required this.name,
    required this.url,
    required this.config,
  });

  Map<String, dynamic> toJson() => {
    'name': name,
    'url': url,
    'spider': config.spider,
    'sites': config.sites.map((s) => s.toJson()).toList(),
    'ads': config.ads,
    'parseNames': config.parseNames,
    'parses': config.parses.map((p) => p.toJson()).toList(),
    'lives': config.lives.map((l) => l.toJson()).toList(),
    'liveCount': config.liveCount,
  };

  factory SavedWarehouse.fromJson(Map<String, dynamic> j) {
    final parses = <ParseEndpoint>[];
    final rawParses = j['parses'];
    if (rawParses is List) {
      for (final p in rawParses) {
        if (p is Map) {
          parses.add(ParseEndpoint.fromJson(p.cast<String, dynamic>()));
        }
      }
    }
    final sites = <SiteConfig>[];
    final rawSites = j['sites'];
    if (rawSites is List) {
      for (final s in rawSites) {
        if (s is Map) {
          sites.add(
            SiteConfig.fromJson(s.cast<String, dynamic>(), parses: parses),
          );
        }
      }
    }
    final lives = <LiveSource>[];
    final rawLives = j['lives'];
    if (rawLives is List) {
      for (final l in rawLives) {
        if (l is Map) {
          lives.add(LiveSource.fromJson(l.cast<String, dynamic>()));
        }
      }
    }
    return SavedWarehouse(
      name: (j['name'] ?? '').toString(),
      url: (j['url'] ?? '').toString(),
      config: WarehouseConfig(
        spider: (j['spider'] ?? '').toString(),
        sites: sites,
        ads: ((j['ads'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        parseNames: ((j['parseNames'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        parses: parses,
        lives: lives,
      ),
    );
  }
}

/// 播放历史一条。
/// 毫秒 → mm:ss / h:mm:ss（与 player_page 的 formatClock 同口径，
/// 这里用毫秒版是让 models 层不依赖 Duration 所在的页面文件）。
String formatClockMs(int ms) {
  final total = (ms / 1000).floor();
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  if (h > 0) {
    return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
  return '$m:${s.toString().padLeft(2, '0')}';
}

class HistoryEntry {
  final VodItem item;
  final String sourceName;
  final String episodeName;
  final String playUrl;
  final int positionMs;

  /// 媒体总时长（毫秒），0 表示未知（旧记录/直播）。
  final int durationMs;
  final int updatedAt;

  const HistoryEntry({
    required this.item,
    required this.sourceName,
    required this.episodeName,
    required this.playUrl,
    this.positionMs = 0,
    this.durationMs = 0,
    this.updatedAt = 0,
  });

  /// 观看进度 0..1（无总时长时为 0）。
  double get progress {
    if (durationMs <= 0) return 0;
    final p = positionMs / durationMs;
    return p < 0 ? 0 : (p > 1 ? 1 : p);
  }

  /// 是否已接近片尾（超过 95% 视为看完，续播时从头播）。
  bool get isFinished => durationMs > 0 && progress >= 0.95;

  /// 剩余毫秒（无总时长时为 0）。
  int get remainingMs {
    if (durationMs <= 0) return 0;
    final r = durationMs - positionMs;
    return r < 0 ? 0 : r;
  }

  /// 剩余时间文案：无总时长/已看完时为空，如 "剩余 23:15"、"剩余 1:02:30"。
  String get remainingLabel {
    if (durationMs <= 0 || isFinished) return '';
    return '剩余 ${formatClockMs(remainingMs)}';
  }

  Map<String, dynamic> toJson() => {
    'item': item.toJson(),
    'sourceName': sourceName,
    'episodeName': episodeName,
    'playUrl': playUrl,
    'positionMs': positionMs,
    'durationMs': durationMs,
    'updatedAt': updatedAt,
  };

  factory HistoryEntry.fromJson(Map<String, dynamic> j) {
    final rawItem = j['item'];
    return HistoryEntry(
      item: rawItem is Map
          ? VodItem.fromStoredJson(rawItem.cast<String, dynamic>())
          : const VodItem(siteKey: '', id: '', name: ''),
      sourceName: (j['sourceName'] ?? '').toString(),
      episodeName: (j['episodeName'] ?? '').toString(),
      playUrl: (j['playUrl'] ?? '').toString(),
      positionMs: int.tryParse((j['positionMs'] ?? '0').toString()) ?? 0,
      durationMs: int.tryParse((j['durationMs'] ?? '0').toString()) ?? 0,
      updatedAt: int.tryParse((j['updatedAt'] ?? '0').toString()) ?? 0,
    );
  }
}
