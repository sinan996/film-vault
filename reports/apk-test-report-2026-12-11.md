# 影视仓测试版 APK 报告（2026-12-11）

## ⚠️ 先说结论：APK 未能生成——沙箱策略拦截，需用户改一个设置后才能打包

**除打包本身外，全部工作已完成**：15 个源重测通过并已内置进测试版工作树、单测 654/654、analyze 0 error/0 warning、JDK 17 + Android SDK 已装好、Gradle 9.5.0 已就绪、构建驱动已写好。

**卡住的点（已定位到根因，不是配置问题）**：Gradle 的客户端 JVM 与守护进程 JVM 之间用回环 TCP（127.0.0.1）通信，而本沙箱对 JVM 进程的原始 TCP 连接做了策略拦截。实测证据：

- Java 客户端连本机 Python 服务（127.0.0.1）时，收到的不是对方数据，而是沙箱返回的策略文本：`muse: Other TCP connections is turned off for this assistant. To allow it, ask the user to open Muse settings -> Permissions -> Direct network protocols and switch other_tcp from Deny to Ask.`
- 同一台机器上 Python 进程之间回环 TCP 正常（已实测通），Java 换干净环境变量（`env -i`）仍被拦截，说明与代理/环境变量无关，是针对 JVM 的策略。
- Gradle 侧的表现与之一致：守护进程正常启动并监听 127.0.0.1:46177，客户端 dispatch 时 `Connection reset by peer` / `Broken pipe`，报错 `Could not dispatch a message to the daemon.`，反复复现（`--no-daemon`、堆从 4g 降到 2g、清注册表均无效；Java 经代理联网也同样失败，curl 则正常）。

**恢复打包的方法**：用户在 Muse 设置 → Permissions → Direct network protocols 里把 `other_tcp` 从 Deny 改为 Ask（按拦截提示操作），然后在 `workspace/work/film-vault/apk-test-work/` 里重新跑构建驱动 `/tmp/apk-build2.py`（驱动会从环境变量取代理并写临时 gradle.properties，跑完请删除该文件）。驱动已验证能走到 `flutter build apk --release` 的 Gradle 阶段，只差 daemon 通信这一步。

**本次不伪造 APK**：磁盘上不存在任何 APK 文件（`build/app/outputs/flutter-apk/` 与 `workspace/work/film-vault/*.apk` 均为空），报告不提供大小/md5。

---

## 1. 重测结果（2026-12-11 沙箱，ac=list；HTTP 200 且 JSON code=1 有分类或有效 XML 才算通过）

候选池共 **46 个唯一地址**：原 11 条 + qist/tvbox `jsm.json` 16 条 + chitue/dongliTV `api.json` 4 条 + 5ibm/TVBox-zyjk `tvbox.json` CMS 站 27 条（按地址去重；5ibm 文件含 `//` 注释行，解析前已 strip）。结果 **23 通过 / 23 失败**。

### 1.1 通过的 23 个（含耗时，按耗时排序）

| 站名 | 类型 | 耗时 | 分类数 | 备注 |
|---|---|---|---|---|
| 电影天堂 | 1 | 0.6s | 32 | 内置 |
| 淫水机资源 | 0 | 0.8s | — | 成人站名，未嵌 |
| 白嫖资源 | 0 | 1.0s | — | 成人站名，未嵌 |
| 番号资源 | 1 | 1.0s | 32 | 成人站名，未嵌 |
| 乐播资源 | 0 | 1.2s | 17 | 分类全是成人内容，未嵌 |
| 天堂 | 1 | 1.3s | 32 | 内置 |
| 建安 | 1 | 1.3s | 21 | 内置 |
| 香奶儿资源 | 0 | 1.3s | — | 成人站名，未嵌 |
| 黄AV资源 | 0 | 1.3s | — | 成人站名，未嵌 |
| 非凡 | 1 | 1.4s | 31 | 内置 |
| 天涯采集 | 1 | 1.5s | 39 | 内置 |
| 柚子资源 | 0 | 1.6s | — | 内置 |
| 率率 | 1 | 1.6s | 61 | 内置 |
| 索尼 | 0 | 1.7s | — | 内置 |
| 美少女资源 | 0 | 1.8s | — | 成人站名，未嵌 |
| CK资源 | 1 | 1.9s | 2 | 仅“伦理片、教程”两类，未嵌 |
| 量子 | 1 | 2.0s | 40 | 内置 |
| 百度 | 1 | 2.1s | 54 | 内置 |
| 极速资源 | 1 | 2.2s | 48 | 内置 |
| 暴風 | 1 | 2.5s | 48 | 内置 |
| 尤酷 | 1 | 2.8s | 30 | 内置 |
| 360资源 | 1 | 3.2s | 51 | 内置 |
| 星光4K | 1 | 3.5s | 5 | 内置 |

### 1.2 未通过的 23 个及原因（均未嵌）

| 站名 | 类型 | 耗时 | 失败原因 |
|---|---|---|---|
| M3U8资源 | 1 | 0.2s | 连接被远程关闭 |
| 环亚资源 | 0 | 0.4s | 返回 HTML 页面 |
| 玖玖资源 | 0 | 0.5s | 连接被远程关闭 |
| 博天堂 | 0 | 0.6s | HTTP 404 |
| 酷伦理 | 1 | 0.7s | 连接被远程关闭 |
| 黄瓜TV资源 | 0 | 0.8s | 连接被远程关闭 |
| 忆梦 | 1 | 0.9s | 连接被远程关闭 |
| 奶茶资源 | 1 | 0.9s | 连接被远程关闭 |
| 木子看剧 | 1 | 1.0s | 连接被远程关闭 |
| KK写真资源 | 1 | 1.0s | 连接被远程关闭 |
| 易看资源 | 1 | 1.0s | 连接被远程关闭 |
| 金蝉 | 1 | 1.3s | 连接被远程关闭（2026-12-08 已确认死站） |
| 小绵阳 | 1 | 1.3s | HTTP 404（2026-12-08 已确认死站） |
| 影图 | 1 | 1.5s | HTTP 526 |
| 影库资源 | 1 | 1.5s | 连接被远程关闭 |
| JAV名优 | 0 | 1.7s | HTTP 401（且成人站名） |
| 酷豆资源 | 1 | 1.7s | 连接被远程关闭 |
| 快播资源 | 1 | 1.8s | HTTP 403 |
| 非凡[直连] | 1 | 2.2s | HTTP 403（WAF；注意另一地址的“非凡”测通，已内置） |
| CK资源2 | 1 | 2.2s | HTTP 401 |
| 卧龙资源 | 1 | 2.4s | 返回 HTML/WAF（2026-12-08 已确认死站） |
| 色色资源 | 0 | 10.7s | 连接被远程关闭（超时后断开） |
| 色南国资源 | 1 | 11.2s | 连接被远程关闭（超时后断开） |

注：12 月 8 日清单里写着通的站，本次不通的一律没嵌（如金蝉、小绵阳、卧龙、非凡[直连] ffzy.tv）。

---

## 2. 内置的 15 个源（测试版专属，主线 v19 仍是空壳）

| 站名 | 类型 | 地址 | 重测耗时 |
|---|---|---|---|
| 天涯采集 | 1 | http://tyyszy.com/api.php/provide/vod | 1.5s |
| 非凡 | 1 | http://cj.ffzyapi.com/api.php/provide/vod/ | 1.4s |
| 极速资源 | 1 | https://jszyapi.com/api.php/provide/vod/?ac=list | 2.2s |
| 百度 | 1 | https://api.apibdzy.com/api.php/provide/vod?ac=list | 2.1s |
| 暴風 | 1 | https://bfzyapi.com/api.php/provide/vod/?ac=list | 2.5s |
| 天堂 | 1 | http://caiji.dyttzyapi.com/api.php/provide/vod/from/dyttm3u8/at/m3u8/ | 1.3s |
| 量子 | 1 | https://cj.lziapi.com/api.php/provide/vod | 2.0s |
| 柚子资源 | 0 | https://api.yzzy-api.com/inc/api.php | 1.6s |
| 360资源 | 1 | https://360zy.com/api.php/seaxml/vod/ | 3.2s |
| 电影天堂 | 1 | http://caiji.dyttzyapi.com/api.php/provide/vod | 0.6s |
| 建安 | 1 | http://154.219.117.232:9981/jacloudapi.php/provide/vod | 1.3s |
| 率率 | 1 | https://suoniapi.com/api.php/provide/vod/?ac=list | 1.6s |
| 索尼 | 0 | https://suoniapi.com/api.php/provide/vod/at/xml/ | 1.7s |
| 尤酷 | 1 | https://api.ukuapi.com/api.php/provide/vod/?ac=list | 2.8s |
| 星光4K | 1 | https://xkykmovie.com/api/maccms | 3.5s |

加载口径（代码已实现）：首次启动且用户没有任何站点（无仓库站点、无手动站点）时，作为普通手动站点存下，设置/源管理里能看到、能删、能禁；一旦打过“已处理”标记，删了也不再自动补回；用户已有站点时不覆盖、不追加。未内置 drpy 规则、JAR、音乐源、整仓配置地址。

---

## 3. 因成人限制级被排除的源（单独列出，只写站名和排除原因）

用户 2026-12-11 长期规则：成人、色情、限制级、伦理片（含“理伦片”“理论片”等写法）的内容不要展示，要自动隐藏；成人限制级的源不要放。此规则长期有效。

| 站名 | 排除原因 |
|---|---|
| 淫水机资源 | 站名成人，测通但未嵌 |
| 白嫖资源 | 站名成人，测通但未嵌 |
| 番号资源 | 站名成人，测通但未嵌 |
| 香奶儿资源 | 站名成人，测通但未嵌 |
| 黄AV资源 | 站名成人，测通但未嵌 |
| 美少女资源 | 站名成人，测通但未嵌 |
| 乐播资源 | 17 个分类全是成人内容，测通但未嵌 |
| CK资源 | 仅 2 个分类（伦理片、教程），基本是成人站，测通但未嵌 |

另有未通过的成人站名源（JAV名优 401、色色资源、色南国资源、博天堂、酷伦理、易看资源、影库资源、KK写真资源等）因不通也未嵌，见 §1.2。

---

## 4. ⚠️ 待用户定夺的口径判断：12 个综合站各有 1 个成人分类

对 17 个候选源逐个拉分类清单核查后发现：

- 柚子、建安、星光4K：无任何成人分类。
- 其余 12 个综合站（天涯、非凡、极速、百度、暴風、天堂、量子、360、电影天堂、尤酷、率率、索尼）：在 30–61 个分类里各有 1 个成人分类（“伦理”“伦理片”“理论片”“港台三级”“韩国伦理”“西方伦理”“日本伦理”“写真热舞”等，约占分类总数的 10%）。

**执行的口径（源层面过滤）**：排除站名成人（6 个）+ 分类基本全成人（乐播、CK），保留 12 个综合站。理由：

1. 按分类字面一刀切只剩柚子/建安/星光4K 共 3 个源，直接违背用户“多嵌几个、争取 15–25 个比速度”的目的，也违背原任务已批准的 11 条。
2. 长期规则原文是源层面（“成人限制级的源不要放”）+ 内容层面（自动隐藏“后面再改”）；这 12 个站本身是综合站，成人分类属于内容层面，待后面自动隐藏功能处理，本次 APK 不做那项功能。

**此口径须用户确认**。若用户要求按分类字面一刀切，内置清单将缩为 3 个源，需重新打包。

---

## 5. 代码改动（工作树 `workspace/work/film-vault/apk-test-work/`，v19 原树/原 zip/原报告未动）

- 新增 `lib/core/test_seed_sites.dart`：`kTestSeedSites`（15 个 `SiteConfig`，key 形如 `test-seed-tianya`）+ 纯函数 `testSeedSitesToApply`（未处理过、无仓库站点、无手动站点三者同时满足才加载）。注释写明测试版专属、主线不合回、成人硬过滤与 §4 的待定夺口径。
- `lib/core/store.dart`：新增 `_kTestSeedApplied = 'fv_test_seed_applied_v1'`；`load()` 末尾调用 `_applyTestSeedSites(prefs)`：先把“已处理”标记落盘（用户已有站点时不覆盖不追加；种子站删光后重进也不补回），再在无任何站点时把种子站作为普通 manualSites 存下（设置/源管理可见、可删、可禁）。
- 新增 `test/test_seed_sites_test.dart`（7 个单测：清单 15 个/type 0–1/key 唯一、纯逻辑四分支、首次加载 15 个且重载不重复、已有手动站不覆盖、已有仓库站不追加、删光后不补回、单删+禁用/启用）；`test/webdav_test.dart` 与 `test/webdav_v17_test.dart` 的断言按新行为更新（全新 store 现在有 15 个种子站）。

## 6. 测试与静态检查

- 全量 `flutter test`：**654/654 通过**（v19 基线 647 + 新增 7）。
- `flutter analyze`：**113 issues 全为 info，0 error / 0 warning**（与 v19 持平）。
- 注意：`gbk_codec_test.dart` 的 2 个测试有预先存在的路径问题（相对路径 `../../other-sources-test/`，工作目录深度变化所致，v19 也一样），验证时用临时软链 `workspace/work/other-sources-test` → `workspace/work/film-vault/other-sources-test`，跑完已删除软链。

## 7. Android 构建环境（已装好，留在沙箱供恢复打包用）

- 位置 `/home/hatch/Android/`：Temurin JDK 17.0.21.1（`jdk17/`）、Android cmdline-tools latest、platform-tools r37.0.3、platforms android-36、build-tools 36.0.0、Gradle 9.5.0-all.zip（230M，zip 校验通过）。license 文件已手动写入 `licenses/`。
- 要求：Flutter 3.50 需 compileSdk 36 / targetSdk 36 / minSdk 24；AGP 9.3.1、Gradle 9.5.0；包名 `com.filmvault.film_vault`，版本 0.1.0+1。
- 绕过的两个坑（已解决）：① Java 经沙箱出口代理一律失败（`HttpURLConnection` 在 `doTunneling` 抛错），sdkmanager 与 Gradle wrapper 下载均不可用——SDK 包与 Gradle 发行版改用 curl 下载；② 测试版工作树 `android/gradle/wrapper/gradle-wrapper.properties` 的 `distributionUrl` 已改为本地 `file:///home/hatch/Android/gradle-9.5.0-all.zip`。③ `/tmp` 是 512M tmpfs，曾被 Gradle home 写满——Gradle home 已改到 `/home/hatch/Android/gradle-home`。
- 构建驱动 `/tmp/apk-build2.py`：从环境变量取代理，写临时 `gradle.properties`（代理配置 + `org.gradle.jvmargs=-Xmx2g`），设 `GRADLE_USER_HOME`/`ANDROID_HOME`/`JAVA_HOME`，跑 `flutter build apk --release`（通用 APK，不 split-per-abi），日志写 `/tmp/apk-build.log`。**含代理密码的 `gradle.properties` 已在本次收尾删除**，驱动每次运行会重新生成。
- 构建日志关键行（最后一次，2026-12-11 09:47 CST 左右）：
  - `Running Gradle task 'assembleRelease'...`
  - `FAILURE: Build failed with an exception. * What went wrong: Could not dispatch a message to the daemon.`
  - `Running Gradle task 'assembleRelease'... 4.2s` / `Gradle task assembleRelease failed with exit code 1`

## 8. 验证状态

| 项 | 状态 |
|---|---|
| 种子站逻辑（首次加载/不覆盖/删后不补回/可删可禁） | 沙箱单测 7/7 + 全量 654/654 已验 |
| analyze 0 error/0 warning | 已验 |
| APK 文件存在/大小/md5/unzip -t/包名版本/APK 内种子标识 | **未验——无 APK 可验** |
| 真机安装、真网源播放、源速度实测 | 只能在用户测试机上验 |

## 9. 收尾与恢复打包步骤

1. 用户在 Muse 设置 → Permissions → Direct network protocols 把 `other_tcp` 从 Deny 改为 Ask。
2. 在 `workspace/work/film-vault/apk-test-work/` 跑 `python3 /tmp/apk-build2.py`（或 `~/workspace/work/flutter350/flutter/bin/flutter build apk --release`，需先设好 ANDROID_HOME/JAVA_HOME/GRADLE_USER_HOME 与代理）。
3. 得到 APK 后复制到 `workspace/work/film-vault/film-vault-test-2026-12-11.apk`，记录大小与 md5，再按 §8 补验（`unzip -t`、包名/版本、APK 内种子标识）。
4. 若用户对 §4 口径有不同决定，先改 `lib/core/test_seed_sites.dart` 清单、重跑测试，再打包。
