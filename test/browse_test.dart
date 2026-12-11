import 'package:film_vault/core/browse_filter.dart';
import 'package:film_vault/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

VodItem it(String name, String year, [String area = '']) => VodItem(
      siteKey: 's',
      id: name,
      name: name,
      year: year,
      area: area,
    );

void main() {
  group('标签解析', () {
    test('vod_tag + vod_class 合并去重', () {
      final item = VodItem.fromCmsJson('s', {
        'vod_id': 1,
        'vod_name': '测试片',
        'vod_tag': '动作，科幻、冒险',
        'vod_class': '科幻,美国',
      });
      expect(item.tags, ['动作', '科幻', '冒险', '美国']);
    });

    test('空标签与超长标签被过滤', () {
      expect(parseTagString(''), isEmpty);
      expect(parseTagString('短,这个标签实在是太长太长太长太长太长太长太长太长太长太长了'), ['短']);
    });
  });

  group('浏览筛选', () {
    final items = [
      it('B片', '1994', '美国'),
      it('A片', '2021', '中国大陆'),
      it('C片', '2008', '美国'),
      it('D片', '', '日本'),
      it('E片', '1938', ''),
    ];

    test('年代归类与清单', () {
      expect(decadeOf('2021'), '2020年代');
      expect(decadeOf('1994'), '90年代');
      expect(decadeOf('1938'), '更早');
      expect(decadeOf(''), isNull);
      expect(decadesOf(items), ['2020年代', '2000年代', '90年代', '更早']);
    });

    test('地区清单按频次', () {
      final areas = areasOf(items);
      expect(areas.first, '美国');
      expect(areas.toSet(), {'美国', '中国大陆', '日本'});
    });

    test('按年代+地区过滤', () {
      final byDecade = applyBrowseFilter(
          items, const BrowseFilter(decade: '90年代'));
      expect(byDecade.map((e) => e.name), ['B片']);
      final byArea =
          applyBrowseFilter(items, const BrowseFilter(area: '美国'));
      expect(byArea.map((e) => e.name), ['B片', 'C片']);
    });

    test('排序：最新/最早/片名', () {
      final newest = applyBrowseFilter(
          items, const BrowseFilter(sort: BrowseSort.newest));
      expect(newest.first.name, 'A片');
      expect(newest.last.name, 'D片'); // 无年份沉底
      final byName = applyBrowseFilter(
          items, const BrowseFilter(sort: BrowseSort.nameAsc));
      expect(byName.map((e) => e.name), ['A片', 'B片', 'C片', 'D片', 'E片']);
    });
  });
}
