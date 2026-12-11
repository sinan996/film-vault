// 本地文本文件选择（外挂字幕用）：Web 走 <input type=file>，
// 其他平台暂无内置选择器，走空实现（调用方据此提示用户改用地址输入）。
// 条件导出模式与 web_video_seek.dart 一致。
export 'pick_text_file_stub.dart'
    if (dart.library.js_interop) 'pick_text_file_web.dart';
