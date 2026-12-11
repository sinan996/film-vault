// JAR 同名 drpy 规则试跑（v17 G4，第 2 项）。
// 只出可跑的 drpy 规则、不接全量 JAR 桥。
//
// 做法：
//  1. 读 jar-cluster-table-2026-12-09.md，取“有同名 drpy：”开头的 46 类
//     （口径：以该前缀为准逐行数；其中 7 行正文自称“未见同名”，见结果里的
//     contradictory 清单——它们按前缀计入 46，按正文应剔除，严格数 39 类）。
//  2. 在 other-sources-test/parse_result.json 的 drpy_sites 里按名找同名规则，
//     把规则文件下载到 /tmp/jar-drpy-trial-g4/rules（只做测试输入，
//     不内置进应用、不打包进 zip 的应用代码里）。
//  3. 用本副本 lib/core/drpy_adapter.dart 的 drpyAdapterJs（唯一来源），
//     在 Node vm 里对每条规则跑 init / home(false) / home(true) /
//     category(首个分类, 1)，只判“能加载、不报 await/MY_CATE/jsp/GBK
//     这四类错”；其它失败（站点已死、超时、不支持的写法、空结果）
//     另归一类，不算四类错。
//
// 用法：node tool/jar_drpy_trial.mjs [--fetch-only|--run-only]
//   缺省：下载缺失的规则 + 全量试跑，结果写 /tmp/jar-drpy-trial-g4/results.json
//   并打印汇总表。GBK 解码说明：fv.fetch 里按规则声明的编码用 TextDecoder('gbk')
//   解码（与既有 drpy_run.mjs 同款，模拟宿主桥已支持的情况）；应用内 GBK 页面
//   仍待 js_engine_io.dart 返回原始字节，见 drpy_adapter.dart 注释。
import { readFileSync, writeFileSync, mkdirSync, existsSync } from 'node:fs';
import vm from 'node:vm';

const APP = new URL('..', import.meta.url).pathname;
const TABLE = '/home/hatch/workspace/work/film-vault/jar-cluster-table-2026-12-09.md';
const PARSE_RESULT = '/home/hatch/workspace/work/film-vault/other-sources-test/parse_result.json';
const OUT_DIR = '/tmp/jar-drpy-trial-g4/rules';
const RESULTS = '/tmp/jar-drpy-trial-g4/results.json';

const CFG_BASE = {
  '5ibm-TVBox-zyjk/tvbox.json': 'https://raw.githubusercontent.com/5ibm/TVBox-zyjk/main/',
  '5ibm-TVBox-zyjk/tvbox2.json': 'https://raw.githubusercontent.com/5ibm/TVBox-zyjk/main/',
  'gaotianliuyun-gao/js.json': 'https://raw.githubusercontent.com/gaotianliuyun/gao/master/',
  'xyq254245-xyqonlinerule/XYQTVBox.json': 'https://raw.githubusercontent.com/xyq254245/xyqonlinerule/main/',
  'mrgaoshuiquan-tvbox-config/tvbox.json': 'https://raw.githubusercontent.com/mrgaoshuiquan/tvbox-config/main/',
  'mrgaoshuiquan-tvbox-config/jhkx-full.json': 'https://raw.githubusercontent.com/mrgaoshuiquan/tvbox-config/main/',
};

const norm = (s) =>
  (s || '').replace(/_/g, '').replace(/[^\w\u4e00-\u9fff]/g, '').toLowerCase();

// ---- 1. 聚类表：46 类 + 每类点名的 drpy 规则 ----
function parseTable() {
  const lines = readFileSync(TABLE, 'utf8').split('\n');
  const classes = [];
  for (const line of lines) {
    if (!line.startsWith('| csp_')) continue;
    const cells = line.trim().replace(/^\||\|$/g, '').split('|').map((c) => c.trim());
    const [name, stations, , , drpyCol] = cells;
    if (!drpyCol.startsWith('有同名 drpy：')) continue;
    classes.push({
      csp: name,
      stations: parseInt(stations, 10),
      drpyCol,
      contradictory: drpyCol.includes('未见同名'),
    });
  }
  return classes;
}

// 从 drpy 栏位抽候选规则名：drpy_js_XXX 标记 + 括号里的名 + 冒号后的裸名。
function candidates(drpyCol) {
  const out = [];
  for (const m of drpyCol.matchAll(/drpy_js_([^\s)/；，。）]+)/g)) out.push(m[1]);
  for (const m of drpyCol.matchAll(/[（(]([^）)]+)[）)]/g)) {
    for (const part of m[1].split(/[/、，,；;]/)) {
      const p = part.trim().replace(/^drpy_js_/, '');
      if (p) out.push(p);
    }
  }
  const head = drpyCol.split('：').pop() || '';
  const bare = head.split(/[（(]/)[0].split(/[/、，,；;]/)[0].trim();
  // 裸名只认干净的规则名（如“金牌影视[js]”）；带空格/“有/未见/同类”等
  // 描述性文字的不是规则名（如 YouTube 行的“drpy 有短视频”不能认成短视频规则）。
  if (bare && bare !== '同名 drpy' && !/[\s有未见同类部分]/.test(bare)) {
    out.push(bare.replace(/\[.*?\]/g, ''));
  }
  return [...new Set(out)];
}

// ---- 2. 在 parse_result.json 里找同名 drpy 站并解析规则地址 ----
function findRuleSites() {
  const res = JSON.parse(readFileSync(PARSE_RESULT, 'utf8'));
  const sites = [];
  for (const [cfg, v] of Object.entries(res)) {
    if (!v || !Array.isArray(v.drpy_sites)) continue;
    for (const s of v.drpy_sites) sites.push({ cfg, ...s });
  }
  return sites;
}

function resolveUrl(ext, cfg) {
  if (typeof ext !== 'string' || !ext) return null;
  if (/^https?:\/\//.test(ext)) return ext;
  const base = CFG_BASE[cfg];
  if (!base) return null;
  return new URL(ext.replace(/^\.\//, ''), base).toString();
}

const stripDrpy = (s) => s.replace(/^drpyjs/, '');

/// 返回全部命中的规则站（按配置顺序），供下载时逐个回退：
/// 同名规则常在多个配置里各有一份（如 5ibm 与 gao 都有 360影视），
/// 上游删了一份就试下一份；全部 404 时再试本地已存的规则副本。
/// 匹配分两轮：先精确相等，再子串兜底（金牌站 key  vs 金牌影视表述），
/// 子串轮只在无精确命中时才跑，避免把“360影视大全”之类错认进来。
function matchRules(cands, sites) {
  const out = [];
  const seen = new Set();
  const push = (s, cand) => {
    const url = resolveUrl(s.ext, s.cfg);
    if (!url || seen.has(url)) return;
    seen.add(url);
    out.push({ site: s, matchedBy: cand, url });
  };
  for (const pass of ['exact', 'substr']) {
    for (const cand of cands) {
      const nc = stripDrpy(norm(cand));
      if (!nc) continue;
      for (const s of sites) {
        for (const f of [s.key, s.name]) {
          const nf = stripDrpy(norm(f));
          if (!nf) continue;
          if (pass === 'exact' ? nf === nc : (nf.length >= 2 && nc.length >= 2 && (nc.includes(nf) || nf.includes(nc)))) {
            push(s, cand);
            break;
          }
        }
      }
    }
    if (pass === 'exact' && out.length) break;
  }
  return out;
}

// 本地已存的规则副本（2026-12-08/09 下载的测试输入）：上游全部 404 时回退用，
// 只做测试输入，不进应用。key 为规则名归一化后。
const LOCAL_FALLBACK = {
  '360影视': '/home/hatch/workspace/work/film-vault/other-sources-test/rules/5ibm-360.js',
  '奇珍异兽': '/home/hatch/workspace/work/film-vault/other-sources-test/rules/5ibm-qizhen.js',
  '优酷': '/home/hatch/workspace/work/film-vault/other-sources-test/rules/5ibm-youku.js',
  '豆瓣': '/home/hatch/workspace/work/film-vault/other-sources-test/rules/gao-douban.js',
  '荐片': '/home/hatch/workspace/work/film-vault/other-sources-test/rules/5ibm2-cili.js',
  '腾腾视频': '/home/hatch/workspace/work/film-vault/other-sources-test/rules/chitue-tengteng.decoded.js',
  '好趣': '/home/hatch/workspace/work/film-vault/other-sources-test/rules/mao-haoqu.js',
  '磁力熊搜索': '/home/hatch/workspace/work/film-vault/other-sources-test/rules/gao-cilixiong.js',
};

async function fetchText(url, timeoutMs = 20000) {
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), timeoutMs);
  try {
    // 注意：new URL().toString() 已是百分号编码过的 URL，直接 fetch；
    // 再包一层 encodeURI 会把 % 编成 %25（双重编码），中文路径必 404。
    // 也不要带 Android UA 头——沙箱出口对该 UA 的中文路径会回 404。
    const res = await fetch(url, { signal: ctrl.signal });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    return await res.text();
  } finally {
    clearTimeout(t);
  }
}

// 与 Dart 侧 DrpySpiderClient.decodeRuleText 同款：base64+gzip 规则先解码。
import { gunzipSync } from 'node:zlib';
function decodeRuleText(text) {
  const t = text.trim();
  if (t.includes('var rule')) return text;
  if (/^[A-Za-z0-9+/=\s]+$/.test(t) && t.length > 100) {
    try {
      const raw = Buffer.from(t.replace(/\s+/g, ''), 'base64');
      if (raw[0] === 0x1f && raw[1] === 0x8b) return gunzipSync(raw).toString('utf8');
    } catch (_) {}
  }
  return text;
}

// ---- 3. 试跑：每条规则一个全新 vm 上下文，防跨规则状态串扰 ----
const FOUR = [
  { id: 'await', re: /await is only valid in async functions/ },
  { id: 'MY_CATE', re: /MY_CATE is not defined/ },
  { id: 'jsp', re: /jsp is not defined/ },
  { id: 'GBK', re: /GBK|gbk|�.*�|encoding/i },
];
function classifyFour(errMsg) {
  for (const f of FOUR) {
    // GBK 只认明确的编码失败表述，不把普通乱码当 GBK 错。
    if (f.id === 'GBK') {
      if (/规则编码.*GBK|GBK 暂不支持|GBK.*不支持/.test(errMsg)) return 'GBK';
      continue;
    }
    if (f.re.test(errMsg)) return f.id;
  }
  return null;
}

function makeContext(adapterJs) {
  const sandbox = { console };
  sandbox.globalThis = sandbox;
  vm.createContext(sandbox);
  sandbox.fv = {
    fetch: async (url, opts) => {
      opts = opts || {};
      const ctrl = new AbortController();
      const t = setTimeout(() => ctrl.abort(), 12000);
      try {
        const res = await fetch(url, {
          method: opts.method || 'GET',
          headers: opts.headers || {},
          body: opts.body || undefined,
          redirect: 'follow',
          signal: ctrl.signal,
        });
        const buf = await res.arrayBuffer();
        const enc = (opts.encoding || '').toLowerCase();
        const text = /gbk|gb2312/.test(enc)
          ? new TextDecoder('gbk').decode(buf)
          : new TextDecoder().decode(buf);
        return { status: res.status, text, json: () => JSON.parse(text) };
      } finally {
        clearTimeout(t);
      }
    },
    log: () => {},
  };
  vm.runInContext(adapterJs, sandbox);
  return sandbox;
}

async function step(name, fn, timeoutMs = 15000) {
  const t0 = Date.now();
  // 注意：fn() 的 promise 必须先挂一个空 catch 再 race——超时后 race 已决，
  // 原 promise 之后才 reject（如 fetch 被 abort）时无人接手会变成
  // Node 24 默认致命的未处理 rejection，整个试跑进程直接崩掉。
  const p = fn();
  p.catch(() => {});
  try {
    const out = await Promise.race([
      p,
      new Promise((_, rej) => setTimeout(() => rej(new Error(`超时 ${timeoutMs}ms`)), timeoutMs)),
    ]);
    return { ok: true, ms: Date.now() - t0, out };
  } catch (e) {
    return { ok: false, ms: Date.now() - t0, error: String(e && e.message ? e.message : e).slice(0, 300) };
  }
}

async function runRule(adapterJs, label, ruleText) {
  const res = { rule: label, steps: {}, fourClassErrors: [] };
  let ctx;
  try {
    ctx = makeContext(adapterJs);
  } catch (e) {
    res.steps.init = false;
    res.steps.initError = `适配脚本加载失败：${String(e.message).slice(0, 200)}`;
    return res;
  }
  const spider = ctx.spider;
  if (!spider) {
    res.steps.init = false;
    res.steps.initError = '适配脚本未定义 spider';
    return res;
  }
  const note = (st) => {
    if (!st.ok && st.error) {
      const four = classifyFour(st.error);
      if (four && !res.fourClassErrors.includes(four)) res.fourClassErrors.push(four);
    }
  };
  const init = await step('init', () => spider.init(ruleText));
  res.steps.init = init.ok;
  if (!init.ok) { res.steps.initError = init.error; note(init); return res; }
  const home = await step('home(false)', () => spider.home(false));
  res.steps.classes = home.ok;
  if (!home.ok) { res.steps.classesError = home.error; note(home); }
  if (home.ok) {
    res.classes_n = home.out && home.out.class ? home.out.class.length : 0;
    const homeList = await step('home(true)', () => spider.home(true));
    res.steps.homeList = homeList.ok;
    if (!homeList.ok) { res.steps.homeListError = homeList.error; note(homeList); }
    else res.homeCount = homeList.out && homeList.out.list ? homeList.out.list.length : 0;
    if (home.ok && home.out.class.length) {
      const tid = home.out.class[0].type_id;
      const cat = await step(`category(${tid},1)`, () => spider.category(tid, 1));
      res.steps.category = cat.ok;
      if (!cat.ok) { res.steps.categoryError = cat.error; note(cat); }
      else res.catCount = cat.out && cat.out.list ? cat.out.list.length : 0;
    }
  }
  return res;
}

async function main() {
  const args = process.argv.slice(2);
  const fetchOnly = args.includes('--fetch-only');
  const runOnly = args.includes('--run-only');
  mkdirSync(OUT_DIR, { recursive: true });
  mkdirSync('/tmp/jar-drpy-trial-g4', { recursive: true });

  const dartSrc = readFileSync(`${APP}lib/core/drpy_adapter.dart`, 'utf8');
  const m = dartSrc.match(/const String drpyAdapterJs = r'''([\s\S]*?)''';/);
  if (!m) { console.error('FAIL: 无法从 drpy_adapter.dart 提取适配脚本'); process.exit(1); }
  const adapterJs = m[1];
  console.log(`adapter: ${adapterJs.length} 字符（取自本副本 lib/core/drpy_adapter.dart）`);

  const classes = parseTable();
  const sites = findRuleSites();
  console.log(`聚类表“有同名 drpy：”类：${classes.length} 类 / ${classes.reduce((s, c) => s + c.stations, 0)} 站`);
  console.log(`其中正文自称“未见同名”的矛盾行：${classes.filter((c) => c.contradictory).length} 类`);

  // 每类找规则（全部候选地址，供回退），同一规则名只取一次。
  const byKey = new Map();
  for (const c of classes) {
    const hits = matchRules(candidates(c.drpyCol), sites);
    c.ruleCandidates = hits.map((h) => ({ key: h.site.key, url: h.url, cfg: h.site.cfg, matchedBy: h.matchedBy }));
    c.rule = hits[0] ? { key: hits[0].site.key, url: hits[0].url, cfg: hits[0].site.cfg, matchedBy: hits[0].matchedBy } : null;
    if (hits[0]) {
      const k = stripDrpy(norm(hits[0].site.key));
      if (!byKey.has(k)) {
        byKey.set(k, {
          key: hits[0].site.key,
          urls: hits.map((h) => h.url),
          classes: [],
          // 期望的规则名：站 key 去前缀 + 表里点名的原文，供下载后验名用。
          names: [...new Set([stripDrpy(norm(hits[0].site.key)), ...hits.map((h) => stripDrpy(norm(h.matchedBy)))])].filter(Boolean),
        });
      }
      byKey.get(k).classes.push(c.csp);
    }
  }
  const matchedClasses = classes.filter((c) => c.rule).length;
  console.log(`能定位到规则文件的类：${matchedClasses}/${classes.length}；唯一规则名：${byKey.size} 个`);
  for (const c of classes.filter((c) => !c.rule)) {
    console.log(`  未定位规则：${c.csp}（${c.stations} 站）:: ${c.drpyCol.slice(0, 90)}`);
  }

  // 下载规则文件（测试输入，放 /tmp，不进应用）：按候选地址逐个回退，
  // 全部失败时试本地已存副本。
  const files = [];
  let i = 0;
  for (const [, r] of byKey) {
    i++;
    const file = `${OUT_DIR}/rule_${String(i).padStart(2, '0')}_${norm(r.key).slice(0, 20) || 'rule'}.js`;
    r.file = file;
    files.push(r);
    if (existsSync(file) && readFileSync(file, 'utf8').includes('var rule')) {
      r.source = `已有：${file}`;
      console.log(`  [${i}/${byKey.size}] 已有 ${file.split('/').pop()}`);
      continue;
    }
    let got = null;
    for (const url of r.urls) {
      try {
        // 验名已由站 key/站名匹配负责（parse_result 是依据）：同一站名在
        // 不同配置里文件名可以不同（如 360影视站的 BD360.js），不以规则内
        // title 为准——通用规则的 title 常只是 drpy/ddys 这类内部代号。
        const text = await fetchText(url);
        writeFileSync(file, text);
        got = url;
        break;
      } catch (e) {
        console.log(`  [${i}/${byKey.size}] ${r.key} <- ${url.slice(0, 80)} 失败：${String(e.message).slice(0, 60)}`);
      }
    }
    if (got) {
      r.source = `下载：${got}`;
      console.log(`  [${i}/${byKey.size}] 下 ${r.key} <- ${got.slice(0, 110)}`);
      continue;
    }
    const local = LOCAL_FALLBACK[stripDrpy(norm(r.key))] || LOCAL_FALLBACK[norm(r.key)];
    if (local && existsSync(local)) {
      writeFileSync(file, readFileSync(local, 'utf8'));
      r.source = `本地副本：${local}`;
      console.log(`  [${i}/${byKey.size}] ${r.key} 上游全失败，改用本地副本 ${local.split('/').pop()}`);
    } else {
      r.fetchError = '全部候选地址下载失败且无本地副本';
      console.log(`  [${i}/${byKey.size}] 下失败 ${r.key}：${r.fetchError}`);
    }
  }

  const results = {
    generatedAt: new Date().toISOString(),
    adapterChars: adapterJs.length,
    tableCount: { classes: classes.length, stations: classes.reduce((s, c) => s + c.stations, 0) },
    contradictoryClasses: classes.filter((c) => c.contradictory).map((c) => c.csp),
    matchedClasses,
    uniqueRules: byKey.size,
    classes: classes.map((c) => ({ csp: c.csp, stations: c.stations, ruleKey: c.rule ? c.rule.key : null, ruleUrl: c.rule ? c.rule.url : null })),
    rules: {},
  };
  if (fetchOnly) {
    for (const r of files) results.rules[r.key] = { url: r.url, file: r.file, fetchError: r.fetchError || null, classes: r.classes };
    writeFileSync(RESULTS, JSON.stringify(results, null, 2));
    console.log(`\n仅下载模式：结果写 ${RESULTS}`);
    process.exit(0);
  }

  // 试跑（位置参数可只跑某几条规则，如 node tool/jar_drpy_trial.mjs 360影视 豆瓣）。
  const only = args.filter((a) => !a.startsWith('--'));
  const runFiles = only.length
    ? files.filter((r) => only.some((o) => r.key.includes(o) || stripDrpy(norm(r.key)).includes(stripDrpy(norm(o)))))
    : files;
  if (only.length && runFiles.length === 0) {
    console.log(`未找到匹配规则：${only.join('、')}`);
    process.exit(1);
  }
  for (const r of runFiles) {
    const label = `${r.key}（${r.classes.join('、')}）`;
    console.log(`\n== ${label} ==`);
    if (r.fetchError || !existsSync(r.file)) {
      results.rules[r.key] = { url: r.url, classes: r.classes, fetchError: r.fetchError || '规则文件缺失', verdict: '未取到规则' };
      console.log('  未取到规则文件，跳过试跑');
      continue;
    }
    let ruleText;
    try {
      ruleText = decodeRuleText(readFileSync(r.file, 'utf8'));
    } catch (e) {
      results.rules[r.key] = { url: r.url, classes: r.classes, verdict: '未取到规则', fetchError: `读文件失败：${e.message}` };
      continue;
    }
    const rr = await runRule(adapterJs, label, ruleText);
    const s = rr.steps;
    const verdict = rr.fourClassErrors.length
      ? `四类错：${rr.fourClassErrors.join('、')}`
      : (s.init === false ? '加载失败（非四类错）' : '通过（无四类错）');
    results.rules[r.key] = { ...rr, url: r.url, classes: r.classes, verdict };
    console.log(`  init=${s.init} classes=${s.classes} homeList=${s.homeList} category=${s.category} -> ${verdict}`);
    if (s.initError) console.log(`    init 错：${s.initError.slice(0, 200)}`);
    if (s.classesError) console.log(`    分类错：${s.classesError.slice(0, 200)}`);
    if (s.homeListError) console.log(`    首页错：${s.homeListError.slice(0, 200)}`);
    if (s.categoryError) console.log(`    分类页错：${s.categoryError.slice(0, 200)}`);
    writeFileSync(RESULTS, JSON.stringify(results, null, 2));
  }

  // 汇总。
  const vals = Object.values(results.rules);
  const pass = vals.filter((v) => v.verdict && v.verdict.startsWith('通过')).length;
  const four = vals.filter((v) => v.verdict && v.verdict.startsWith('四类错'));
  const other = vals.filter((v) => v.verdict && v.verdict.startsWith('加载失败')).length;
  const missing = vals.filter((v) => v.verdict === '未取到规则').length;
  console.log('\n==== 汇总 ====');
  console.log(`规则文件 ${vals.length} 个：通过（无四类错）${pass} / 四类错 ${four.length} / 加载失败（非四类错）${other} / 未取到规则 ${missing}`);
  for (const v of four) console.log(`  四类错 ${v.rule} -> ${v.verdict}`);
  for (const v of vals.filter((x) => x.verdict && x.verdict.startsWith('加载失败'))) {
    console.log(`  加载失败 ${v.rule} -> ${v.steps.initError || ''}`.slice(0, 220));
  }
  console.log(`结果已写入 ${RESULTS}`);
  process.exit(0);
}

main().catch((e) => { console.error(e); process.exit(1); });
