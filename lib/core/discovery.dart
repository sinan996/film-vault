/// 内容与发现（v18 G4）：拼音搜、纠错、相似片、排行榜、热搜、专题片单。
///
/// 全部是纯函数，只算本机已有数据 + 调用方传入的候选列表：
/// 不联网、不编数据——没有的信号（源热度、演员表）就不用，
/// 有就用上；无数据时返回空，调用方不占位。
library;

import 'dart:math' as math;

import 'adult_filter.dart';
import 'models.dart';
import 'pinyin_table.dart';
import 'recommend.dart' show titleKeywords;

// ---------------------------------------------------------------------------
// 拼音
// ---------------------------------------------------------------------------

List<String>? _pinyinTable;

/// 查单个汉字的全拼（不带声调）；不在表内返回 null。
/// 多音字取字典首选读法（见 pinyin_table.dart 的局限说明）。
String? pinyinOf(String char) {
  if (char.runes.length != 1) return null;
  final code = char.runes.first;
  final idx = code - pinyinTableBase;
  if (idx < 0) return null;
  _pinyinTable ??= pinyinTableData.split(',');
  final table = _pinyinTable!;
  if (idx >= table.length) return null;
  final p = table[idx];
  return p.isEmpty ? null : p;
}

/// 片名的两种拼音形式：全拼连写（如“西游记”-> xiyouji）与首字母
/// （如“西游记”-> xyj）。非汉字原样保留（数字/字母参与匹配）。
({String full, String initials}) titlePinyinForms(String title) {
  final full = StringBuffer();
  final initials = StringBuffer();
  for (final r in title.runes) {
    final ch = String.fromCharCode(r);
    final p = pinyinOf(ch);
    if (p != null) {
      full.write(p);
      initials.write(p[0]);
    } else if (RegExp(r'[A-Za-z0-9]').hasMatch(ch)) {
      full.write(ch.toLowerCase());
      initials.write(ch.toLowerCase());
    }
    // 标点/空格跳过：不进拼音串。
  }
  return (full: full.toString(), initials: initials.toString());
}

/// 拼音匹配：查询串（去空格、小写）是片名全拼或首字母串的子串，
/// 或查询串本身就是中文原文的子串。原文匹配永远优先于拼音匹配
/// （调用方先做原文 contains，再用本函数补拼音命中）。
bool matchesPinyin(String query, String title) {
  final q = query.replaceAll(RegExp(r'\s+'), '').toLowerCase();
  if (q.isEmpty) return false;
  final forms = titlePinyinForms(title);
  return forms.full.contains(q) || forms.initials.contains(q);
}

// ---------------------------------------------------------------------------
// 搜错字纠错（编辑距离）
// ---------------------------------------------------------------------------

/// Levenshtein 编辑距离（按 Unicode 码点算，中文一字算一步）。
int editDistance(String a, String b) {
  final ar = a.runes.toList();
  final br = b.runes.toList();
  if (ar.isEmpty) return br.length;
  if (br.isEmpty) return ar.length;
  var prev = List<int>.generate(br.length + 1, (i) => i);
  var cur = List<int>.filled(br.length + 1, 0);
  for (var i = 1; i <= ar.length; i++) {
    cur[0] = i;
    for (var j = 1; j <= br.length; j++) {
      final cost = ar[i - 1] == br[j - 1] ? 0 : 1;
      cur[j] = math.min(
        math.min(prev[j] + 1, cur[j - 1] + 1),
        prev[j - 1] + cost,
      );
    }
    final tmp = prev;
    prev = cur;
    cur = tmp;
  }
  return prev[br.length];
}

/// 错字纠错建议：候选来自已有片名/搜索历史（调用方传入，不联网）。
/// 只在“错一两个字”的距离内建议：阈值 = 查询长度 ≤3 时 1，
/// 否则 2；距离 0（已是原词）不建议；完全无关（超阈值）不建议。
/// 返回按距离升序、候选原顺序排列的建议，最多 [max] 条。
List<String> suggestCorrections(
  String query, {
  required List<String> candidates,
  int max = 3,
}) {
  final q = query.trim();
  if (q.isEmpty) return const [];
  final threshold = q.runes.length <= 3 ? 1 : 2;
  final scored = <({String word, int dist})>[];
  final seen = <String>{};
  for (final c in candidates) {
    final word = c.trim();
    if (word.isEmpty || word == q || !seen.add(word)) continue;
    final d = editDistance(q, word);
    if (d >= 1 && d <= threshold) scored.add((word: word, dist: d));
  }
  scored.sort((a, b) => a.dist.compareTo(b.dist));
  return scored.take(max).map((e) => e.word).toList();
}

// ---------------------------------------------------------------------------
// 演员/导演名拆分
// ---------------------------------------------------------------------------

/// 详情接口的演员/导演串（逗号/顿号/斜杠分隔）拆成人名列表，去重保序。
List<String> splitPersonNames(String raw) {
  final out = <String>[];
  for (final part in raw.split(RegExp(r'[,，、/；;]'))) {
    final t = part.trim();
    if (t.isEmpty || t.length > 12 || out.contains(t)) continue;
    out.add(t);
  }
  return out;
}

// ---------------------------------------------------------------------------
// 相似片
// ---------------------------------------------------------------------------

/// 一条相似片 + 原因文案（只写算分时用到的信号）。
class SimilarItem {
  final VodItem item;
  final double score;
  final String reason;
  const SimilarItem(this.item, this.score, this.reason);
}

/// 相似片加权：同类型 +3；同标签每个 +2；片名同词 +1；
/// 同地区 +1；同年 +1；同演员每个 +4；同导演 +4。
/// 演员/导演信号只在调用方能提供候选的演职员表时生效
/// （列表条目 VodItem 本身不带演职员字段；详情页用“搜演员名”
/// 的结果补这路信号，见 person 搜索合并逻辑）。
/// 去重（同站同 id 只留一个）、排除本片、无信号（0 分）不推。
List<SimilarItem> similarItems({
  required VodItem current,
  required List<VodItem> candidates,
  List<String> currentActors = const [],
  List<String> currentDirectors = const [],
  Map<String, List<String>> candidateActors = const {},
  Map<String, List<String>> candidateDirectors = const {},
  int limit = 10,
}) {
  // 成人自动隐藏：相似片候选先过一遍，成人条目不参与打分。
  final visibleCandidates = filterAdultItems(candidates);
  final selfKey = '${current.siteKey}/${current.id}';
  final currentTags = current.tags.toSet();
  final currentWords = titleKeywords(current.name).toSet();
  final seen = <String>{selfKey};
  final scored = <SimilarItem>[];
  for (final c in visibleCandidates) {
    final key = '${c.siteKey}/${c.id}';
    if (!seen.add(key)) continue;
    var score = 0.0;
    final reasons = <String>[];
    if (c.typeName.isNotEmpty && c.typeName == current.typeName) {
      score += 3;
      reasons.add('同类型');
    }
    var sharedTags = 0;
    for (final t in c.tags) {
      if (currentTags.contains(t)) sharedTags++;
    }
    if (sharedTags > 0) {
      score += sharedTags * 2;
      reasons.add('同标签');
    }
    final sharedWords = titleKeywords(
      c.name,
    ).where((w) => currentWords.contains(w)).length;
    if (sharedWords > 0) score += sharedWords * 1;
    if (c.area.isNotEmpty && c.area == current.area) score += 1;
    if (c.year.isNotEmpty && c.year == current.year) score += 1;
    final actors = candidateActors[key] ?? const <String>[];
    final sharedActors = actors
        .where((a) => currentActors.contains(a))
        .toList();
    if (sharedActors.isNotEmpty) {
      score += sharedActors.length * 4;
      reasons.add('同演员 ${sharedActors.first}');
    }
    final directors = candidateDirectors[key] ?? const <String>[];
    if (directors.any((d) => currentDirectors.contains(d))) {
      score += 4;
      reasons.add('同导演');
    }
    if (score <= 0) continue;
    scored.add(
      SimilarItem(c, score, reasons.isEmpty ? '相关推荐' : reasons.join(' · ')),
    );
  }
  scored.sort((a, b) => b.score.compareTo(a.score));
  return scored.take(limit).toList();
}

// ---------------------------------------------------------------------------
// 排行榜
// ---------------------------------------------------------------------------

/// 从备注串里尽力解析播放量（如“播放 1.2万次”“播放量：12345”）。
/// 备注里没有这类写法时返回 null——不猜、不编。
double? parsePlayCount(String remarks) {
  final m = RegExp(
    r'(?:播放量|播放|观看|人气|热度)[:：]?\s*([\d.]+)\s*(万)?',
  ).firstMatch(remarks);
  if (m == null) return null;
  final n = double.tryParse(m.group(1) ?? '');
  if (n == null) return null;
  return m.group(2) == '万' ? n * 10000 : n;
}

/// 本地热度分：收藏 +10；在追分组再 +3；有观看历史 +6；
/// 看完 +4；7 天内看过 +2，30 天内 +1。
/// 供排行榜“源无热度字段”时回落用，也供测试直接断言。
double localHeat({
  required VodItem item,
  required List<VodItem> favorites,
  required List<HistoryEntry> history,
  int nowMs = 0,
}) {
  var score = 0.0;
  for (final f in favorites) {
    if (f.siteKey == item.siteKey && f.id == item.id) {
      score += 10;
      if (f.group == FavoriteGroup.watching) score += 3;
      break;
    }
  }
  final now = nowMs == 0
      ? DateTime.now().millisecondsSinceEpoch
      : nowMs;
  for (final h in history) {
    if (h.item.siteKey == item.siteKey && h.item.id == item.id) {
      score += 6;
      if (h.isFinished) score += 4;
      final ageDays = (now - h.updatedAt) / 86400000;
      if (ageDays <= 7) {
        score += 2;
      } else if (ageDays <= 30) {
        score += 1;
      }
      break;
    }
  }
  return score;
}

/// 排行榜排序：有源热度（调用方按站给的播放量/热度字段，
/// 或 [parsePlayCount] 从备注解析到的值）的按热度优先
/// （取对数防一家独大），本地热度作并列/无热度时的排序依据；
/// 既无热度也无本地信号的排最后、保持原顺序。
/// [sourceHeat] 的 key 是 'siteKey/id'。
List<VodItem> rankItems({
  required List<VodItem> items,
  required List<VodItem> favorites,
  required List<HistoryEntry> history,
  Map<String, double> sourceHeat = const {},
  int nowMs = 0,
}) {
  // 成人自动隐藏：排行榜候选先过一遍。
  final visibleItems = filterAdultItems(items);
  final scored = <({VodItem item, double score, int index})>[];
  for (var i = 0; i < visibleItems.length; i++) {
    final it = visibleItems[i];
    final key = '${it.siteKey}/${it.id}';
    final heat = sourceHeat[key] ?? parsePlayCount(it.remarks);
    final local = localHeat(
      item: it,
      favorites: favorites,
      history: history,
      nowMs: nowMs,
    );
    final score = heat != null
        ? 1000 + math.log(heat + 1) / math.ln10 * 10 + local
        : local;
    scored.add((item: it, score: score, index: i));
  }
  scored.sort((a, b) {
    final c = b.score.compareTo(a.score);
    return c != 0 ? c : a.index.compareTo(b.index);
  });
  return scored.map((e) => e.item).toList();
}

// ---------------------------------------------------------------------------
// 热搜
// ---------------------------------------------------------------------------

/// 热搜词：搜索历史（最近在前）+ 本地热门片名（收藏/观看历史），
/// 去重。没有源热搜接口——CMS 协议本身不提供热搜榜，
/// 所以这里如实标来源，不冒充全网热搜。
List<String> hotSearchTerms({
  required List<String> searchHistory,
  required List<String> favoriteTitles,
  required List<String> historyTitles,
  int max = 10,
}) {
  final out = <String>[];
  for (final t in [...searchHistory, ...favoriteTitles, ...historyTitles]) {
    final w = t.trim();
    if (w.isEmpty || out.contains(w) || isAdultText(w)) continue;
    out.add(w);
    if (out.length >= max) break;
  }
  return out;
}

// ---------------------------------------------------------------------------
// 专题片单（规则生成，不写死片名）
// ---------------------------------------------------------------------------

/// 一组专题片单：标题 + 规则说明 + 按规则从本机数据聚合出的片。
class TopicPlaylist {
  final String id;
  final String title;
  final String rule;
  final List<VodItem> items;
  const TopicPlaylist({
    required this.id,
    required this.title,
    required this.rule,
    required this.items,
  });
}

int? _parseYear(String year) {
  final m = RegExp(r'(\d{4})').firstMatch(year);
  return m == null ? null : int.tryParse(m.group(1)!);
}

/// 内置片单全部由规则生成：片单里出现哪部片，取决于本机收藏/
/// 观看历史里有什么，不在代码里写死任何具体片名。
/// 规则用到的字段只有 VodItem 已有的（年份/分组/观看进度/时间）；
/// 没有评分字段，所以不做“高分”片单——不编分数。
/// 空片单不返回（调用方不占位）。
List<TopicPlaylist> buildTopicPlaylists({
  required List<VodItem> favorites,
  required List<HistoryEntry> history,
  int limit = 10,
}) {
  List<VodItem> dedup(List<VodItem> items) {
    final seen = <String>{};
    final out = <VodItem>[];
    for (final it in items) {
      if (seen.add('${it.siteKey}/${it.id}')) out.add(it);
    }
    return out.take(limit).toList();
  }

  // 成人自动隐藏：片单候选（收藏+历史）先过一遍。
  final visibleFavorites = filterAdultItems(favorites);
  final visibleHistory = filterAdultHistory(history);
  final all = dedup([...visibleFavorites, ...visibleHistory.map((h) => h.item)]);
  final out = <TopicPlaylist>[];

  final classic = all
      .where((it) => (_parseYear(it.year) ?? 9999) <= 2000)
      .toList();
  if (classic.isNotEmpty) {
    out.add(
      TopicPlaylist(
        id: 'classic',
        title: '经典老片',
        rule: '2000 年及以前的片',
        items: dedup(classic),
      ),
    );
  }

  final watching = visibleFavorites
      .where((f) => f.group == FavoriteGroup.watching)
      .toList();
  if (watching.isNotEmpty) {
    out.add(
      TopicPlaylist(
        id: 'watching',
        title: '在追好剧',
        rule: '收藏分组“在追”的片',
        items: dedup(watching),
      ),
    );
  }

  final doneKeys = <String>{
    for (final f in visibleFavorites)
      if (f.group == FavoriteGroup.done) '${f.siteKey}/${f.id}',
    for (final h in visibleHistory)
      if (h.isFinished) '${h.item.siteKey}/${h.item.id}',
  };
  final done = all
      .where((it) => doneKeys.contains('${it.siteKey}/${it.id}'))
      .toList();
  if (done.isNotEmpty) {
    out.add(
      TopicPlaylist(
        id: 'done',
        title: '已看完精选',
        rule: '已看完的片',
        items: dedup(done),
      ),
    );
  }

  final recent = [...visibleHistory]
    ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  final recentItems = recent.map((h) => h.item).toList();
  if (recentItems.isNotEmpty) {
    out.add(
      TopicPlaylist(
        id: 'recent',
        title: '最近在看',
        rule: '按最近观看时间排序',
        items: dedup(recentItems),
      ),
    );
  }

  return out;
}
