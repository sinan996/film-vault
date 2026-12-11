// hostJs + muban 定向验证（v18 G2，本地夹具，不碰外网）。
//
// 为什么不用真站：555 电影的 hostJs 取站请求在沙箱里传输层就不稳定
// （同一 URL：shell curl 时通时断、Node fetch 一律 UND_ERR_SOCKET，
// 与 UA 无关）；新视觉（5280.fun）curl 超时、厂长（czys.me）curl 000，
// 两站沙箱直连均不可达。32 条全量试跑仍以 tool/jar_drpy_trial.mjs 为准，
// 本脚本只验证 hostJs / muban / class_parse / 二级 tabs-lists 的逻辑本身
// 是否正确：本地 HTTP 夹具 + Node vm 跑本副本 drpyAdapterJs（唯一来源）。
//
// 用法：node tool/drpy_hostjs_muban_check.mjs
// 退出码：全部断言通过为 0，否则为 1。
import { readFileSync } from 'node:fs';
import http from 'node:http';
import vm from 'node:vm';

const APP = new URL('..', import.meta.url).pathname;
const dartSrc = readFileSync(`${APP}lib/core/drpy_adapter.dart`, 'utf8');
const m = dartSrc.match(/const String drpyAdapterJs = r'''([\s\S]*?)''';/);
if (!m) { console.error('FAIL: 无法从 drpy_adapter.dart 提取适配脚本'); process.exit(1); }
const adapterJs = m[1];

let pass = 0;
let fail = 0;
function check(name, cond, extra) {
  if (cond) { pass++; console.log(`  PASS ${name}`); }
  else { fail++; console.log(`  FAIL ${name}${extra ? ' :: ' + extra : ''}`); }
}

// ---- 本地夹具站 ----
const seenPaths = [];
const server = http.createServer((req, res) => {
  seenPaths.push(req.url);
  const host = `http://127.0.0.1:${server.address().port}`;
  const send = (html) => { res.writeHead(200, { 'Content-Type': 'text/html' }); res.end(html); };
  if (req.url === '/') {
    // 555 风格首页：第三个 .row（:eq(2)）里的 a 指向真实站根。
    return send(`<html><body>
      <div class="row"><a href="${host}/old1/">旧1</a></div>
      <div class="row"><a href="${host}/old2/">旧2</a></div>
      <div class="row"><a href="${host}/real">真实站</a></div>
    </body></html>`);
  }
  if (req.url === '/cz/' || req.url === '/cz') {
    // 厂长风格首页：h3 a 指向真实站根（适配器会把 host 末尾斜杠去掉，
    // 所以 /cz 与 /cz/ 都要认）。
    return send(`<html><body><h3><a href="${host}/cz-real/">厂长新站</a></h3></body></html>`);
  }
  if (req.url.startsWith('/real/api.php/app/video')) {
    return send(`<html><body><ul class="vlist">
      <li><a href="/play/1" title="片甲"><img data-src="http://x/pic1.jpg"><span class="note">更新至3集</span></a></li>
      <li><a href="/play/2" title="片乙"><img data-src="http://x/pic2.jpg"><span class="note">完结</span></a></li>
    </ul></body></html>`);
  }
  if (req.url === '/mx/' || req.url === '/mx') {
    // mxpro 模板 class_parse 夹具：10 个 li，gt(2):lt(8) 应取下标 3..7。
    const lis = Array.from({ length: 10 }, (_, i) =>
      `<li><a href="/vodshow/${i + 1}.html">分类${i + 1}</a></li>`).join('');
    return send(`<html><body><ul class="navbar-items">${lis}</ul></body></html>`);
  }
  if (req.url.startsWith('/mx/vodshow/') || req.url.startsWith('/vodshow/')) {
    return send(`<html><body>
      <a class="module-poster-item module-item" href="/mx/detail/1.html" title="模板片">
        <img class="lazyload" data-original="http://x/poster.jpg">
        <span class="module-item-note">HD</span></a>
    </body></html>`);
  }
  if (req.url === '/mx/detail/1.html') {
    // mxpro 模板二级夹具：desc 取 .module-info-item:eq(1..3)。
    return send(`<html><body><h1>模板片正片名</h1>
      <div class="module-info-item">忽略项</div>
      <div class="module-info-item">2024</div>
      <div class="module-info-item">大陆</div>
      <div class="module-info-item">演员甲</div>
      <div class="module-info-item-content">简介正文</div>
      <div class="module-tab-item">线路一</div>
      <div class="module-tab-item">线路二</div>
      <div class="module-play-list"><a href="http://x/ep1.m3u8">第1集</a><a href="http://x/ep2.m3u8">第2集</a></div>
      <div class="module-play-list"><a href="http://x/ep3.m3u8">第1集</a></div>
    </body></html>`);
  }
  if (req.url === '/bad/') {
    res.writeHead(404); return res.end('not found');
  }
  res.writeHead(404); res.end('no fixture');
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const PORT = server.address().port;
const H = `http://127.0.0.1:${PORT}`;

function makeContext() {
  const sandbox = { console };
  sandbox.globalThis = sandbox;
  vm.createContext(sandbox);
  sandbox.fv = {
    fetch: async (url, opts) => {
      opts = opts || {};
      const res = await fetch(url, {
        method: opts.method || 'GET',
        headers: opts.headers || {},
        body: opts.body || undefined,
        redirect: 'follow',
      });
      const text = await res.text();
      return { status: res.status, text, json: () => JSON.parse(text) };
    },
    log: () => {},
  };
  vm.runInContext(adapterJs, sandbox);
  return sandbox;
}

try {
  // ---- 1. hostJs（555 风格）：取站后 HOST 改写，后续请求走新 HOST ----
  console.log('== hostJs 555 风格 ==');
  {
    const ctx = makeContext();
    const rule = `var rule = {
      title: '夹具555', host: '${H}',
      hostJs: 'print(HOST);let html=request(HOST,{headers:{"User-Agent":PC_UA}});let src=jsp.pdfh(html,".row:eq(2)&&a&&href");print(src);HOST=src+"/api.php/app/"',
      class_name: '电影&电视剧', class_url: '1&2',
      url: 'video?tid=fyclass&pg=fypage',
      一级: '.vlist li;a&&title;img&&data-src;.note&&Text;a&&href'
    };`;
    await ctx.spider.init(rule);
    check('init 成功', true);
    check('HOST 被 hostJs 改写为真实站', ctx.HOST === `${H}/real/api.php/app`, `HOST=${ctx.HOST}`);
    const cat = await ctx.spider.category('1', 1);
    check('分类走新 HOST 取到 2 条', cat.list.length === 2, JSON.stringify(cat.list).slice(0, 200));
    check('分类首条名字/备注正确', cat.list[0].vod_name === '片甲' && cat.list[0].vod_remarks === '更新至3集');
    check('请求确实打到新 HOST 路径', seenPaths.some((p) => p.startsWith('/real/api.php/app/video?tid=1')));
  }

  // ---- 2. hostJs（厂长风格）：HOST = h3 a 的链接 ----
  console.log('== hostJs 厂长风格 ==');
  {
    const ctx = makeContext();
    const rule = `var rule = {
      title: '夹具厂长', host: '${H}/cz/',
      hostJs: 'print(HOST);let html=request(HOST,{headers:{"User-Agent":PC_UA}});HOST = jsp.pdfh(html,"h3&&a&&href")',
      class_name: '电影', class_url: 'movie_bt',
      url: '/movie_bt/page/fypage', 一级: '.vlist li;a&&title;img&&data-src;.note&&Text;a&&href'
    };`;
    await ctx.spider.init(rule);
    check('HOST 被改写为 h3 链接', ctx.HOST === `${H}/cz-real`, `HOST=${ctx.HOST}`);
  }

  // ---- 3. hostJs 失败：init 抛错，且适配器不崩（同上下文可再加载好规则）----
  console.log('== hostJs 失败不崩 ==');
  {
    const ctx = makeContext();
    const bad = `var rule = { title: '夹具坏站', host: '${H}/bad/',
      hostJs: 'let html=request(HOST);HOST = jsp.pdfh(html,"h3&&a&&href")',
      class_name: '电影', class_url: '1', url: '/x', 一级: '*' };`;
    let err = '';
    try { await ctx.spider.init(bad); } catch (e) { err = String(e.message || e); }
    check('404 取站时 init 抛错', /404/.test(err), err.slice(0, 120));
    const good = `var rule = { title: '夹具好站', host: '${H}',
      class_name: '电影', class_url: '1', url: '/x', 一级: '*' };`;
    await ctx.spider.init(good);
    check('失败后同上下文仍可加载好规则', ctx.HOST === H);
  }

  // ---- 4. muban 模板继承（mxpro）+ class_parse + 二级 tabs/lists ----
  console.log('== muban mxpro 模板 ==');
  {
    const ctx = makeContext();
    const rule = `var rule = {
      title: '夹具mxpro', 模板: 'mxpro', host: '${H}/mx',
      url: '/vodshow/fyclass--------fypage---.html',
      detailUrl: '/mx/detail/fyid.html'
    };`;
    await ctx.spider.init(rule);
    check('init 成功（模板合并）', true);
    const home = await ctx.spider.home(false);
    check('class_parse 取到 5 个分类（gt(2):lt(8)）', home.class.length === 5, JSON.stringify(home.class));
    check('分类 tid 取自正则捕获组', home.class[0].type_id === '4' && home.class[0].type_name === '分类4');
    const cat = await ctx.spider.category('4', 1);
    check('模板一级取到 1 条', cat.list.length === 1 && cat.list[0].vod_name === '模板片', JSON.stringify(cat.list).slice(0, 160));
    const det = await ctx.spider.detail('4$1');
    const vod = det.list[0];
    check('模板二级标题正确', vod.vod_name === '模板片正片名', vod.vod_name);
    check('模板二级 desc 取 eq(1..3)', vod.vod_remarks === '2024', vod.vod_remarks);
    check('tabs 取到两线路', vod.vod_play_from === '线路一$$$线路二', vod.vod_play_from);
    check('lists 按 #id 分组', vod.vod_play_url === '第1集$http://x/ep1.m3u8#第2集$http://x/ep2.m3u8$$$第1集$http://x/ep3.m3u8', vod.vod_play_url);
  }

  // ---- 5. muban 字段覆盖 + Object.assign 写法 + 模板隔离 ----
  console.log('== muban 覆盖与隔离 ==');
  {
    const ctx = makeContext();
    // A：改模板二级 desc 再继承，desc 应为覆盖值。
    const ruleA = `muban.mxpro.二级.desc = '.module-info-item-content&&Text';
      var rule = { title: '夹具A', 模板: 'mxpro', host: '${H}/mx',
        url: '/vodshow/fyclass--------fypage---.html', detailUrl: '/mx/detail/fyid.html' };`;
    await ctx.spider.init(ruleA);
    const detA = await ctx.spider.detail('4$1');
    check('改模板字段后 desc 走覆盖值', detA.list[0].vod_remarks === '简介正文', detA.list[0].vod_remarks);
    // B：同一上下文再加载未覆盖的 mxpro 规则，模板应是全新副本。
    const ruleB = `var rule = { title: '夹具B', 模板: 'mxpro', host: '${H}/mx',
      url: '/vodshow/fyclass--------fypage---.html', detailUrl: '/mx/detail/fyid.html' };`;
    await ctx.spider.init(ruleB);
    const detB = await ctx.spider.detail('4$1');
    check('模板改动不泄漏到下一次加载', detB.list[0].vod_remarks === '2024', detB.list[0].vod_remarks);
    // C：Object.assign(muban.首图, {...}) 写法。
    const ruleC = `var rule = Object.assign(muban.首图, { title: '夹具C', host: '${H}/mx',
      class_name: '电影', class_url: '1', url: '/vodshow/fyclass--------fypage---/' });`;
    await ctx.spider.init(ruleC);
    check('Object.assign 模板写法可加载', ctx.HOST === `${H}/mx`);
    // D：未知模板名抛错。
    let err = '';
    try {
      await ctx.spider.init(`var rule = { title: '夹具D', 模板: '不存在的模板', host: '${H}' };`);
    } catch (e) { err = String(e.message || e); }
    check('未知模板名抛错且文案含已内置名单', /未内置的模板/.test(err) && /mxpro/.test(err), err.slice(0, 120));
  }

  // ---- 6. 选择器伪类：负数 eq 与 gt/lt 连写 ----
  console.log('== 选择器伪类 ==');
  {
    const ctx = makeContext();
    const html = '<div class="items"><p>甲</p><p>乙</p><p>丙</p><p>丁</p></div>';
    check('p:eq(-2) 取倒数第 2 个', ctx.pdfh(html, '.items p:eq(-2)&&Text') === '丙');
    check('p:eq(-1) 取倒数第 1 个', ctx.pdfh(html, '.items p:eq(-1)&&Text') === '丁');
    const lis = ctx.pdfa('<ul><li>a</li><li>b</li><li>c</li><li>d</li><li>e</li><li>f</li><li>g</li><li>h</li></ul>', 'li:gt(0):lt(7)');
    check('li:gt(0):lt(7) 取下标 1..6 共 6 个', lis.length === 6, `length=${lis.length}`);
  }
} finally {
  server.close();
}

console.log(`\n==== ${pass} 通过 / ${fail} 失败 ====`);
process.exit(fail ? 1 : 0);
