// 非 Web 平台：本地文件选择暂不支持，调用方提示用户改用地址输入。
library;

/// 选中的文本文件：文件名 + 文本内容。
class PickedTextFile {
  final String name;
  final String content;
  const PickedTextFile({required this.name, required this.content});
}

/// 是否支持本地文件选择（Web 为 true，其余平台 false）。
bool get textFilePickSupported => false;

/// 弹出系统文件选择器，返回选中的文件；不支持的平台返回 null。
Future<PickedTextFile?> pickTextFile({List<String> extensions = const []}) async =>
    null;
