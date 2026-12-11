/// Web 平台占位引擎：QuickJS 是原生库，Web 端不可用，调用即报错说明。
library;

import 'package:http/http.dart' as http;

import 'js_spider.dart' show JsEngine;

JsEngine createJsEngine(http.Client? client) => _StubJsEngine();

class _StubJsEngine implements JsEngine {
  @override
  Future<void> load(String code) async {
    throw Exception('JS Spider 需要原生平台（Android/iOS/桌面）运行，Web 端无 QuickJS');
  }

  @override
  Future<Object?> call(String fn, List<Object?> args) async {
    throw Exception('JS Spider 在 Web 端不可用');
  }

  @override
  void dispose() {}
}
