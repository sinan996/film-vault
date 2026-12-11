# 影视仓（film_vault）

跨平台影视聚合**空壳应用**：零内置源，源由使用者自行填入自担。
路线 A：Flutter 一套代码多端打包 + 兼容 FongMi/TVBox 源协议 + m3u8 去广告。

- 包名：`com.filmvault.app`（Android applicationId / 各平台 bundle id 同源）
- Flutter 3.50.0 / Dart 3.14（2026-11-16 脚手架验证环境）

## 已实现（MVP）

| 模块 | 文件 | 说明 |
|---|---|---|
| TVBox 配置解析 | `lib/core/tvbox_config.dart` | 容忍 `//` 注释、尾逗号、ext 对象；解析 sites/parses/lives/ads |
| 苹果 CMS V10 | `lib/core/cms_api.dart` | ac=list/videolist/detail；播放串 `$$$` 分线路、`#` 分集、`$` 分名/址；浏览器级请求头、可重试失败有限重试、失败分类 `CmsFailure` |
| 音乐源 | `lib/core/music.dart` | Meting 兼容接口（歌单/搜索，认 title/name、author/artist 两套字段名，{data} 包裹、单对象、含 error 伪成功可识别）+ 音频直链/.m3u；浏览器级请求头、可重试失败有限重试、失败分类 `MusicFailure`，.m3u 失败逐条可读 |
| 聚合搜索 | `lib/core/source_engine.dart` | 全部 CMS 站并发搜索，单站失败不影响其他站 |
| 去广告·域名层 | `lib/core/adblock.dart` | 配置 `ads` 字段 + 内置常见广告域名，子域名匹配 |
| 去广告·m3u8 层 | `lib/core/m3u8_filter.dart` | 广告域名/关键词分片剔除；DISCONTINUITY 圈出的短贴片区块整块剔除（异域名或异目录判定，带正片同特征防误删）；主列表地址改写；普通/强力两档 |
| 去广告·本地代理 | `lib/core/m3u8_proxy.dart` | 127.0.0.1 随机端口 HttpServer，播放前清洗 m3u8 再喂播放器，子列表递归回代理 |
| 播放器 | `lib/ui/player_page.dart` | media_kit（libmpv）；m3u8 自动走清洗代理，失败降级直连；自动记历史 |
| 双布局 | `lib/ui/shell.dart` | 手机：底部导航；TV：左侧栏 + 焦点海报墙（遥控器方向键/回车全程可达）；设置里可强制 手机/TV/自动 |
| 数据 | `lib/core/store.dart` | 多仓管理（地址拉取/粘贴 JSON）、手动 CMS 站、收藏、历史（200 条）、设置，SharedPreferences 持久化 |
| 安卓 TV | `android/.../AndroidManifest.xml` | LEANBACK_LAUNCHER 入口、banner、触屏非必需、明文流量放行（不少源站仍是 http） |

去广告边界：烧死在正片里的水印/口播去不掉；DRM、付费墙不处理。

## 二期已完成（2026-11-16）

- **XML 源（type 0）**：`CmsClient` 同接口双输出，XML 的分类/列表/详情（`<dd flag>` 线路）全解析；手动加站可选 JSON/XML 输出。
- **直播 + EPG**：lives 全解析（仓自带 + 手动添加），M3U/TXT 频道列表、分组、台标；XMLTV 节目单显示「正在播/下一档」；直播播放页可换台，HLS 同走 m3u8 清洗代理。导航新增「直播」页签（共 5 个）。
- **网站规则源**：Kazumi 式 CSS 选择器规则（设置里粘贴规则 JSON 添加），搜索/首页列表/详情选集全走 `WebRuleClient`；选集是播放页时由 `PlaySniffer` 嗅探 m3u8/mp4 真实地址再进原生播放器。
- **弹幕**：播放页可加载 Bilibili 格式弹幕 XML 地址，浮层渲染滚动/顶部/底部弹幕，可开关。
- **投屏 DLNA**：SSDP 发现 MediaRenderer + SOAP SetAVTransportURI/Play（原生平台；Web 端无组播能力自动禁用）。
- 引擎抽象 `VodClient`：页面层只依赖统一接口，站点按 type 分发（0/1 CMS、4 网站规则）。

## 还没做（三期）

- type 3 Spider：JAR 仅安卓可跑（需原生桥）；JS Spider 走 QuickJS 沙箱（drpy 规则兼容）
- 网站规则可视化建站向导（目前是粘贴规则 JSON）；规则站的分类/分页
- WebDAV 同步收藏/历史/配置；下载缓存
- 鸿蒙 NEXT：走 Flutter-OHOS 分支单独出包

## 本地开发

```bash
flutter pub get
flutter analyze        # 0 error / 0 warning
flutter test           # 19 个用例（MVP 7 + 二期 12：XML源/直播/EPG/网站规则/嗅探/弹幕）
dart run tool/core_check.dart   # 同一组核心用例的纯 Dart 自检（21 项断言）
```

## 各平台出包

```bash
# Android 手机
flutter build apk --release
# Android TV：同一个 APK 即可（已带 Leanback 入口）；如需瘦身可加 --target-platform android-arm64
flutter build appbundle --release   # 上架商店时

# Windows（需在 Windows + VS2022 桌面开发组件下）
flutter build windows --release

# macOS / iOS（需在 macOS + Xcode 下；iOS 需开发者签名）
flutter build macos --release
flutter build ios --release

# Linux（需 clang/ninja/libgtk-3-dev；本沙箱缺 ninja/clang 未实测）
flutter build linux --release
```

## 使用

1. 打开应用 → 设置 → 「按地址添加」粘贴 TVBox 配置 JSON 地址，或「粘贴 JSON 添加」整仓导入；
2. 或在设置里手动添加单个苹果 CMS V10 接口（形如 `https://域名/api.php/provide/vod/`）；
3. 首页选站点/分类浏览，搜索页跨站聚合搜索，详情页选线路选集播放。

本应用为空壳工具，不提供、不内置任何影视内容源。
