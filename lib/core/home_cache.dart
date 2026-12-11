/// 首页短期缓存（2026-12-10，v16 性能）：首页第一页数据（分类 + 第一页列表）
/// 在本机内存里留 5 分钟，切出去再回来不用全量重拉。
///
/// 为什么放这里而不是 HomeTab 的 State 里：外壳切签会重建 HomeTab
///（shell.dart 的 KeyedSubtree key 里带 tab），State 一销毁 widget 内的
/// 缓存就没了；放 AppStore 的内存字段里才能跨切签存活。
/// 只放内存：不写 SharedPreferences，不进 exportState/importState，
/// 不走 WebDAV 同步（store.dart 里特意没把它列进任何持久化/同步路径）。
/// 缓存只存第一页；翻页（第 2 页起）每次都走网络，不缓存。
library;

import 'cms_api.dart' show CmsPage;
import 'models.dart';

/// 首页缓存有效期：5 分钟。过期或手动刷新（下拉）才重拉。
const homeCacheTtl = Duration(minutes: 5);

class _HomePageEntry {
  List<VodClass> classes;
  List<VodItem> items;
  int page;
  int pageCount;

  /// 首次写入的时间；TTL 从这里算，之后补分类不延长有效期。
  final DateTime fetchedAt;

  _HomePageEntry({
    required this.classes,
    required this.items,
    required this.page,
    required this.pageCount,
    required this.fetchedAt,
  });
}

/// 首页第一页的内存缓存。key = 站点 key + api + 分类（防同 key 不同 api
/// 的站撞在一起）；`clock` 可注入，测试用假时钟拨时间。
class HomePageCache {
  final DateTime Function() _clock;
  final Map<String, _HomePageEntry> _entries = {};

  HomePageCache({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  static String keyFor(SiteConfig site, String? typeId) =>
      '${site.key}|${site.api}|${typeId ?? ''}';

  bool _isFresh(_HomePageEntry e, DateTime now) =>
      now.difference(e.fetchedAt) < homeCacheTtl;

  /// 命中返回快照（调用方直接拿去展示），缺失或过期返回 null。
  /// 过期条目顺手清掉，不拿过期数据充数。
  ({List<VodClass> classes, List<VodItem> items, int page, int pageCount})?
  lookup(SiteConfig site, String? typeId) {
    final key = keyFor(site, typeId);
    final entry = _entries[key];
    if (entry == null) return null;
    if (!_isFresh(entry, _clock())) {
      _entries.remove(key);
      return null;
    }
    return (
      classes: entry.classes,
      items: entry.items,
      page: entry.page,
      pageCount: entry.pageCount,
    );
  }

  /// 写入/覆盖一页（手动刷新走同一入口，旧数据直接被新数据替换）。
  void store(
    SiteConfig site,
    String? typeId, {
    required List<VodClass> classes,
    required CmsPage page,
  }) {
    _entries[keyFor(site, typeId)] = _HomePageEntry(
      classes: classes,
      items: page.items,
      page: page.page,
      pageCount: page.pageCount,
      fetchedAt: _clock(),
    );
  }

  /// 首页是分类与列表并发拉的：列表先到时先存（分类可能还是空的），
  /// 分类到了再补进来。只补数据，不动 fetchedAt，不延长有效期。
  void updateClasses(SiteConfig site, String? typeId, List<VodClass> classes) {
    final entry = _entries[keyFor(site, typeId)];
    if (entry == null || !_isFresh(entry, _clock())) return;
    entry.classes = classes;
  }

  void clear() => _entries.clear();
}
