# 影视仓 JS Spider 协议 v1

站点 `type=3` 且 `api` 以 `.js` 结尾时，脚本在 QuickJS 沙箱中运行。
脚本定义全局对象 `spider`（或同名全局函数），方法均为 `async`：

| 方法 | 签名 | 返回 |
|---|---|---|
| init | `init(ext)` | 可选；ext 为站点 ext 配置串 |
| home | `home()` | `{class:[{type_id,type_name}], list:[vod]}` |
| category | `category(tid, pg)` | `{list:[vod], page, pagecount, total}` |
| search | `search(wd, pg)` | 同 category |
| detail | `detail(id)` | `{list:[vod]}`，vod 含 `vod_play_from`/`vod_play_url` |
| play | `play(flag, id)` | 可选；`{parse:0, url}`。剧集地址不是直链（不含 .m3u8/.mp4/.flv）时，详情加载会逐个调用它换真实地址（上限 60 个） |

`vod` 字段与苹果 CMS V10 相同（vod_id / vod_name / vod_pic / vod_remarks /
vod_year / vod_area / type_name / vod_tag / vod_class / vod_content /
vod_actor / vod_director）。

宿主 API：

```js
const r = await fv.fetch(url, {method, headers, body});
r.status; r.text; r.json();
fv.log('调试信息');
```

注意：与 drpy 的同步 `req()` 协议不兼容——沙箱桥是异步的，脚本必须用
`await fv.fetch(...)`。`.jar` 形态的 Spider 是安卓原生代码，本应用不接入。
示例见 `example_spiders/cms_proxy_spider.js`。

## drpy 规则（type=3 的 drpy 站）

qist/tvbox 等仓库的 JS 站用的不是 v1 协议，而是 drpy 规则：站点的
`api` 是 drpy 引擎脚本（如 `./lib/drpy2.min.js`），真正的规则在 `ext`
（规则 `.js` 文件，相对路径按仓库配置地址展开，见下）。

**不要直接加载 drpy2.min.js**：它是 ES module（`import ... from
"./drpy-core-lite.min.js"`），还依赖宿主注入的同步全局
`req/local/pdfa/pdfh/pd`，QuickJS 里一个都没有，同步 `request()` 在
async 的 `fv.fetch` 桥上也做不到。

做法是 `lib/core/drpy.dart`（`DrpySpiderClient`）+ `lib/core/drpy_adapter.dart`
（适配脚本）：只下载规则文件（`site.ext`），由适配脚本把规则翻译成
v1 `spider` 对象。适配脚本实现 drpy 语义的子集：

- 规则加载：先定义 drpy 式 `$js.toString`，再 `eval` 规则文本得到 `rule`；
- `js:` 函数体：源码改写成 async（`request(`/`fetch(` → `await __rq(`），
  回调里含网络请求的 forEach/map 改写成 `await __forEach/__map(数组, async 回调)`，
  再补 `setResult/getItem/buildUrl/urlDeal` 等 drpy 全局；
- `json:` 选择器：`json:<list>;<title>;<pic>;<remark>;<id>;<desc>`，
  字段 `||` 兜底、`+` 拼接、detailUrl 时分类加 `fyclass$` 前缀；
- HTML 解析：适配脚本自带迷你 HTML 解析器 + 选择器引擎（类/标签/后代/
  `[attr=v]`/`:eq(n)`、`&&Text/Html/attr`），`body&&Html` 返回元素自身的
  outer HTML（`ep_slug` 这类属性在元素自己身上）；
- URL 模板：`fyclass/fypage/fyid`、`**`、`fyfilter`（filter_url + 简化 jinja）、
  `url` 里 `[首段|翻页段]`、JSONP 包裹（dealJson 同款）；
- `play(flag, id)`：跑规则的 `lazy`；无 lazy 返回原地址；lazy 返回
  `{parse, jx, url}` 时原样返回。

相对路径：`TvBoxConfigParser.parse(raw, baseUrl: 配置地址)` 会把站点
相对的 api/ext、lives 的相对 url 按配置地址展开；`SiteConfig.baseUrl`
记录该地址并随存随取。粘贴 JSON 导入的仓库没有 baseUrl，相对 ext 会
在访问时明确报错（请用配置地址导入）。

明确不支持（遇到就抛错，不静默空结果）：`模板`（含自动匹配）、`class_parse`、
`hostJs`、验证码/OCR、`sniffer`、`proxy_rule`、非 `js:`/`json:` 的一级/搜索/
二级选择器串、GBK 等非 UTF-8 编码、filter 高级筛选 UI（只合并
`filter_url` + `filter_def` 默认值）、`lazy` 返回 `jx: 1` 时应用内无解析
接口、只能返回原地址（播放时由播放器嗅探兜底）。csp_* JAR、`.py`、XPath
等非 JS 站也不在 drpy 适配范围内。

验证：`workspace/work/film-vault/qist-test/harness/drpy_harness.mjs`
（Node，mock `fv.fetch`，读 `drpy_adapter.dart` 里的常量原文跑真实规则；
360/茶杯狐走真实 HTTP，荐片站已死走本地 fixture）。Flutter 侧见
`test/drpy_test.dart`（FakeEngine 映射/分发/解析测试）。
