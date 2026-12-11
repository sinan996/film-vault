// Web 实现：<input type=file> 选文件后用 FileReader 读文本。
// 字幕文件一般是 UTF-8；浏览器按 UTF-8 解码，带 BOM 也能正常读。
import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'pick_text_file_stub.dart' show PickedTextFile;

/// 是否支持本地文件选择（Web 为 true，其余平台 false）。
bool get textFilePickSupported => true;

/// 弹出系统文件选择器，返回选中的文件；用户取消返回 null。
Future<PickedTextFile?> pickTextFile({List<String> extensions = const []}) async {
  final input = web.HTMLInputElement()
    ..type = 'file'
    ..accept = extensions.isEmpty
        ? '.srt,.ass,.vtt,text/plain'
        : extensions.map((e) => '.$e').join(',');
  final completer = Completer<PickedTextFile?>();
  input.onChange.listen((_) async {
    final file = input.files?.item(0);
    if (file == null) {
      if (!completer.isCompleted) completer.complete(null);
      return;
    }
    try {
      final jsText = await file.text().toDart;
      final text = jsText.toDart;
      if (!completer.isCompleted) {
        completer.complete(
          PickedTextFile(name: file.name, content: text),
        );
      }
    } catch (_) {
      if (!completer.isCompleted) completer.complete(null);
    }
  });
  // 用户点了取消：change 事件不触发，选框关闭后焦点回到页面，
  // 借 window focus 补一个 null，避免调用方无限等
  //（change 先触发时 completer 已完成，这里不再补）。
  web.window.addEventListener(
    'focus',
    ((web.Event _) {
      Future<void>.delayed(const Duration(milliseconds: 300), () {
        if (!completer.isCompleted) completer.complete(null);
      });
    }).toJS,
  );
  input.click();
  return completer.future;
}
