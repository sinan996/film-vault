import 'package:film_vault/core/cms_api.dart';
import 'package:film_vault/core/models.dart';
import 'package:film_vault/core/source_engine.dart';
import 'package:film_vault/core/store.dart';
import 'package:film_vault/core/vod_client.dart';

/// 测试用 fake CMS 客户端/引擎：不碰网络，内容由测试改。
class FakeVodClient implements VodClient {
  @override
  final SiteConfig site;
  FakeVodClient(this.site);

  /// 第一页内容；测试中可换，验证下拉刷新真的重新拉了数据。
  List<VodItem> page1 = List.generate(
    10,
    (i) => VodItem(siteKey: 'fake', id: 'p1-$i', name: '片一-$i'),
  );
  List<VodItem> page2 = List.generate(
    5,
    (i) => VodItem(siteKey: 'fake', id: 'p2-$i', name: '片二-$i'),
  );
  List<VodItem> searchResults = [
    const VodItem(siteKey: 'fake', id: 's-1', name: '搜到-甲'),
  ];

  /// detail() 返回的内容；不设则返回 null。详情页分组测试用。
  VodDetail? detailResult;

  int videolistCalls = 0;
  int searchCalls = 0;

  @override
  Future<List<VodClass>> classes() async => const [VodClass('1', '电影')];

  @override
  Future<CmsPage> videolist({
    String? typeId,
    String? keyword,
    int page = 1,
  }) async {
    videolistCalls++;
    if (keyword != null && keyword.isNotEmpty) {
      searchCalls++;
      return CmsPage(
        items: searchResults,
        page: 1,
        pageCount: 1,
        total: searchResults.length,
      );
    }
    if (page >= 2) {
      return CmsPage(
        items: page2,
        page: 2,
        pageCount: 2,
        total: page1.length + page2.length,
      );
    }
    return CmsPage(
      items: page1,
      page: 1,
      pageCount: 2,
      total: page1.length + page2.length,
    );
  }

  @override
  Future<CmsPage> search(String keyword, {int page = 1}) =>
      videolist(keyword: keyword, page: page);

  @override
  Future<VodDetail?> detail(String id) async => detailResult;
}

class FakeEngine extends SourceEngine {
  final FakeVodClient fake;
  FakeEngine(super.sites, this.fake);

  @override
  VodClient? clientFor(String siteKey) => fake;
}

const fakeSite = SiteConfig(
  key: 'fake',
  name: 'Fake站',
  type: 1,
  api: 'http://fake.example/api/',
);

/// 带一个 fake CMS 站的 AppStore（不碰 SharedPreferences）。
AppStore storeWithFakeSite() {
  final store = AppStore();
  store.manualSites.add(fakeSite);
  return store;
}
