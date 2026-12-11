/// 儿童模式过滤（v18 G5-14）：只显示少儿/全年龄内容。
///
/// 规则（按类型/标签判；源没有分级字段时不硬编分级）：
/// - 含成人信号（成人/情色/伦理/恐怖/血腥/暴力/限制级等）→ 隐藏；
/// - 含少儿信号（少儿/儿童/动画/卡通/亲子/益智/合家欢/全年龄等）→ 显示；
/// - 有类型/标签、但两种信号都没有 → 隐藏（已分类的非少儿内容）；
/// - 无类型也无标签（未分类，源没给分级字段）→ 默认不过滤、照常显示，
///   但调用方须在页内写明（见 kidsModeNotice），不把“未分类”等同于“安全”。
/// 访客模式与它是两回事：访客藏历史/收藏，这个只管内容适龄。
library;

import 'models.dart';

const List<String> _kidsSignals = [
  '少儿',
  '儿童',
  '幼儿',
  '动画',
  '动漫',
  '卡通',
  '亲子',
  '益智',
  '合家欢',
  '全年龄',
  '儿歌',
  '早教',
  '幼教',
];

const List<String> _adultSignals = [
  '成人',
  '情色',
  '色情',
  '伦理',
  '三级',
  '恐怖',
  '血腥',
  '暴力',
  '限制级',
  '18禁',
  'R18',
];

/// 儿童模式页内须写明的说明（无分级字段的源默认不过滤）。
const kidsModeNotice =
    '儿童模式：只显示少儿/全年龄内容；本源无分级字段，未标注类型的内容照常显示，请家长结合片名自行判断。';

/// 一条内容在儿童模式下的判定结果。
class KidsFilterResult {
  /// 是否显示。
  final bool visible;

  /// 未分类（无类型也无标签）：显示，但页内须按 kidsModeNotice 写明。
  final bool unclassified;

  const KidsFilterResult({required this.visible, this.unclassified = false});
}

KidsFilterResult kidsFilter(VodItem item) {
  final haystack = '${item.typeName} ${item.tags.join(' ')} ${item.name}';
  if (_adultSignals.any(haystack.contains)) {
    return const KidsFilterResult(visible: false);
  }
  if (_kidsSignals.any(haystack.contains)) {
    return const KidsFilterResult(visible: true);
  }
  if (item.typeName.trim().isEmpty && item.tags.isEmpty) {
    return const KidsFilterResult(visible: true, unclassified: true);
  }
  return const KidsFilterResult(visible: false);
}

/// 儿童模式下该条目是否显示（过滤入口，首页/片库共用）。
bool kidsVisible(VodItem item) => kidsFilter(item).visible;
