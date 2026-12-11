/// JS 引擎平台分发：原生平台用 QuickJS，Web 用占位实现。
library;

export 'js_engine_stub.dart' if (dart.library.ffi) 'js_engine_io.dart';
