/// drpy 规则适配脚本（在 QuickJS 沙箱内运行）。
///
/// 为什么需要它：qist/tvbox 等仓库的 JS 站用的是 drpy 规则，规则文件本身
/// (`var rule = {...}`) 是 drpy 语义的：同步 `request()`、cheerio 选择器
/// `pdfa/pdfh/pd`、`js:` 函数体、`json:` 选择器串。而 drpy2.min.js 本身
/// 不能直接跑——它是 ES module（`import ... from "./drpy-core-lite.min.js"`），
/// 还依赖宿主注入的同步全局 `req/local/pdfa/pdfh/pd`，QuickJS 里一个都没有，
/// 宿主的 `fv.fetch` 又是 async 的，同步阻塞做不到。
///
/// 所以这里不加载 drpy2.min.js，而是把一条规则翻译成影视仓 v1 `spider`
/// 对象（`init/home/category/search/detail/play`，全 async）：
/// - 规则加载：先定义 drpy 式 `$js.toString`，再 `eval` 规则文本得到 `rule`；
///   base64+gzip 压缩的规则文件由 Dart 侧（drpy.dart）先解码再加载；
/// - `js:` 函数体：源码改写成 async（`request(`/`fetch(` → `await __rq(`），
///   再补 `setResult/getItem/buildUrl/urlDeal` 等 drpy 全局；嵌套的普通
///   function/箭头函数由 `__asyncifyFns` 传递改写（体内含 await 的改 async，
///   调用处补 await）；另补 `MY_CATE`（当前分类）、`jsp`（pdfh/pdfa/pd
///   命名空间）、`stringify`/`encodeUrl`；`html` 变量供二级对象式的 tabs/lists 用；
/// - `hostJs`（v18 G2）：规则内嵌的取站 JS 片段，加载时跑一次（同款 async 改写，
///   `request(` → `await __rq(`），常用来跟随跳转后的真实 HOST（如 555 电影取
///   `.row:eq(2)` 的链接拼 `/api.php/app/`、厂长资源取 `h3 a` 的链接）；
///   跑完把新 HOST 写回全局，取不到或请求失败就抛错，不静默回落旧 HOST；
/// - `muban` / `模板`（v18 G2）：drpy 内置模板字典（本适配器内嵌 `首图`、`首图2`、
///   `mxone5`、`mxpro` 四个模板，字段逐字取自 drpy 上游 muban 模块
///   `saajnn/hipy-server` 的 `app/t4/qjs_drpy/qjs_module_muban.js`；
///   只内嵌模板定义，不含任何站点规则）。规则可先改模板字段
///   （如 `muban.mxpro.二级.desc = '...'`），再用 `模板:'mxpro'` 继承或
///   `Object.assign(muban.首图, {...})` 合并；每次加载规则前模板都重新生成
///   一份全新副本，改动不跨规则泄漏。未知模板名抛错；
/// - `class_parse`（v18 G2，随模板一并补齐：模板规则的分类都靠它）：
///   `'选择器;标题选择器;链接选择器;正则'`，拉首页解析，正则取第 1 个捕获组；
/// - 二级对象式的 tabs/lists 除 `js:` 外也支持纯选择器串（模板的二级都用
///   这种写法，如 mxpro 的 `.module-tab-item` / `.module-play-list:eq(#id) a`，
///   `#id` 换成当前 tab 下标），另支持 `tab_text` / `list_text` / `list_url`
///   覆盖与 `tab_exclude` / `tab_remove` 过滤；
/// - `json:` 选择器：按 drpy 的 `json:<list>;<title>;<pic>;<remark>;<id>;<desc>`
///   语义解析（字段 `||` 兜底、`+` 拼接、detailUrl 时分类加 `fyclass$` 前缀）；
///   CSS 选择器串列表（`list;title;pic;remark;id[;desc]`）同样支持；
///   二级对象式（title/img/desc/content 选择器 + tabs/lists 的 js:）也支持；
/// - HTML 解析：自带迷你 HTML 解析器 + 选择器引擎（类/标签/后代/`[attr=v]`/
///   `:eq(n)/:first/:last`、`&&Text/Html/attr`），供茶杯狐这类 HTML 规则用；
/// - URL 模板：`fyclass/fypage/fyid`、`**`、`fyfilter`（filter_url + 简化 jinja）、
///   `url` 里 `[首段|翻页段]`、JSONP 包裹（dealJson 同款）。
///
/// 明确不支持（遇到就抛错，不静默空结果）：验证码/OCR、`sniffer`、
/// `proxy_rule`、`lazy` 需要解析接口（jx:1）时只返回原地址（由播放管线的
/// 解析接口层接手，不在本层解析）；`模板` 只认已内置的四个名字，未知名字抛错；
/// `class_parse` 的 `js:` 写法暂不支持。
/// GBK 等非 UTF-8 编码的规则可以加载（编码记在 __drpy_encoding，随请求透传
/// 给 fv.fetch）；但页面字节目前由宿主桥按 UTF-8 解码，GBK 页面在应用内仍
/// 会乱码——完整解码需宿主桥返回原始字节（js_engine_io.dart，见 __rq 注释）。
library;

// ignore: dangling_library_doc_comments
const String drpyAdapterJs = r'''
// ---- drpy 适配层：把一条 drpy 规则翻译成 v1 spider 对象 ----
// 运行环境：QuickJS（flutter_js），宿主只提供 fv.fetch / fv.log。
// 注意：顶层一律用 var / function 声明（跨 evaluate 共享）；不用
// replaceAll/?./?? 等新语法；状态挂在 globalThis.__drpy 上。
var __drpy_rule = null;
var __drpy_title = '';
var HOST = '';
// muban 模板字典（v18 G2）：每次加载规则前由 __loadRule 换成一份全新副本，
// 规则对模板字段的改动（如 muban.mxpro.二级.desc = ...）只影响本次加载。
var muban = {};
var MY_URL = '';
var VODS = [];
var VOD = {};
var fetch_params = {};
// drpy 宿主全局：oheaders 是规则自身的 headers（豆瓣规则用它恢复请求头）。
var oheaders = {};
var TABS = [];
var LISTS = [];
// 规则声明的页面编码（rule['编码']，如好趣的 GBK；缺省 utf-8）。只做记录与
// 透传，真正的字节解码在宿主桥（见 __rq）。
var __drpy_encoding = 'utf-8';
var __drpy_search_encoding = '';
var MOBILE_UA = 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36';
var PC_UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36';
var UC_UA = 'Mozilla/5.0 (Linux; U; Android 13; zh-CN; MI 9 Build/PKQ1.181030.001) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/57.0.2987.108 UCBrowser/12.5.5.1035 Mobile Safari/537.36';
var IOS_UA = 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1';
var UA = MOBILE_UA;

try { if (typeof print !== 'function') print = function(m) { try { fv.log(String(m)); } catch (e) {} }; } catch (e) {}
try { if (typeof log !== 'function') log = print; } catch (e) {}
// console 只在宿主没有时才补（360 的 lazy 用 console.log）；绝不覆盖宿主已有的 console。
try { if (typeof console === 'undefined' || !console || typeof console.log !== 'function') console = { log: function(m) { try { fv.log(String(m)); } catch (e) {} } }; } catch (e) {}

// ---------- 小工具 ----------
function __repAll(s, a, b) { return String(s).split(a).join(b); }
function __trim(s) { return String(s == null ? '' : s).replace(/^\s+|\s+$/g, ''); }
function __ruleTitle() { return __drpy_title || 'drpy规则'; }
function __fail(msg) { throw new Error('drpy[' + __ruleTitle() + '] ' + msg); }
if (!String.prototype.strip) { String.prototype.strip = String.prototype.trim; }
if (!String.prototype.rstrip) { String.prototype.rstrip = function(c) { var s = String(this); while (c && s.length && s.slice(-c.length) === c) s = s.slice(0, -c.length); return s; }; }
if (!Array.prototype.append) { Array.prototype.append = Array.prototype.push; }

function __urljoin(base, rel) {
  if (!rel) return base || '';
  if (/^[a-z][a-z0-9+.-]*:/i.test(rel)) return rel;
  if (!base) return rel;
  var m = base.match(/^([a-z][a-z0-9+.-]*:\/\/[^\/]*)(\/.*)?$/i);
  if (!m) return rel;
  var origin = m[1];
  var path = m[2] || '/';
  if (rel.indexOf('//') === 0) {
    var scheme = base.match(/^([a-z][a-z0-9+.-]*:)/i);
    return (scheme ? scheme[1] : 'https:') + rel;
  }
  if (rel.charAt(0) === '/') return origin + rel;
  var dir = path.slice(0, path.lastIndexOf('/') + 1);
  var joined = (dir + rel).split('/');
  var out = [];
  for (var i = 0; i < joined.length; i++) {
    var p = joined[i];
    if (p === '' || p === '.') { if (i === 0) out.push(''); continue; }
    if (p === '..') { if (out.length > 1) out.pop(); continue; }
    out.push(p);
  }
  var s = out.join('/');
  if (s.charAt(0) !== '/') s = '/' + s;
  return origin + s;
}
function __abs(url, base) {
  if (!url) return url || '';
  if (/^[a-z][a-z0-9+.-]*:/i.test(url)) return url;
  return __urljoin(base || HOST, url);
}
// 简化 jinja：{{fl.key}} / {{fl.key or "def"}} / {{fyclass}}
function __jinja(tpl, ctx) {
  return String(tpl).replace(/\{\{([^}]+)\}\}/g, function(_, expr) {
    expr = __trim(expr);
    var m = expr.match(/^fl\.([^\s]+?)\s+or\s+["'](.*)["']$/);
    if (m) { var v = ctx.fl ? ctx.fl[m[1]] : undefined; return (v === undefined || v === null || v === '') ? m[2] : String(v); }
    var m2 = expr.match(/^fl\.([^\s]+)$/);
    if (m2) { var v2 = ctx.fl ? ctx.fl[m2[1]] : undefined; return (v2 === undefined || v2 === null) ? '' : String(v2); }
    if (expr === 'fyclass') return String(ctx.fyclass || '');
    return '';
  });
}
function __dealJson(text) {
  var t = __trim(text);
  if ((t.charAt(0) === '{' && t.charAt(t.length - 1) === '}') || (t.charAt(0) === '[' && t.charAt(t.length - 1) === ']')) {
    try { return JSON.parse(t); } catch (e) { return t; }
  }
  var a = t.indexOf('{');
  var b = t.lastIndexOf('}');
  if (a >= 0 && b > a) {
    try { return JSON.parse(t.slice(a, b + 1)); } catch (e) { return t; }
  }
  try { return JSON.parse(t); } catch (e) { return t; }
}
// JSONPath 子集：$.a.b[0].c
function __jp(obj, path) {
  if (obj == null || !path) return '';
  var p = __trim(path);
  if (p.indexOf('$.') === 0) p = p.slice(2);
  else if (p.charAt(0) === '$') p = p.slice(1);
  if (!p) return obj;
  var cur = obj;
  var parts = p.split('.');
  for (var i = 0; i < parts.length; i++) {
    if (cur == null) return '';
    var seg = parts[i];
    var m = seg.match(/^([^\[]+)\[(\d+)\]$/);
    if (m) { cur = cur[m[1]]; if (cur == null) return ''; cur = cur[parseInt(m[2], 10)]; }
    else cur = cur[seg];
  }
  return cur == null ? '' : cur;
}
function __jpdfh(item, parse) {
  if (!parse || !__trim(parse)) return '';
  var alts = String(parse).split('||');
  for (var i = 0; i < alts.length; i++) {
    var ret = __jp(item, alts[i]);
    if (Array.isArray(ret)) ret = ret.length ? ret[0] : '';
    if (ret && typeof ret === 'object') ret = '';
    if (ret !== '' && ret !== null && ret !== undefined) return String(ret);
  }
  return '';
}
function __jpdfa(data, parse) {
  if (!parse || !__trim(parse)) return [];
  var ret = __jp(data, parse);
  if (Array.isArray(ret) && ret.length === 1 && Array.isArray(ret[0])) return ret[0];
  if (Array.isArray(ret)) return ret;
  return [];
}
function __jppd(item, parse, base) {
  var ret = __jpdfh(item, parse);
  if (ret) return __urljoin(base || MY_URL, ret);
  return ret;
}

// ---------- HTTP（async，替代 drpy 的同步 request） ----------
function __mergeHeaders(extra) {
  var h = {};
  var srcs = [__drpy_rule ? __drpy_rule.headers : null, fetch_params ? fetch_params.headers : null, extra];
  for (var i = 0; i < srcs.length; i++) {
    var s = srcs[i];
    if (s && typeof s === 'object') {
      for (var k in s) {
        var v = s[k];
        if (v === 'PC_UA') v = PC_UA;
        else if (v === 'MOBILE_UA') v = MOBILE_UA;
        else if (v === 'UC_UA') v = UC_UA;
        else if (v === 'IOS_UA') v = IOS_UA;
        else if (v === 'UA') v = UA;
        h[k] = v;
      }
    }
  }
  if (!h['User-Agent'] && !h['user-agent']) h['User-Agent'] = MOBILE_UA;
  return h;
}
async function __rq(url, opts) {
  opts = opts || {};
  var method = String(opts.method || 'GET').toUpperCase();
  var body = null;
  if (typeof opts.body === 'string') body = opts.body;
  else if (opts.body && typeof opts.body === 'object') body = JSON.stringify(opts.body);
  else if (opts.data && typeof opts.data === 'object') {
    method = method === 'GET' ? 'POST' : method;
    var parts = [];
    for (var k in opts.data) parts.push(encodeURIComponent(k) + '=' + encodeURIComponent(opts.data[k]));
    body = parts.join('&');
  } else if (typeof opts.data === 'string') body = opts.data;
  var r = await fv.fetch(url, { method: method, headers: __mergeHeaders(opts.headers), body: body, encoding: __drpy_encoding });
  // 注意：encoding 只是透传给宿主桥的提示。当前桥（js_engine_io.dart）
  // 一律按 UTF-8 解码响应字节，GBK 页面到这里已经是乱码——完整 GBK 解码
  // 需桥返回原始字节后由适配层按 __drpy_encoding 解码（桥侧待办，见文件头）。
  if (r && r.status && r.status >= 400) __fail('请求失败 HTTP ' + r.status + '：' + url);
  return r ? r.text : '';
}
async function request(url, opts) { return __rq(url, opts); }
async function fetch(url, opts) { return __rq(url, opts); }
async function post(url, obj) { obj = obj || {}; obj.method = 'POST'; return __rq(url, obj); }
async function getHtml(url) { return __rq(url, {}); }
async function getCode(url, obj) { return __rq(url, obj || {}); }

// ---------- drpy 全局 ----------
var __drpy_store = {};
function getItem(k, v) { var val = __drpy_store[k]; return (val === undefined || val === null) ? (v || '') : val; }
function setItem(k, v) { __drpy_store[k] = v; }
function clearItem(k) { delete __drpy_store[k]; }
function setResult(d) {
  if (!Array.isArray(d)) return [];
  VODS = [];
  d.forEach(function(it) {
    var obj = { vod_id: it.url || '', vod_name: it.title || '', vod_remarks: it.desc || '', vod_content: it.content || '', vod_pic: it.pic_url || it.img || '' };
    if (it.tname !== undefined) obj.type_name = it.tname || '';
    if (it.tid !== undefined) obj.type_id = it.tid || '';
    if (it.year !== undefined) obj.vod_year = it.year || '';
    if (it.actor !== undefined) obj.vod_actor = it.actor || '';
    if (it.director !== undefined) obj.vod_director = it.director || '';
    if (it.area !== undefined) obj.vod_area = it.area || '';
    VODS.push(obj);
  });
  return VODS;
}
function setResult2(res) { VODS = (res && res.list) || []; return VODS; }
function setHomeResult(res) { if (!res || typeof res !== 'object') return []; return setResult(res.list); }
function buildUrl(url, obj) {
  obj = obj || {};
  if (url.indexOf('?') < 0) url += '?';
  var parts = [];
  for (var k in obj) parts.push(k + '=' + obj[k]);
  if (parts.length) { if (url.charAt(url.length - 1) !== '?') url += '&'; url += parts.join('&'); }
  return url;
}
function urlDeal(v) { return v || ''; }
function urljoin2(a, b) { return __urljoin(a, b); }

// ---------- forEach/map 回调里的网络请求 ----------
// drpy 规则常在 forEach 回调里同步 request()（如 360 二级按线路分页拉取）。
// 改写成 await 后，await 不能留在非 async 回调里，所以把“回调里含 await __rq(”
// 的 forEach/map 改写成 await __forEach/__map(数组, async 回调)：
// 回调里的 return 仍是“跳过本次”，语义不变；其它高阶函数（filter/find/…）
// 回调里有请求则明确抛错，不静默。
async function __forEach(arr, fn) {
  if (!arr || !arr.length) return;
  for (var i = 0; i < arr.length; i++) await fn(arr[i], i, arr);
}
async function __map(arr, fn) {
  var out = [];
  if (!arr || !arr.length) return out;
  for (var i = 0; i < arr.length; i++) out.push(await fn(arr[i], i, arr));
  return out;
}
// 找与 openIdx 处 '(' 匹配的 ')' 下标；跳过字符串/模板/正则/注释里的括号。
function __scanCallEnd(code, openIdx) {
  var depth = 1;
  var i = openIdx + 1;
  var quote = null;
  var esc = false;
  var lineComment = false;
  var blockComment = false;
  var inRegex = false;
  var inClass = false;
  function prevSig(pos) {
    var j = pos - 1;
    while (j >= 0 && (code.charAt(j) === ' ' || code.charAt(j) === '\t' || code.charAt(j) === '\n' || code.charAt(j) === '\r')) j--;
    return j < 0 ? '' : code.charAt(j);
  }
  while (i < code.length) {
    var c = code.charAt(i);
    var n = code.charAt(i + 1);
    if (lineComment) { if (c === '\n') lineComment = false; i++; continue; }
    if (blockComment) { if (c === '*' && n === '/') { blockComment = false; i += 2; continue; } i++; continue; }
    if (inRegex) {
      if (esc) esc = false;
      else if (c === '\\') esc = true;
      else if (c === '[') inClass = true;
      else if (c === ']') inClass = false;
      else if (c === '/' && !inClass) inRegex = false;
      i++; continue;
    }
    if (quote) {
      if (esc) esc = false;
      else if (c === '\\') esc = true;
      else if (c === quote) quote = null;
      i++; continue;
    }
    if (c === '/' && n === '/') { lineComment = true; i += 2; continue; }
    if (c === '/' && n === '*') { blockComment = true; i += 2; continue; }
    if (c === "'" || c === '"' || c === '`') { quote = c; i++; continue; }
    if (c === '/') {
      var p = prevSig(i);
      if (p === '' || '(,=:[!&|?{};'.indexOf(p) >= 0 || /return|typeof|case|delete|void|in|of|new|instanceof/.test(code.slice(Math.max(0, i - 10), i))) { inRegex = true; i++; continue; }
    }
    if (c === '(' || c === '[' || c === '{') depth++;
    else if (c === ')' || c === ']' || c === '}') {
      depth--;
      if (depth === 0) return i;
    }
    i++;
  }
  return -1;
}
// 从 endPos（receiver 末尾）往左扫出完整的 receiver 表达式。
// 三种括号都要数（链式调用 .map(...).filter(...) 的 receiver 本身就带括号）。
function __scanReceiver(code, endPos) {
  var j = endPos;
  while (j >= 0 && (code.charAt(j) === ' ' || code.charAt(j) === '\t' || code.charAt(j) === '\n' || code.charAt(j) === '\r')) j--;
  var depth = 0;
  while (j >= 0) {
    var c = code.charAt(j);
    if (c === ')' || c === ']' || c === '}') depth++;
    else if (c === '(' || c === '[' || c === '{') { depth--; if (depth < 0) break; }
    else if (depth === 0 && !/[A-Za-z0-9_$\.]/.test(c)) break;
    j--;
  }
  return { start: j + 1, text: code.slice(j + 1, endPos + 1) };
}
function __asyncify(code) {
  var out = '';
  var i = 0;
  while (true) {
    var rest = code.slice(i);
    var m = /\.(forEach|map|filter|find|some|every)\s*\(/.exec(rest);
    if (!m) { out += rest; break; }
    var kind = m[1];
    var dotIdx = i + m.index;
    var openIdx = dotIdx + m[0].length - 1;
    var endIdx = __scanCallEnd(code, openIdx);
    if (endIdx < 0) __fail('解析 ' + kind + ' 调用失败（括号不匹配）');
    var recv = __scanReceiver(code, dotIdx - 1);
    if (!recv.text) __fail('解析 ' + kind + ' 调用失败（找不到数组表达式）');
    var callText = code.slice(openIdx + 1, endIdx);
    var hasAwait = callText.indexOf('await __rq(') >= 0;
    // 链式调用（.map(...).filter(...)）的 receiver 在前面已输出过，不能重贴。
    var alreadyEmitted = recv.start < i;
    out += code.slice(i, recv.start);
    // 回调体里还可能嵌套带请求的 forEach/map，递归处理；不含请求的原样返回。
    var inner = __asyncify(callText);
    if (kind === 'forEach' || kind === 'map') {
      if (hasAwait) {
        if (alreadyEmitted) __fail(kind + ' 链式调用回调里有网络请求，暂不支持');
        var helper = kind === 'forEach' ? '__forEach' : '__map';
        out += 'await ' + helper + '(' + recv.text + ', async ' + inner + ')';
      } else if (alreadyEmitted) {
        out += code.slice(i, openIdx + 1) + inner + ')';
      } else {
        out += code.slice(recv.start, openIdx + 1) + inner + ')';
      }
    } else {
      if (hasAwait) __fail(kind + ' 回调里有网络请求，暂不支持');
      if (alreadyEmitted) out += code.slice(i, openIdx + 1) + inner + ')';
      else out += code.slice(recv.start, openIdx + 1) + inner + ')';
    }
    i = endIdx + 1;
  }
  return out;
}

// ---------- js: 里嵌套函数的 async 改写 ----------
// 规则常在 js: 里定义普通 function（如豆瓣规则的 miniapp_request/cate_filter），
// 体内同步 fetch() 被改写成 await __rq() 后，await 落进非 async 函数会报
// "await is only valid in async functions"。这里做传递改写：体内含 await 的
// 函数改成 async；调用了已 async 化的具名函数的调用处补 await、所在函数也
// 改成 async；迭代至不动点。顶层调用（已在 async 包装器内）同样补 await。
// 判定在“抹过”的副本上做：字符串/注释/正则里的内容抹成空格（偏移不变），
// 改动落到原文上。不支持：生成器 function*、对象方法、表达式体箭头函数
// （如 x => fetch(...)，这类回调请走 forEach/map，由 __asyncify 处理）。
function __maskCode(code) {
  var out = '';
  var i = 0;
  var n = code.length;
  var state = 'code'; // code | sq | dq | tpl | line | block | regex
  function prevSig(pos) {
    var j = pos - 1;
    while (j >= 0 && /\s/.test(code.charAt(j))) j--;
    return j < 0 ? '' : code.charAt(j);
  }
  function regexAhead(pos) {
    var p = prevSig(pos);
    if (p === '' || '(,=:[!&|?{};'.indexOf(p) >= 0) return true;
    return /return|typeof|case|delete|void|in|of|new|instanceof/.test(code.slice(Math.max(0, pos - 12), pos));
  }
  while (i < n) {
    var c = code.charAt(i);
    var nx = i + 1 < n ? code.charAt(i + 1) : '';
    if (state === 'line') {
      if (c === '\n') { state = 'code'; out += c; } else out += ' ';
      i++; continue;
    }
    if (state === 'block') {
      if (c === '*' && nx === '/') { state = 'code'; out += '  '; i += 2; continue; }
      out += (c === '\n' ? '\n' : ' '); i++; continue;
    }
    if (state === 'sq' || state === 'dq' || state === 'tpl') {
      var q = state === 'sq' ? "'" : (state === 'dq' ? '"' : '`');
      if (c === '\\') { out += '  '; i += 2; continue; }
      if (c === q) state = 'code';
      out += (c === '\n' ? '\n' : ' '); i++; continue;
    }
    if (state === 'regex') {
      if (c === '\\') { out += '  '; i += 2; continue; }
      if (c === '[') {
        out += ' '; i++;
        while (i < n && code.charAt(i) !== ']') {
          if (code.charAt(i) === '\\') { out += '  '; i += 2; } else { out += ' '; i++; }
        }
        if (i < n) { out += ' '; i++; }
        continue;
      }
      if (c === '/') state = 'code';
      out += ' '; i++; continue;
    }
    if (c === '/' && nx === '/') { state = 'line'; out += '  '; i += 2; continue; }
    if (c === '/' && nx === '*') { state = 'block'; out += '  '; i += 2; continue; }
    if (c === "'") { state = 'sq'; out += ' '; i++; continue; }
    if (c === '"') { state = 'dq'; out += ' '; i++; continue; }
    if (c === '`') { state = 'tpl'; out += ' '; i++; continue; }
    if (c === '/' && regexAhead(i)) { state = 'regex'; out += ' '; i++; continue; }
    out += c; i++;
  }
  return out;
}
// 在抹过的代码里找与 openIdx 处括号匹配的闭括号下标（三种括号都数）。
function __scanPairEnd(code, openIdx) {
  var open = code.charAt(openIdx);
  var close = open === '(' ? ')' : (open === '[' ? ']' : '}');
  var depth = 1;
  var i = openIdx + 1;
  while (i < code.length) {
    var c = code.charAt(i);
    if (c === open) depth++;
    else if (c === close) { depth--; if (depth === 0) return i; }
    i++;
  }
  return -1;
}
// 从 endPos 往左找与之匹配的开括号下标（三种括号都数）。
function __scanPairStart(code, endPos) {
  var close = code.charAt(endPos);
  var open = close === ')' ? '(' : (close === ']' ? '[' : '{');
  var depth = 1;
  var j = endPos - 1;
  while (j >= 0) {
    var c = code.charAt(j);
    if (c === close) depth++;
    else if (c === open) { depth--; if (depth === 0) return j; }
    j--;
  }
  return -1;
}
// 判定一段抹过的代码里有没有对 asyncNames 中某个函数的调用
// （排除定义处、obj.fn()、已 await 的调用）。
function __callsAsync(masked, asyncNames) {
  for (var nm in asyncNames) {
    var re = new RegExp('\\b' + nm + '\\s*\\(', 'g');
    var m;
    while ((m = re.exec(masked)) !== null) {
      var before = masked.slice(0, m.index);
      if (/function\s+$/.test(before)) continue;
      if (/[.]\s*$/.test(before)) continue;
      if (/await\s+$/.test(before)) continue;
      return true;
    }
  }
  return false;
}
function __asyncifyFns(code) {
  var guard = 0;
  var asyncNames = {};
  while (guard++ < 20) {
    var masked = __maskCode(code);
    var spans = [];
    var m;
    var reFn = /\bfunction\b/g;
    while ((m = reFn.exec(masked)) !== null) {
      var fnStart = m.index;
      var j = fnStart + 8;
      while (j < masked.length && /\s/.test(masked.charAt(j))) j++;
      if (masked.charAt(j) === '*') continue; // 生成器不支持
      var name = null;
      var nm = /^[A-Za-z_$][\w$]*/.exec(masked.slice(j));
      if (nm) { name = nm[0]; j += nm[0].length; }
      while (j < masked.length && /\s/.test(masked.charAt(j))) j++;
      if (masked.charAt(j) !== '(') continue;
      var parenEnd = __scanPairEnd(masked, j);
      if (parenEnd < 0) continue;
      var b = parenEnd + 1;
      while (b < masked.length && /\s/.test(masked.charAt(b))) b++;
      if (masked.charAt(b) !== '{') continue;
      var bodyEnd = __scanPairEnd(masked, b);
      if (bodyEnd < 0) continue;
      var already = /async\s*$/.test(masked.slice(0, fnStart));
      spans.push({ start: fnStart, name: name, bodyStart: b, bodyEnd: bodyEnd, already: already, marked: false });
      if (already && name) asyncNames[name] = true;
    }
    var reArr = /=>/g;
    while ((m = reArr.exec(masked)) !== null) {
      var arrIdx = m.index;
      var b2 = arrIdx + 2;
      while (b2 < masked.length && /\s/.test(masked.charAt(b2))) b2++;
      if (masked.charAt(b2) !== '{') continue; // 表达式体不支持
      var bodyEnd2 = __scanPairEnd(masked, b2);
      if (bodyEnd2 < 0) continue;
      var p = arrIdx - 1;
      while (p >= 0 && /\s/.test(masked.charAt(p))) p--;
      var paramStart = -1;
      if (masked.charAt(p) === ')') paramStart = __scanPairStart(masked, p);
      else if (/[A-Za-z0-9_$]/.test(masked.charAt(p))) {
        var q = p;
        while (q >= 0 && /[A-Za-z0-9_$]/.test(masked.charAt(q))) q--;
        paramStart = q + 1;
      }
      if (paramStart < 0) continue;
      var already2 = /async\s*$/.test(masked.slice(0, paramStart));
      var aname = null;
      var before = masked.slice(Math.max(0, paramStart - 80), paramStart);
      var am = /(?:var|let|const)\s+([A-Za-z_$][\w$]*)\s*=\s*$/.exec(before);
      if (am) aname = am[1];
      spans.push({ start: paramStart, name: aname, bodyStart: b2, bodyEnd: bodyEnd2, already: already2, marked: false });
      if (already2 && aname) asyncNames[aname] = true;
    }
    // 子不动点：体内含 await、或调用了已 async 化的具名函数，都要改成 async。
    var subChanged = true;
    while (subChanged) {
      subChanged = false;
      for (var s = 0; s < spans.length; s++) {
        var sp = spans[s];
        if (sp.already || sp.marked) continue;
        var body = masked.slice(sp.bodyStart, sp.bodyEnd + 1);
        if (/\bawait\s/.test(body) || __callsAsync(body, asyncNames)) {
          sp.marked = true;
          if (sp.name) asyncNames[sp.name] = true;
          subChanged = true;
        }
      }
    }
    var edits = [];
    for (var s2 = 0; s2 < spans.length; s2++) {
      if (spans[s2].marked) edits.push({ pos: spans[s2].start, text: 'async ' });
    }
    for (var nm2 in asyncNames) {
      var reCall = new RegExp('\\b' + nm2 + '\\s*\\(', 'g');
      var cm;
      while ((cm = reCall.exec(masked)) !== null) {
        var cs = cm.index;
        var beforeCall = masked.slice(0, cs);
        if (/function\s+$/.test(beforeCall)) continue; // 定义处
        if (/[.]\s*$/.test(beforeCall)) continue; // obj.fn() 不补
        if (/await\s+$/.test(beforeCall)) continue;
        edits.push({ pos: cs, text: 'await ' });
      }
    }
    if (!edits.length) break;
    edits.sort(function(a, b) { return b.pos - a.pos; });
    for (var e = 0; e < edits.length; e++) {
      code = code.slice(0, edits[e].pos) + edits[e].text + code.slice(edits[e].pos);
    }
  }
  return code;
}

// ---------- 迷你 HTML 解析器 + 选择器（供 HTML 规则的 pdfa/pdfh/pd） ----------
var __VOID = { area: 1, base: 1, br: 1, col: 1, embed: 1, hr: 1, img: 1, input: 1, link: 1, meta: 1, param: 1, source: 1, track: 1, wbr: 1 };
function __decodeEnt(s) {
  return String(s).replace(/&(#x[0-9a-fA-F]+|#\d+|amp|lt|gt|quot|apos|nbsp);/g, function(_, e) {
    if (e === 'amp') return '&';
    if (e === 'lt') return '<';
    if (e === 'gt') return '>';
    if (e === 'quot') return '"';
    if (e === 'apos') return "'";
    if (e === 'nbsp') return ' ';
    if (e.charAt(0) === '#') {
      var n = e.charAt(1) === 'x' || e.charAt(1) === 'X' ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10);
      return isNaN(n) ? _ : String.fromCharCode(n);
    }
    return _;
  });
}
function __parseHtml(html) {
  var root = { tag: '#root', attrs: {}, children: [], parent: null };
  var stack = [root];
  var re = /<!--[\s\S]*?-->|<!\[CDATA\[[\s\S]*?\]\]>|<!DOCTYPE[^>]*>|<\/?[a-zA-Z][^>]*>|[^<]+/g;
  var m;
  while ((m = re.exec(String(html))) !== null) {
    var tok = m[0];
    var top = stack[stack.length - 1];
    if (tok.charAt(0) !== '<') { top.children.push({ tag: '#text', text: tok, children: [], parent: top }); continue; }
    if (tok.indexOf('<!--') === 0 || tok.charAt(1) === '!') continue;
    var close = tok.charAt(1) === '/';
    if (close) {
      var name = tok.slice(2, -1).trim().toLowerCase().split(/\s+/)[0];
      for (var i = stack.length - 1; i > 0; i--) {
        if (stack[i].tag === name) { stack.length = i; break; }
      }
      continue;
    }
    var inner = tok.slice(1, -1).trim();
    var selfClose = false;
    if (inner.charAt(inner.length - 1) === '/') { selfClose = true; inner = inner.slice(0, -1).trim(); }
    var sp = inner.search(/\s/);
    var tag = (sp < 0 ? inner : inner.slice(0, sp)).toLowerCase();
    var attrs = {};
    // 属性串从标签名之后开始算，标签名本身不是属性。
    var attrStr = sp < 0 ? '' : inner.slice(sp).trim();
    var attrRe = /([^\s=\/]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?/g;
    var am;
    while ((am = attrRe.exec(attrStr)) !== null) {
      attrs[am[1].toLowerCase()] = __decodeEnt(am[2] !== undefined ? am[2] : (am[3] !== undefined ? am[3] : (am[4] !== undefined ? am[4] : '')));
    }
    var el = { tag: tag, attrs: attrs, children: [], parent: top };
    top.children.push(el);
    if (!selfClose && !__VOID[tag]) stack.push(el);
  }
  return root;
}
function __textOf(n) {
  if (!n) return '';
  if (n.tag === '#text') return __decodeEnt(n.text);
  var s = '';
  for (var i = 0; i < n.children.length; i++) s += __textOf(n.children[i]);
  return s;
}
function __outerHtml(n) {
  if (!n) return '';
  if (n.tag === '#text') return n.text;
  if (n.tag === '#root') return __innerHtml(n);
  var a = '';
  for (var k in n.attrs) a += ' ' + k + '="' + String(n.attrs[k]).replace(/&/g, '&amp;').replace(/"/g, '&quot;') + '"';
  if (__VOID[n.tag]) return '<' + n.tag + a + '>';
  return '<' + n.tag + a + '>' + __innerHtml(n) + '</' + n.tag + '>';
}
function __innerHtml(n) {
  var s = '';
  for (var i = 0; i < (n.children || []).length; i++) s += __outerHtml(n.children[i]);
  return s;
}
function __matchCompound(el, comp) {
  if (!el || el.tag === '#text' || el.tag === '#root') return false;
  var tag = comp.tag, cls = comp.cls, id = comp.id, attrs = comp.attrs;
  if (tag && tag !== '*' && el.tag !== tag) return false;
  if (id && (el.attrs.id || '') !== id) return false;
  for (var i = 0; i < cls.length; i++) {
    var have = (' ' + (el.attrs['class'] || '') + ' ').replace(/\s+/g, ' ');
    if (have.indexOf(' ' + cls[i] + ' ') < 0) return false;
  }
  for (var j = 0; j < attrs.length; j++) {
    var a = attrs[j];
    var v = el.attrs[a.k];
    if (v === undefined) return false;
    if (a.v !== null && v !== a.v) return false;
  }
  return true;
}
function __parseCompound(s) {
  var comp = { tag: null, cls: [], id: null, attrs: [], pseudos: [] };
  var rest = s;
  // 伪类可多个连写（如 class_parse 的 li:gt(0):lt(7)），按原始下标逐个过滤；
  // eq 支持负数（如模板二级的 p:eq(-2) 取倒数第 2 个）。:eq(#id) 不是数字，
  // 不认作伪类（详情 lists 里调用方先把 #id 换成具体下标）。
  var pm;
  var pseudoRe = /:(eq|first|last|lt|gt)(?:\((-?\d*)\))?/g;
  while ((pm = pseudoRe.exec(rest)) !== null) {
    if (pm[1] === 'eq') comp.pseudos.push({ k: 'eq', n: parseInt(pm[2] || '0', 10) });
    else if (pm[1] === 'lt') comp.pseudos.push({ k: 'lt', n: parseInt(pm[2] || '0', 10) });
    else if (pm[1] === 'gt') comp.pseudos.push({ k: 'gt', n: parseInt(pm[2] || '0', 10) });
    else if (pm[1] === 'first') comp.pseudos.push({ k: 'eq', n: 0 });
    else if (pm[1] === 'last') comp.pseudos.push({ k: 'last', n: 0 });
  }
  rest = rest.replace(/:(eq|first|last|lt|gt)(?:\((-?\d*)\))?/g, '');
  var tm = rest.match(/^([a-zA-Z][a-zA-Z0-9_-]*|\*)/);
  if (tm) { comp.tag = tm[1].toLowerCase(); rest = rest.slice(tm[1].length); }
  var rm;
  var clsRe = /\.([a-zA-Z0-9_-]+)/g;
  while ((rm = clsRe.exec(rest)) !== null) comp.cls.push(rm[1]);
  var idm = rest.match(/#([a-zA-Z0-9_-]+)/);
  if (idm) comp.id = idm[1];
  var atRe = /\[([a-zA-Z0-9_-]+)(?:=("[^"]*"|'[^']*'|[^\]]+))?\]/g;
  var am2;
  while ((am2 = atRe.exec(rest)) !== null) {
    var v = am2[2] === undefined ? null : am2[2].replace(/^["']|["']$/g, '');
    comp.attrs.push({ k: am2[1].toLowerCase(), v: v });
  }
  return comp;
}
function __descendants(root, comp) {
  var out = [];
  function walk(n) {
    for (var i = 0; i < (n.children || []).length; i++) {
      var c = n.children[i];
      if (c.tag !== '#text' && __matchCompound(c, comp)) out.push(c);
      walk(c);
    }
  }
  walk(root);
  return out;
}
function __selectAll(context, selector) {
  var parts = __trim(selector).split(/\s+/);
  var current = [context];
  for (var i = 0; i < parts.length; i++) {
    var comp = __parseCompound(parts[i]);
    var next = [];
    for (var j = 0; j < current.length; j++) {
      // 首段选择器也匹配上下文元素本身：pdfa 取到的节点自己就可能带
      // 目标 class/属性（好趣 lists 的 pd(it, '.tab-item&&data-player')，
      // it 就是那个 li）。#root 不会匹配任何真实选择器，字符串 HTML 不受影响。
      if (i === 0 && __matchCompound(current[j], comp)) next.push(current[j]);
      next = next.concat(__descendants(current[j], comp));
    }
    if (comp.pseudos.length) {
      // 多个伪类按原始下标逐个过滤（li:gt(0):lt(7) 即下标 1..6），
      // 单个时与旧行为一致；eq 负数按倒数计。
      var kept = [];
      for (var pi = 0; pi < next.length; pi++) {
        var ok = true;
        for (var qi = 0; qi < comp.pseudos.length; qi++) {
          var ps = comp.pseudos[qi];
          if (ps.k === 'eq') { var ei = ps.n < 0 ? next.length + ps.n : ps.n; if (pi !== ei) ok = false; }
          else if (ps.k === 'last') { if (pi !== next.length - 1) ok = false; }
          else if (ps.k === 'lt') { if (!(pi < ps.n)) ok = false; }
          else if (ps.k === 'gt') { if (!(pi > ps.n)) ok = false; }
          if (!ok) break;
        }
        if (ok) kept.push(next[pi]);
      }
      next = kept;
    }
    current = next;
    if (!current.length) break;
  }
  return current;
}
function __asNode(html) {
  if (html && typeof html === 'object' && html.tag) return html;
  return __parseHtml(html || '');
}
function pdfa(html, parse) {
  if (typeof parse === 'string' && parse.indexOf('json:') === 0) {
    var data = (typeof html === 'string') ? __dealJson(html) : html;
    return __jpdfa(data, parse.slice(5));
  }
  if (!parse || !__trim(parse)) return [];
  // 选择器里的 && 是后代连接（body&&.col 即 body .col），不是操作符。
  var sel = String(parse || '').replace(/&&/g, ' ');
  var ctx = __asNode(html);
  var nodes = __selectAll(ctx, sel);
  nodes.forEach(function(n) { if (!n.toString || n.toString === Object.prototype.toString) { n.toString = function() { return __outerHtml(n); }; } });
  return nodes;
}
function pdfh(html, parse) {
  var p = String(parse || '');
  if (!__trim(p)) return '';
  // 最后一个 && 才分隔操作符（body&&script&&Html：选择器是 body script，
  // 操作符是 Html；旧写法取第一个 && 会把 script&&Html 当属性名）。
  var idx = p.lastIndexOf('&&');
  var sel = idx >= 0 ? p.slice(0, idx) : p;
  var op = idx >= 0 ? p.slice(idx + 2) : 'Text';
  sel = sel.replace(/&&/g, ' ');
  var ctx = __asNode(html);
  var target = ctx;
  if (__trim(sel) && __trim(sel) !== 'body') {
    var found = __selectAll(ctx, sel);
    if (!found.length) return '';
    target = found[0];
  } else if (__trim(sel) === 'body') {
    var b = __selectAll(ctx, 'body');
    if (b.length) target = b[0];
    // 没找到 <body> 时，'body' 就是上下文元素本身（pdfa 返回的单个元素），
    // Html 要返回它自己的 outer HTML（属性如 ep_slug 在元素自己身上），
    // 而不是 inner HTML；Text 两种情况一样。
  }
  if (op === 'Text') return __trim(__textOf(target));
  if (op === 'Html') {
    if (__trim(sel) === 'body' && target === ctx && ctx.tag !== 'body') return __outerHtml(target);
    return __innerHtml(target);
  }
  var v = target.attrs ? target.attrs[op.toLowerCase()] : undefined;
  return v === undefined ? '' : String(v);
}
function pd(html, parse, base) {
  var p = String(parse || '');
  if (!__trim(p)) return '';
  var ret = pdfh(html, p);
  if (!ret) return ret;
  var op = p.lastIndexOf('&&') >= 0 ? p.slice(p.lastIndexOf('&&') + 2) : '';
  if (/(url|src|href|-original|-src|-play|-url|style)$/i.test(op || p)) {
    if (/^(ftp|magnet|thunder|ws):/i.test(ret)) return ret;
    if (/https?:\/\//.test(ret)) return ret.slice(ret.indexOf('http'));
    return __urljoin(base || MY_URL || HOST, ret);
  }
  return ret;
}

// drpy2 的 jsp 命名空间（磁力熊、好趣的 lazy/二级都用 jsp.pdfh/pdfa/pd）。
var jsp = { pdfh: pdfh, pdfa: pdfa, pd: pd };
// drpy 常用全局（优酷/豆瓣规则用）：stringify 即 JSON.stringify，
// encodeUrl 即 encodeURIComponent。
function stringify(v) { return JSON.stringify(v); }
function encodeUrl(s) { return encodeURIComponent(s); }
function decodeUrl(s) { return decodeURIComponent(s); }

// ---------- js: 函数体改写执行 ----------
async function __runJs(code, env) {
  var body = String(code);
  if (body.indexOf('js:') === 0) body = body.slice(3);
  body = body.replace(/\brequest\s*\(/g, 'await __rq(');
  body = body.replace(/\bfetch\s*\(/g, 'await __rq(');
  body = __asyncify(body);
  body = __asyncifyFns(body);
  VODS = [];
  VOD = {};
  var __env = { input: env.input, cateObj: env.cateObj, MY_PAGE: env.MY_PAGE, MY_URL: env.MY_URL, HOST: HOST, MY_FL: env.MY_FL || {}, TYPE: env.TYPE || 'cate', MY_CATE: env.MY_CATE || '', html: env.html || '' };
  var pre = 'var input = __env.input; var cateObj = __env.cateObj; var MY_PAGE = __env.MY_PAGE; var MY_URL = __env.MY_URL; var HOST = __env.HOST; var MY_FL = __env.MY_FL; var TYPE = __env.TYPE; var MY_CATE = __env.MY_CATE; var html = __env.html; var desc = "";';
  var post = '\n;__env.input = input; __env.VODS = VODS; __env.VOD = VOD; __env.TABS = TABS; __env.LISTS = LISTS; __env.MY_CATE = MY_CATE;';
  // 规则体放在内层 async 函数里跑：规则常 `let html = ...` 声明变量，
  // 与外层 pre 的 `var html` 同作用域会报重声明；内层声明遮蔽外层即合法，
  // 而规则对 input/MY_CATE 等的普通赋值仍写到外层变量，post 能取到。
  var fn = eval('(async function(){\n' + pre + '\n;await (async function(){\n' + body + '\n})();\n' + post + '\n})');
  await fn();
  if (__env.VODS === undefined) __env.VODS = VODS;
  if (__env.VOD === undefined) __env.VOD = VOD;
  return __env;
}

// ---------- hostJs：加载时跑一次的取站脚本（v18 G2） ----------
// 与 __runJs 同款改写（request(/fetch( → await __rq(，forEach/map 与嵌套
// 函数 async 化），但 HOST 是函数的局部变量：进函数时取当前全局 HOST，
// 脚本里对 HOST 的赋值写回局部变量，跑完返回给调用方写回全局 HOST。
// print/jsp/PC_UA 等全局直接可用。失败抛错，由调用方决定，不静默。
async function __runHostJs(code) {
  var body = String(code);
  body = body.replace(/\brequest\s*\(/g, 'await __rq(');
  body = body.replace(/\bfetch\s*\(/g, 'await __rq(');
  body = __asyncify(body);
  body = __asyncifyFns(body);
  var __host = HOST;
  var fn = eval('(async function(){ var HOST = __host; ' + body + '; return HOST; })');
  return await fn();
}

// ---------- 列表解析 ----------
function __applyPicRules(vods) {
  for (var i = 0; i < vods.length; i++) {
    var pic = vods[i].vod_pic || '';
    if (pic && pic.indexOf('http') === 0) {
      if (__drpy_rule['图片替换'] && __drpy_rule['图片替换'].indexOf('=>') >= 0) {
        var parts = __drpy_rule['图片替换'].split('=>');
        pic = pic.replace(parts[0], parts[1] || '');
      }
      if (__drpy_rule['图片来源']) pic = pic + __drpy_rule['图片来源'];
    }
    vods[i].vod_pic = pic;
  }
  return vods;
}
function __parseJsonList(text, spec, tid, inputUrl, withTid) {
  var p = spec.slice(5).split(';');
  if (p.length < 5) __fail('json: 选择器字段不足（需 5 段以上）：' + spec);
  for (var i = 0; i < p.length; i++) p[i] = __trim(p[i]);
  var data = __dealJson(text);
  var list = __jpdfa(data, p[0]);
  var out = [];
  for (var j = 0; j < list.length; j++) {
    var it = list[j];
    var idParts = p[4].split('+');
    var links = [];
    for (var k = 0; k < idParts.length; k++) {
      links.push(__drpy_rule.detailUrl ? __jpdfh(it, __trim(idParts[k])) : __jppd(it, __trim(idParts[k]), inputUrl));
    }
    var link = links.join('$');
    var vodId = (withTid && __drpy_rule.detailUrl) ? tid + '$' + link : link;
    out.push({
      vod_id: vodId,
      vod_name: __jpdfh(it, p[1]).replace(/\n|\t/g, '').trim(),
      vod_pic: __jppd(it, p[2], inputUrl),
      vod_remarks: __jpdfh(it, p[3]).replace(/\n|\t/g, '').trim(),
      vod_content: p.length > 5 ? __jpdfh(it, p[5]) : ''
    });
  }
  return __applyPicRules(out);
}
async function __execList(spec, inputUrl, tid, pg, extend, withTid) {
  if (spec == null || spec === '') __fail('规则缺少一级/搜索解析');
  if (typeof spec === 'string' && spec.indexOf('js:') === 0) {
    var env = await __runJs(spec, { input: inputUrl, cateObj: { tid: tid, pg: pg, extend: extend }, MY_PAGE: pg, MY_URL: inputUrl, HOST: HOST, MY_FL: extend, TYPE: 'cate', MY_CATE: tid });
    return __applyPicRules(env.VODS || VODS || []);
  }
  if (typeof spec === 'string' && spec.indexOf('json:') === 0) {
    var text = await __rq(inputUrl);
    return __parseJsonList(text, spec, tid, inputUrl, !!withTid);
  }
  if (typeof spec === 'string') {
    var text2 = await __rq(inputUrl);
    return __parseSelectorList(text2, spec, tid, inputUrl, !!withTid);
  }
  __fail('列表解析暂不支持该写法：' + String(spec).slice(0, 60));
  return [];
}
// CSS 选择器串列表：list;title;pic;remark;id[;desc]，每段是 选择器&&操作符
// （操作符 Text/Html/属性名；空段即空值）。腾讯视频的推荐、好趣的一级/搜索
// 都用这种写法；id 段在有 detailUrl 时取原值（再加 fyclass$ 前缀），
// 否则按相对地址解析。
function __parseSelectorList(text, spec, tid, inputUrl, withTid) {
  var p = String(spec).split(';');
  if (p.length < 5) __fail('列表选择器字段不足（需 5 段以上）：' + spec);
  for (var i = 0; i < p.length; i++) p[i] = __trim(p[i]);
  var list = pdfa(text, p[0]);
  var out = [];
  for (var j = 0; j < list.length; j++) {
    var it = list[j];
    var id = __drpy_rule.detailUrl ? pdfh(it, p[4]) : pd(it, p[4], inputUrl);
    var vodId = (withTid && __drpy_rule.detailUrl) ? tid + '$' + id : id;
    out.push({
      vod_id: vodId,
      vod_name: pdfh(it, p[1]),
      vod_pic: pd(it, p[2], inputUrl),
      vod_remarks: pdfh(it, p[3]),
      vod_content: p.length > 5 ? pdfh(it, p[5]) : ''
    });
  }
  return __applyPicRules(out);
}
// 详情对象式 tabs/lists 的选择器串解析（v18 G2，模板二级用这种写法）。
// tabs 取节点文本（tab_text 覆盖时按该选择器取，取不到回落节点文本）；
// 每组 lists 把选择器里的 #id 换成当前 tab 下标再取节点，标题默认节点文本
// （list_text 覆盖，取不到回落）、链接默认 a&&href（list_url 覆盖，
// 取不到回落）；tab_exclude（'|' 分隔）/ tab_remove（数组或 '|' 分隔）
// 命中的 tab 连同其列表一起去掉。无 tabs 但有 lists 时按第 0 组取一次。
function __detailTabsLists(dhtml, spec, url) {
  var tabs = [];
  var lists = [];
  var tabSpec = spec.tabs ? String(spec.tabs) : '';
  var listSpec = spec.lists ? String(spec.lists) : '';
  var excludes = [];
  if (spec.tab_exclude) excludes = excludes.concat(String(spec.tab_exclude).split('|'));
  if (spec.tab_remove) {
    var tr = spec.tab_remove;
    if (typeof tr === 'string') excludes = excludes.concat(tr.split('|'));
    else if (Array.isArray(tr)) excludes = excludes.concat(tr);
  }
  function excluded(t) {
    for (var e = 0; e < excludes.length; e++) {
      var x = __trim(excludes[e]);
      if (x && t.indexOf(x) >= 0) return true;
    }
    return false;
  }
  function oneList(ls) {
    var items = ls ? pdfa(dhtml, ls) : [];
    var one = [];
    for (var j = 0; j < items.length; j++) {
      var title = spec.list_text ? pdfh(items[j], spec.list_text) : '';
      if (!title) title = __trim(__textOf(items[j]));
      var link = spec.list_url ? pd(items[j], spec.list_url, url) : '';
      if (!link) link = pd(items[j], 'a&&href', url);
      if (!title && !link) continue;
      one.push({ title: title, url: link });
    }
    return one;
  }
  var tabNodes = tabSpec ? pdfa(dhtml, tabSpec) : [];
  for (var i = 0; i < tabNodes.length; i++) {
    var t = spec.tab_text ? pdfh(tabNodes[i], spec.tab_text) : '';
    if (!t) t = __trim(__textOf(tabNodes[i]));
    if (!t || excluded(t)) continue;
    tabs.push(t);
    var ls = listSpec ? listSpec.split('#id').join(String(tabs.length - 1)) : '';
    lists.push(oneList(ls));
  }
  if (!tabs.length && listSpec) {
    var one0 = oneList(listSpec.split('#id').join('0'));
    if (one0.length) { tabs.push('播放源'); lists.push(one0); }
  }
  return { tabs: tabs, lists: lists };
}

// 详情对象字段里 ';' 分隔的是多个候选选择器，取第一个非空结果
// （好趣二级 title 的 strong.t&&Text;.v-top&&a:eq(1)&&Text；';;;;' 即全空）。
function __pdfhFirst(html, spec) {
  if (!spec || !__trim(spec)) return '';
  var parts = String(spec).split(';');
  for (var i = 0; i < parts.length; i++) {
    var v = pdfh(html, parts[i]);
    if (v) return v;
  }
  return '';
}

// ---------- URL 模板 ----------
function __homeUrl() { return __drpy_rule.homeUrl || HOST; }
function __cateUrl(tid, pg, extend) {
  var url = __repAll(__drpy_rule.url || '', 'fyclass', tid);
  if (url.indexOf('[') >= 0 && url.indexOf(']') >= 0) {
    if (pg === 1) url = url.split('[')[1].split(']')[0];
    else url = url.split('[')[0];
  }
  if (__drpy_rule.filter_url) {
    if (!/fyfilter/.test(url)) {
      if (url.charAt(url.length - 1) !== '&' && __drpy_rule.filter_url.charAt(0) !== '&') url += '&';
      url += __drpy_rule.filter_url;
    } else {
      url = url.replace('fyfilter', __drpy_rule.filter_url);
    }
    url = __repAll(url, 'fyclass', tid);
    var fl = {};
    if (__drpy_rule.filter_def && typeof __drpy_rule.filter_def === 'object' && __drpy_rule.filter_def[tid]) {
      fl = JSON.parse(JSON.stringify(__drpy_rule.filter_def[tid]));
    }
    if (extend) { for (var k in extend) fl[k] = extend[k]; }
    url = __jinja(url, { fl: fl, fyclass: tid });
  }
  if (/fypage/.test(url)) {
    var m = url.match(/\([^()]*fypage[^()]*\)/);
    if (m) {
      var expr = __repAll(m[0].slice(1, -1), 'fypage', String(pg));
      var val = pg;
      try { val = eval(expr); } catch (e) { val = pg; }
      url = url.replace(m[0], String(val));
    }
    url = __repAll(url, 'fypage', String(pg));
    // 嵌套括号表达式（如 ((fypage-1)*21)）：内层算完后外层还剩 (0*21)，
    // 再把纯算术括号组逐个求值；含字母的括号不动。
    url = url.replace(/\(([\d\s+\-*/.]+)\)/g, function(_, e2) {
      try { return String(eval(e2)); } catch (e3) { return '(' + e2 + ')'; }
    });
  }
  return __abs(url, HOST);
}
async function __classes() {
  var rule = __drpy_rule;
  if (rule.class_name && rule.class_url) {
    var names = String(rule.class_name).split('&');
    var urls = String(rule.class_url).split('&');
    var out = [];
    var n = Math.min(names.length, urls.length);
    for (var i = 0; i < n; i++) out.push({ type_id: urls[i], type_name: names[i] });
    return out;
  }
  if (rule.class_parse) return await __parseClasses(rule.class_parse);
  return [];
}
// class_parse（v18 G2）：'选择器;标题选择器;链接选择器;正则'，拉首页解析。
// 如 LIBVIO '.stui-header__menu li:gt(0):lt(7);a&&Text;a&&href;/(\\d+).html'。
// 正则取第 1 个捕获组，无捕获组取整个匹配，匹配不上取原链接；js: 写法暂不支持。
async function __parseClasses(spec) {
  if (typeof spec === 'string' && spec.indexOf('js:') === 0) __fail('分类解析（class_parse）的 js: 写法暂不支持');
  var p = String(spec).split(';');
  if (p.length < 3) __fail('class_parse 字段不足（需 选择器;标题;链接[;正则]）：' + spec);
  var html = await __rq(__homeUrl());
  var nodes = pdfa(html, p[0]);
  var out = [];
  var re = null;
  if (p.length > 3 && __trim(p[3])) {
    var pat = __trim(p[3]);
    if (pat.charAt(0) === '/' && pat.lastIndexOf('/') > 0) pat = pat.slice(1, pat.lastIndexOf('/'));
    try { re = new RegExp(pat); } catch (e) { re = null; }
  }
  for (var i = 0; i < nodes.length; i++) {
    var name = pdfh(nodes[i], p[1]);
    var href = pdfh(nodes[i], p[2]);
    if (!name || !href) continue;
    var tid = href;
    if (re) { var m = href.match(re); if (m) tid = (m[1] !== undefined && m[1] !== '') ? m[1] : m[0]; }
    out.push({ type_id: tid, type_name: name });
  }
  return out;
}
// ---------- muban 模板（v18 G2） ----------
// drpy 内置模板字典的子集：只含 32 条试跑规则用到的首图、首图2、mxone5、
// mxpro 四个模板，字段逐字取自 drpy 上游 muban 模块
// （saajnn/hipy-server，app/t4/qjs_drpy/qjs_module_muban.js）。
// 每次调用都返回全新对象字面量，规则改模板字段不跨规则泄漏。
// 注意：模板里的 class_parse / 一级 / 二级 / 搜索都是选择器串，由本适配器
// 的 pdfa/pdfh/pd 与 __parseClasses 解析；lazy 为 '' 时不走 play 解析。
function __mubanTemplates() {
  return {
    mxpro: {
      title: '',
      host: '',
      url: '/vodshow/fyclass--------fypage---.html',
      searchUrl: '/vodsearch/**----------fypage---.html',
      searchable: 2,
      quickSearch: 0,
      filterable: 0,
      headers: { 'User-Agent': 'MOBILE_UA' },
      class_parse: '.navbar-items li:gt(2):lt(8);a&&Text;a&&href;/(\\d+).html',
      play_parse: true,
      lazy: '',
      limit: 6,
      推荐: '.tab-list.active;a.module-poster-item.module-item;.module-poster-item-title&&Text;.lazyload&&data-original;.module-item-note&&Text;a&&href',
      double: true,
      一级: 'body a.module-poster-item.module-item;a&&title;.lazyload&&data-original;.module-item-note&&Text;a&&href',
      二级: {
        title: 'h1&&Text;.module-info-tag&&Text',
        img: '.lazyload&&data-original',
        desc: '.module-info-item:eq(1)&&Text;.module-info-item:eq(2)&&Text;.module-info-item:eq(3)&&Text',
        content: '.module-info-introduction&&Text',
        tabs: '.module-tab-item',
        lists: '.module-play-list:eq(#id) a'
      },
      搜索: 'body .module-item;.module-card-item-title&&Text;.lazyload&&data-original;.module-item-note&&Text;a&&href;.module-info-item-content&&Text'
    },
    mxone5: {
      title: '',
      host: '',
      url: '/show/fyclass--------fypage---.html',
      searchUrl: '/search/**----------fypage---.html',
      searchable: 2,
      quickSearch: 0,
      filterable: 0,
      class_parse: '.nav-menu-items&&li;a&&Text;a&&href;.*/(.*?).html',
      play_parse: true,
      lazy: '',
      limit: 6,
      推荐: '.module-list;.module-items&&.module-item;a&&title;img&&data-src;.module-item-text&&Text;a&&href',
      double: true,
      一级: '.module-items .module-item;a&&title;img&&data-src;.module-item-text&&Text;a&&href',
      二级: {
        title: 'h1&&Text;.tag-link&&Text',
        img: '.module-item-pic&&img&&data-src',
        desc: '.video-info-items:eq(0)&&Text;.video-info-items:eq(1)&&Text;.video-info-items:eq(2)&&Text;.video-info-items:eq(3)&&Text',
        content: '.vod_content&&Text',
        tabs: '.module-tab-item',
        lists: '.module-player-list:eq(#id)&&.scroll-content&&a'
      },
      搜索: '.module-items .module-search-item;a&&title;img&&data-src;.video-serial&&Text;a&&href'
    },
    首图: {
      title: '',
      host: '',
      url: '/vodshow/fyclass--------fypage---/',
      searchUrl: '/vodsearch/**----------fypage---.html',
      searchable: 2,
      quickSearch: 0,
      filterable: 0,
      headers: { 'User-Agent': 'MOBILE_UA' },
      class_parse: '.myui-header__menu li.hidden-sm:gt(0):lt(5);a&&Text;a&&href;/(\\d+).html',
      play_parse: true,
      lazy: '',
      limit: 6,
      推荐: 'ul.myui-vodlist.clearfix;li;a&&title;a&&data-original;.pic-text&&Text;a&&href',
      double: true,
      一级: '.myui-vodlist li;a&&title;a&&data-original;.pic-text&&Text;a&&href',
      二级: {
        title: '.myui-content__detail .title&&Text;.myui-content__detail p:eq(-2)&&Text',
        img: '.myui-content__thumb .lazyload&&data-original',
        desc: '.myui-content__detail p:eq(0)&&Text;.myui-content__detail p:eq(1)&&Text;.myui-content__detail p:eq(2)&&Text',
        content: '.content&&Text',
        tabs: '.nav-tabs:eq(0) li',
        lists: '.myui-content__list:eq(#id) li'
      },
      搜索: '#searchList li;a&&title;.lazyload&&data-original;.text-muted&&Text;a&&href;.text-muted:eq(-1)&&Text'
    },
    首图2: {
      title: '',
      host: '',
      url: '/list/fyclass-fypage.html',
      searchUrl: '/vodsearch/**----------fypage---.html',
      searchable: 2,
      quickSearch: 0,
      filterable: 0,
      headers: { 'User-Agent': 'UC_UA' },
      class_parse: '.stui-header__menu li:gt(0):lt(7);a&&Text;a&&href;.*/(.*?).html',
      play_parse: true,
      lazy: '',
      limit: 6,
      推荐: 'ul.stui-vodlist.clearfix;li;a&&title;.lazyload&&data-original;.pic-text&&Text;a&&href',
      double: true,
      一级: '.stui-vodlist li;a&&title;a&&data-original;.pic-text&&Text;a&&href',
      二级: {
        title: '.stui-content__detail .title&&Text;.stui-content__detail p:eq(-2)&&Text',
        img: '.stui-content__thumb .lazyload&&data-original',
        desc: '.stui-content__detail p:eq(0)&&Text;.stui-content__detail p:eq(1)&&Text;.stui-content__detail p:eq(2)&&Text',
        content: '.detail&&Text',
        tabs: '.stui-vodlist__head h3',
        lists: '.stui-content__playlist:eq(#id) li'
      },
      搜索: 'ul.stui-vodlist__media:eq(0),ul.stui-vodlist:eq(0),#searchList li;a&&title;.lazyload&&data-original;.text-muted&&Text;a&&href;.text-muted:eq(-1)&&Text',
      搜索1: 'ul.stui-vodlist&&li;a&&title;.lazyload&&data-original;.text-muted&&Text;a&&href;.text-muted:eq(-1)&&Text',
      搜索2: 'ul.stui-vodlist__media&&li;a&&title;.lazyload&&data-original;.text-muted&&Text;a&&href;.text-muted:eq(-1)&&Text'
    }
  };
}

function __loadRule(text) {
  var $js = { toString: function(f) { var s = Function.prototype.toString.call(f); return s.replace(/^\(\)(\s+)?=>(\s+)?\{/, 'js:').replace(/\}$/, ''); } };
  // 模板每次加载都换全新副本：规则常在 var rule 之前改 muban.X.二级.xxx，
  // 改动只应影响本次加载（上游 getMubans 同款深拷贝语义）。
  muban = __mubanTemplates();
  var rule = null;
  eval(text);
  if (!rule || typeof rule !== 'object') __fail('规则文件里没有 var rule 对象');
  return rule;
}
async function __normalizeRule(rule) {
  // 模板继承（v18 G2）：rule.模板 命名已内置模板时，模板字段作默认值，
  // 规则自身的字段覆盖（浅合并，与 drpy 的 Object.assign(rule, 模板, 规则)
  // 同款；规则先改 muban.X.二级.xxx 的写法在 __loadRule 的 eval 里已落在
  // 本次的模板副本上，合并时一并带上）。未知模板名抛错，不静默。
  // 注意：Object.assign(muban.首图, {...}) 写法的规则本身就是模板对象，
  // 无 模板 字段，合并分支不触发，直接沿用模板字段。
  var tplName = rule['模板'];
  if (tplName) {
    var tpl = muban[tplName];
    if (!tpl) __fail('规则使用了未内置的模板：' + tplName + '（已内置：首图、首图2、mxone5、mxpro）');
    for (var k in tpl) { if (rule[k] === undefined) rule[k] = tpl[k]; }
  }
  rule.host = (rule.host || '').replace(/\/+$/, '');
  HOST = rule.host;
  __drpy_title = rule.title || '';
  // hostJs（v18 G2）：规则内嵌的取站 JS 片段，加载时跑一次，常用来跟随
  // 跳转后的真实 HOST（如 555 电影取 .row:eq(2) 的链接拼 /api.php/app/、
  // 厂长资源取 h3 a 的链接）。drpy 里是同步 request()，这里按 __runJs
  // 同款改写成 async 跑；跑完把新 HOST 写回全局并重新拼各 URL 字段。
  // 失败（取不到新 HOST、请求失败）就抛错，不静默回落旧 HOST。
  if (rule.hostJs) {
    var newHost = await __runHostJs(rule.hostJs);
    if (!newHost || !__trim(newHost)) __fail('hostJs 未取到新 HOST');
    HOST = __abs(__trim(newHost), HOST).replace(/\/+$/, '');
    rule.host = HOST;
  }
  // 编码指目标站点的页面编码（如好趣的 GBK），不是规则文件本身的编码。
  // 规则照常加载；编码随请求透传给 fv.fetch（见 __rq），由宿主桥解码。
  // 桥目前只按 UTF-8 解码（js_engine_io.dart），GBK 页面在应用内仍会乱码，
  // 见文件头注释；Node 回归 harness 里用 TextDecoder('gbk') 模拟桥已支持的情况。
  var enc = rule.encoding || rule['编码'] || '';
  __drpy_encoding = enc ? String(enc).toLowerCase() : 'utf-8';
  var senc = rule['搜索编码'] || '';
  __drpy_search_encoding = senc ? String(senc).toLowerCase() : '';
  if (rule['二级访问前']) __fail('规则使用了二级访问前，暂不支持');
  function joinField(v) {
    if (!v) return '';
    // HOST 可能是带路径的目录（如 hostJs 改写后的 .../api.php/app），拼相对
    // URL 时必须当目录处理：__urljoin 会把无斜杠结尾的末段当文件名丢掉。
    var hostDir = HOST + '/';
    if (v.indexOf('[') >= 0 && v.indexOf(']') >= 0) {
      var a = v.split('[')[0];
      var b = v.split('[')[1].split(']')[0];
      return __urljoin(hostDir, a) + '[' + __urljoin(hostDir, b) + ']';
    }
    return __urljoin(hostDir, v);
  }
  rule.homeUrl = (HOST && rule.homeUrl) ? __urljoin(HOST + '/', rule.homeUrl) : (rule.homeUrl || HOST);
  rule.url = (HOST && rule.url) ? joinField(rule.url) : (rule.url || '');
  rule.searchUrl = (HOST && rule.searchUrl) ? joinField(rule.searchUrl) : (rule.searchUrl || '');
  rule.detailUrl = (HOST && rule.detailUrl) ? __urljoin(HOST + '/', rule.detailUrl) : (rule.detailUrl || '');
  fetch_params = { headers: rule.headers || {} };
  oheaders = rule.headers || {};
  return rule;
}

// ---------- v1 spider 对象 ----------
var spider = {
  async init(ruleText) {
    var rule = __loadRule(ruleText);
    __drpy_rule = await __normalizeRule(rule);
  },
  async home(includeList) {
    if (!__drpy_rule) __fail('规则未加载');
    var classes = await __classes();
    var list = [];
    if (includeList) {
      var rec = __drpy_rule['推荐'];
      if (rec && rec !== '') {
        if (rec === '*') list = await __execList(__drpy_rule['一级'], __homeUrl(), '', 1, null, false);
        else list = await __execList(rec, __homeUrl(), '', 1, null, false);
      }
    }
    return { class: classes, list: list };
  },
  async category(tid, pg) {
    if (!__drpy_rule) __fail('规则未加载');
    var url = __cateUrl(tid, pg, null);
    var list = await __execList(__drpy_rule['一级'], url, tid, pg, null, true);
    return { list: list, page: pg };
  },
  async search(wd, pg) {
    if (!__drpy_rule) __fail('规则未加载');
    if (!__drpy_rule.searchUrl) __fail('规则不支持搜索（无 searchUrl）');
    var url = __abs(__repAll(__repAll(__drpy_rule.searchUrl, '**', encodeURIComponent(wd)), 'fypage', String(pg || 1)), HOST);
    var list = await __execList(__drpy_rule['搜索'], url, '', pg || 1, null, false);
    return { list: list, page: pg || 1 };
  },
  async detail(id) {
    if (!__drpy_rule) __fail('规则未加载');
    var orId = String(id);
    var vodUrl = orId.split('@@')[0];
    var fyclass = '';
    if (vodUrl.indexOf('$') >= 0) { var tmp = vodUrl.split('$'); fyclass = tmp[0]; vodUrl = tmp[1]; }
    var url;
    if (vodUrl.indexOf('http') !== 0 && vodUrl.indexOf('/') < 0) {
      url = __repAll(__repAll(__drpy_rule.detailUrl || '', 'fyid', vodUrl), 'fyclass', fyclass);
      if (!url) __fail('详情地址拼不出来（规则无 detailUrl，id 又不是链接）：' + orId);
    } else if (vodUrl.indexOf('/') >= 0) {
      url = __urljoin(__homeUrl(), vodUrl);
    } else {
      url = vodUrl;
    }
    var spec = __drpy_rule['二级'];
    if (spec == null || spec === '') __fail('规则无二级解析');
    if (typeof spec === 'string' && spec.indexOf('js:') === 0) {
      MY_URL = url;
      var env = await __runJs(spec, { input: url, cateObj: { tid: fyclass, pg: 1, extend: null }, MY_PAGE: 1, MY_URL: url, HOST: HOST, MY_FL: null, TYPE: 'detail', MY_CATE: fyclass });
      var vod = env.VOD || VOD || {};
      // drpy 二级常不填 vod_id（id 由详情请求隐含，如奇珍异兽 VOD.vod_id=""）：
      // 有名字或播放串即算成功，缺 id 时用请求的 orId 补上。
      if (!vod || (!vod.vod_id && !vod.vod_name && !vod.vod_play_url)) __fail('详情解析为空：' + orId);
      if (!vod.vod_id) vod.vod_id = orId;
      return { list: [vod] };
    }
    if (spec && typeof spec === 'object') {
      // 二级对象式（好趣）：title/img/desc/content 是选择器串，
      // tabs/lists 是 js:（用 html 变量跑，定 TABS/LISTS）。
      var dhtml = await __rq(url);
      var dtitle = __pdfhFirst(dhtml, spec.title || '');
      var dimg = spec.img ? pd(dhtml, spec.img, url) : '';
      var ddesc = __pdfhFirst(dhtml, spec.desc || '');
      var dcontent = __pdfhFirst(dhtml, spec.content || '');
      var dactor = __pdfhFirst(dhtml, spec.actor || '');
      var ddirector = __pdfhFirst(dhtml, spec.director || '');
      TABS = [];
      LISTS = [];
      var dcode = '';
      if (spec.tabs && String(spec.tabs).indexOf('js:') === 0) dcode += String(spec.tabs).slice(3) + '\n;';
      if (spec.lists && String(spec.lists).indexOf('js:') === 0) dcode += String(spec.lists).slice(3) + '\n;';
      var denv = null;
      if (dcode) {
        MY_URL = url;
        denv = await __runJs('js:' + dcode, { input: url, cateObj: { tid: fyclass, pg: 1, extend: null }, MY_PAGE: 1, MY_URL: url, HOST: HOST, MY_FL: null, TYPE: 'detail', MY_CATE: fyclass, html: dhtml });
      }
      var dtabs = (denv && denv.TABS) || TABS || [];
      var dlists = (denv && denv.LISTS) || LISTS || [];
      // tabs/lists 是纯选择器串（模板的二级都用这种写法，如 mxpro 的
      // '.module-tab-item' / '.module-play-list:eq(#id) a'，#id 换成
      // 当前 tab 下标）：见 __detailTabsLists。
      if (!dcode && ((spec.tabs && String(spec.tabs).indexOf('js:') !== 0) || (spec.lists && String(spec.lists).indexOf('js:') !== 0))) {
        var tl = __detailTabsLists(dhtml, spec, url);
        dtabs = tl.tabs;
        dlists = tl.lists;
      }
      var dfrom = dtabs.length ? dtabs.join('$$$') : '播放源';
      var durls = [];
      for (var li = 0; li < dlists.length; li++) {
        var one = [];
        var arr = dlists[li] || [];
        for (var lj = 0; lj < arr.length; lj++) {
          var it2 = arr[lj];
          if (typeof it2 === 'string') one.push(it2);
          else if (it2 && typeof it2 === 'object') one.push((it2.title || '') + '$' + (it2.url || ''));
        }
        durls.push(one.join('#'));
      }
      return { list: [{ vod_id: orId, vod_name: dtitle, vod_pic: dimg, vod_remarks: ddesc, vod_content: dcontent, vod_actor: dactor, vod_director: ddirector, vod_play_from: dfrom, vod_play_url: durls.join('$$$') }] };
    }
    __fail('二级解析暂不支持该写法：' + String(spec).slice(0, 60));
    return { list: [] };
  },
  async play(flag, id) {
    if (!__drpy_rule) __fail('规则未加载');
    var lazy = __drpy_rule.lazy;
    if (!lazy) return { parse: 0, url: id };
    if (typeof lazy === 'string' && (lazy.indexOf('js:') === 0 || lazy.indexOf('js:') > 0)) {
      var code = lazy.indexOf('js:') === 0 ? lazy : lazy.slice(lazy.indexOf('js:'));
      MY_URL = String(id);
      var env = await __runJs(code, { input: id, cateObj: { tid: '', pg: 1, extend: null }, MY_PAGE: 1, MY_URL: String(id), HOST: HOST, MY_FL: null, TYPE: 'play', MY_CATE: '' });
      var out = env.input;
      if (out && typeof out === 'object') return { parse: out.parse || 0, url: out.url || id, jx: out.jx || 0 };
      if (typeof out === 'string' && out) return { parse: 0, url: out };
      return { parse: 0, url: id };
    }
    __fail('lazy 解析暂不支持该写法');
    return { parse: 0, url: id };
  }
};
''';
