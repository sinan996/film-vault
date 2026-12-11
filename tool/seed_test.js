// 测试源种子截图脚本：注入「开源测试仓 + 规则测试站」后截图。
// 用法 electron seed_test.js <url> <w> <h> <out.png> <liveUrl> [clickX clickY ...]
// liveUrl 决定仓库里直播源的地址（直连 iptv-org 或本地中转）。
const { app, BrowserWindow } = require('electron');
const fs = require('fs');

app.setPath('userData', '/tmp/fv-profile-' + Date.now());
app.commandLine.appendSwitch('enable-unsafe-swiftshader');
app.commandLine.appendSwitch('use-gl', 'swiftshader');
app.disableHardwareAcceleration();

const scriptIdx = process.argv.findIndex((a) => a.endsWith('seed_test.js'));
const args = process.argv.slice(scriptIdx + 1);
const url = args[0];
const w = parseInt(args[1], 10);
const h = parseInt(args[2], 10);
const out = args[3];
const liveUrl = args[4];
const rest = args.slice(5);
const clicks = [];
for (let i = 0; i + 1 < rest.length; i += 2) {
  clicks.push([parseInt(rest[i], 10), parseInt(rest[i + 1], 10)]);
}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

setTimeout(() => { console.log('TIMEOUT'); app.exit(3); }, 150000);

app.whenReady().then(async () => {
  const win = new BrowserWindow({ width: w, height: h, show: true });
  win.webContents.on('console-message', (e, level, msg) => console.log('[page]', msg));
  const origin = new URL(url).origin;
  await win.loadURL(origin + '/favicon.ico');
  await sleep(1000);

  const warehouse = {
    name: '开源测试仓',
    url: 'http://127.0.0.1:8933/config.json',
    spider: '',
    sites: [
      {
        key: 'testcms',
        name: '开源测试站',
        type: 1,
        api: 'http://127.0.0.1:8933/api.php/provide/vod/',
        searchable: 1,
        ext: '',
      },
    ],
    ads: [],
    parseNames: [],
    lives: [{ name: 'iptv-org 中国频道', url: liveUrl, epg: '' }],
    liveCount: 1,
  };
  const rule = {
    name: '规则测试站',
    baseUrl: 'http://127.0.0.1:8933',
    searchUrl: '/site/search/{wd}.html',
    homeUrl: '/site/',
    listSelector: '.vodlist li',
    nameSelector: '.title',
    picSelector: 'img',
    linkSelector: 'a',
    remarksSelector: '.note',
    episodeSelector: '.playlist a',
    playFrom: '默认线路',
  };
  const manualSites = [
    {
      key: 'web_test',
      name: '规则测试站',
      type: 4,
      api: 'http://127.0.0.1:8933',
      searchable: 1,
      ext: JSON.stringify(rule),
    },
  ];
  const js =
    'localStorage.setItem("flutter.fv_warehouses_v1", ' +
    JSON.stringify(JSON.stringify(JSON.stringify([warehouse]))) +
    ');' +
    'localStorage.setItem("flutter.fv_active_warehouse_v1", "0");' +
    'localStorage.setItem("flutter.fv_manual_sites_v1", ' +
    JSON.stringify(JSON.stringify(JSON.stringify(manualSites))) +
    '); true;';
  await win.webContents.executeJavaScript(js);

  await win.loadURL(url);
  await sleep(16000);
  for (const pair of clicks) {
    const x = pair[0];
    const y = pair[1];
    win.webContents.sendInputEvent({ type: 'mouseDown', x: x, y: y, button: 'left', clickCount: 1 });
    win.webContents.sendInputEvent({ type: 'mouseUp', x: x, y: y, button: 'left', clickCount: 1 });
    await sleep(5000);
  }
  const img = await win.webContents.capturePage();
  fs.writeFileSync(out, img.toPNG());
  console.log('saved', out, JSON.stringify(img.getSize()));
  app.exit(0);
});
