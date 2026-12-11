/// 首页浏览筛选：年代 / 地区 / 排序，纯本地逻辑（CMS 列表接口没有
/// 统一的年份/地区筛选参数，业内通行做法就是客户端对已加载条目筛选，
/// 配合分页继续加载扩大样本）。
library;

import 'models.dart';

enum BrowseSort { featured, newest, oldest, nameAsc }

extension BrowseSortLabel on BrowseSort {
  String get label => switch (this) {
        BrowseSort.featured => '综合排序',
        BrowseSort.newest => '最新优先',
        BrowseSort.oldest => '最早优先',
        BrowseSort.nameAsc => '片名排序',
      };
}

class BrowseFilter {
  final String? decade;
  final String? area;
  final BrowseSort sort;

  const BrowseFilter({this.decade, this.area, this.sort = BrowseSort.featured});

  bool get isActive => decade != null || area != null || sort != BrowseSort.featured;

  BrowseFilter copyWith({
    String? decade,
    bool clearDecade = false,
    String? area,
    bool clearArea = false,
    BrowseSort? sort,
  }) {
    return BrowseFilter(
      decade: clearDecade ? null : (decade ?? this.decade),
      area: clearArea ? null : (area ?? this.area),
      sort: sort ?? this.sort,
    );
  }
}

/// 年份 -> 年代标签。无年份返回 null。
String? decadeOf(String yearRaw) {
  final y = int.tryParse(yearRaw.trim());
  if (y == null || y <= 0) return null;
  if (y >= 2020) return '2020年代';
  if (y >= 2010) return '2010年代';
  if (y >= 2000) return '2000年代';
  if (y >= 1990) return '90年代';
  if (y >= 1980) return '80年代';
  return '更早';
}

const _decadeOrder = ['2020年代', '2010年代', '2000年代', '90年代', '80年代', '更早'];

/// 数据里实际出现的年代（按新到旧）。
List<String> decadesOf(List<VodItem> items) {
  final found = <String>{};
  for (final it in items) {
    final d = decadeOf(it.year);
    if (d != null) found.add(d);
  }
  return _decadeOrder.where(found.contains).toList();
}

/// 数据里实际出现的地区（按出现次数降序）。
List<String> areasOf(List<VodItem> items) {
  final counts = <String, int>{};
  for (final it in items) {
    final a = it.area.trim();
    if (a.isNotEmpty) counts[a] = (counts[a] ?? 0) + 1;
  }
  final list = counts.keys.toList()
    ..sort((a, b) => counts[b]!.compareTo(counts[a]!));
  return list;
}

int _yearOf(VodItem it) => int.tryParse(it.year.trim()) ?? 0;

/// 应用筛选 + 排序，返回新列表（不改原列表）。
List<VodItem> applyBrowseFilter(List<VodItem> items, BrowseFilter filter) {
  var out = items.where((it) {
    if (filter.decade != null && decadeOf(it.year) != filter.decade) {
      return false;
    }
    if (filter.area != null && it.area.trim() != filter.area) return false;
    return true;
  }).toList();
  switch (filter.sort) {
    case BrowseSort.featured:
      break;
    case BrowseSort.newest:
      out.sort((a, b) => _yearOf(b).compareTo(_yearOf(a)));
    case BrowseSort.oldest:
      out.sort((a, b) => _yearOf(a).compareTo(_yearOf(b)));
    case BrowseSort.nameAsc:
      out.sort((a, b) => a.name.compareTo(b.name));
  }
  return out;
}
