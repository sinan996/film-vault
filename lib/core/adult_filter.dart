/// 成人内容自动隐藏（2026-12-11，用户定夺：做自动隐藏，不是一刀切掉源）。
///
/// 长期规则：成人、色情、限制级、伦理片（含“理伦片”“理论片”等写法）
/// 的内容不要展示，要自动隐藏；成人限制级的源不要放进应用。
/// 这里只做“内容”一层：保留全部 15 个测试种子源（源层面已另做
/// 硬过滤：站名成人、分类基本全成人的源不内置，见 test_seed_sites.dart），
/// 靠本文件把成人分类/成人条目从所有列表里藏掉。
///
/// 始终开启，无关闭开关：没有任何设置项能关掉它，儿童模式与它无关
/// （儿童模式是另外一套只显示少儿内容的过滤，见 kids_mode.dart）。
///
/// 匹配口径：
/// - 中文关键词按子串匹配（中文无空格，子串是唯一可靠口径），
///   匹配前先归一化：全角转半角、转小写、去掉空格与常见分隔符，
///   所以“伦 理 片”“理論片”“伦理片”都会命中；
/// - 拉丁短词（JAV / AV / PORN / XXX / SEX 等）按整词匹配，
///   不按子串——否则 Avatar、Avengers 这类正常词会被误伤；
/// - 只查片名、类型名、标签、备注、演员/导演名这些“指向内容”的字段，
///   不查简介正文（简介里“激情燃烧”这类正常词太多，查它会误伤）。
/// 误伤取舍：伦理/理论/写真/三级这类词在 CMS 分类里就是成人分类的
/// 代号，宁可把极少数以这些词命名的正经片也藏掉，也不能让成人
/// 分类漏出来——这是用户规则本身的要求。
library;

import 'models.dart';

/// 中文关键词：归一化后的文本里出现任一即命中（子串匹配）。
const List<String> adultChineseKeywords = [
  '成人',
  '色情',
  '情色',
  '情欲',
  '性爱',
  '性交',
  '做爱',
  '偷拍',
  '自慰',
  '口交',
  '肛交',
  '强奸',
  '限制级',
  '伦理',
  '理伦',
  '理论',
  '三级',
  '写真',
  '热舞',
  '黄片',
  '毛片',
  'a片',
  '艳片',
  '淫',
  '裸聊',
  '援交',
  '18禁',
];

/// 拉丁短词：按整词匹配（token 相等才命中），不按子串。
const List<String> adultLatinTokens = [
  'jav',
  'av',
  'porn',
  'porno',
  'pornhub',
  'xvideo',
  'xvideos',
  'xnxx',
  'xxx',
  'sex',
  'erotic',
  'adult',
  'hentai',
  'onlyfans',
  'r18',
];

/// 分隔符/标点（按码点判，不用正则，避免引号转义问题）。
const _separatorRunes = {
  0x20, 0x09, 0x0A, 0x0D, // 空格/制表/换行
  0x2D, 0x5F, 0x2F, 0x5C, // - _ / \
  0xB7, 0x2022, 0x30FB, // · • ・
  0x3001, 0x3002, 0xFF1B, 0xFF1A, 0xFF01, 0xFF1F, // 、 。 ； ： ！ ？
  0x21, 0x3F, 0x2C, 0x3B, 0x3A, 0x27, 0x22, // ! ? , ; : ' "
  0x28, 0x29, 0x5B, 0x5D, 0x7B, 0x7D, 0x3C, 0x3E, // () [] {} <>
  0x300A, 0x300B, 0x300C, 0x300D, 0x300E, 0x300F, // 《》「」『』
  0x2014, 0x2013, 0x2026, 0xFF0E, // — – … ．
};

/// 归一化：全角转半角、转小写、去掉空格与常见分隔符/标点。
String normalizeAdultText(String raw) {
  final buf = StringBuffer();
  for (final r in raw.runes) {
    var c = r;
    if (c == 0x3000) {
      continue; // 全角空格直接去掉。
    }
    if (c >= 0xFF01 && c <= 0xFF5E) c -= 0xFEE0; // 全角 ASCII -> 半角。
    if (_separatorRunes.contains(c)) continue;
    buf.write(String.fromCharCode(c).toLowerCase());
  }
  return buf.toString();
}

/// 拉丁 token 切分：归一化后按非字母数字切，中文字符本身就是分隔符。
List<String> _latinTokens(String raw) {
  final lowered = raw.runes
      .map((r) {
        var c = r;
        if (c == 0x3000) return ' ';
        if (c >= 0xFF01 && c <= 0xFF5E) c -= 0xFEE0;
        return String.fromCharCode(c).toLowerCase();
      })
      .join();
  return lowered
      .split(RegExp(r'[^a-z0-9]+'))
      .where((t) => t.isNotEmpty)
      .toList();
}

/// 一段文本是否命中成人关键词。空/ null 不命中，不崩。
bool isAdultText(String? text) {
  if (text == null || text.trim().isEmpty) return false;
  final normalized = normalizeAdultText(text);
  if (normalized.isEmpty) return false;
  for (final kw in adultChineseKeywords) {
    if (normalized.contains(kw)) return true;
  }
  final tokens = _latinTokens(text);
  for (final t in tokens) {
    if (adultLatinTokens.contains(t)) return true;
  }
  return false;
}

/// 分类名是否成人：命中即整个分类不展示。
bool isAdultCategory(String? name) => isAdultText(name);

/// 一条内容是否成人：片名、类型名、标签、备注任一命中即整条不展示。
/// 演员/导演名只在调用方能提供时查（名本身明显成人指向才命中，
/// 如“AV 女优”；普通演员名不会命中）。
bool isAdultItem(
  VodItem item, {
  List<String> actors = const [],
  List<String> directors = const [],
}) {
  if (isAdultText(item.name)) return true;
  if (isAdultText(item.typeName)) return true;
  if (isAdultText(item.remarks)) return true;
  for (final t in item.tags) {
    if (isAdultText(t)) return true;
  }
  for (final a in actors) {
    if (isAdultText(a)) return true;
  }
  for (final d in directors) {
    if (isAdultText(d)) return true;
  }
  return false;
}

/// 详情是否成人：条目本身 + 演员/导演串。
bool isAdultDetail(VodDetail detail) {
  if (isAdultItem(detail.item)) return true;
  if (isAdultText(detail.actor)) return true;
  if (isAdultText(detail.director)) return true;
  return false;
}

/// 始终开启的显示判定：成人内容不显示，其余一律显示。
bool adultVisible(VodItem item) => !isAdultItem(item);

/// 列表过滤：成人条目整条去掉，返回新列表（不改原列表）。
List<VodItem> filterAdultItems(List<VodItem> items) =>
    items.where(adultVisible).toList();

/// 分类过滤：成人分类整个去掉，返回新列表（不改原列表）。
List<VodClass> filterAdultClasses(List<VodClass> classes) =>
    classes.where((c) => !isAdultCategory(c.name)).toList();

/// 播放历史过滤：成人条目整条去掉。
List<HistoryEntry> filterAdultHistory(List<HistoryEntry> history) =>
    history.where((h) => adultVisible(h.item)).toList();
