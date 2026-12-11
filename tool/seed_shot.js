// 带 localStorage 种子数据的截图脚本：
// 用法 electron seed_shot.js <url> <w> <h> <out.png> <livesUrl> <epgUrl> <clickX> <clickY>
const { app, BrowserWindow } = require('electron');
const fs = require('fs');

// 每次用全新 profile，避免旧版 Flutter Web Service Worker 缓存污染新构建。
app.setPath('userData', '/tmp/fv-profile-' + Date.now());
app.commandLine.appendSwitch('enable-unsafe-swiftshader');
app.commandLine.appendSwitch('use-gl', 'swiftshader');
app.disableHardwareAcceleration();

const scriptIdx = process.argv.findIndex((a) => a.endsWith('seed_shot.js'));
const args = process.argv.slice(scriptIdx + 1);
const url = args[0];
const w = parseInt(args[1], 10);
const h = parseInt(args[2], 10);
const out = args[3];
const livesUrl = args[4];
const epgUrl = args[5];
const clickX = parseInt(args[6], 10);
const clickY = parseInt(args[7], 10);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

setTimeout(() => { console.log('TIMEOUT'); app.exit(3); }, 150000);

app.whenReady().then(async () => {
  const win = new BrowserWindow({ width: w, height: h, show: true });
  win.webContents.on('console-message', (e, level, msg) => console.log('[page]', msg));
  win.webContents.on('did-fail-load', (e, code, desc) => console.log('[fail-load]', code, desc));
  // 先加载同源静态文件种下 localStorage，再只加载一次应用，
  // 避免二次加载时被刚注册的 Service Worker 卡住首帧。
  const origin = new URL(url).origin;
  await win.loadURL(origin + '/favicon.ico');
  await sleep(1000);
  // shared_preferences_web 的存储格式：localStorage 值 = json.encode(字符串值)，
  // 即要存的字符串本身还要再 JSON 编码一层（带引号）。
  const seed = JSON.stringify([{ name: '演示直播源', url: livesUrl, epg: epgUrl }]);
  await win.webContents.executeJavaScript(
    'localStorage.setItem("flutter.fv_manual_lives_v1", ' +
      JSON.stringify(JSON.stringify(seed)) +
      '); true;'
  );
  await win.loadURL(url);
  await sleep(16000);
  win.webContents.sendInputEvent({ type: 'mouseDown', x: clickX, y: clickY, button: 'left', clickCount: 1 });
  win.webContents.sendInputEvent({ type: 'mouseUp', x: clickX, y: clickY, button: 'left', clickCount: 1 });
  await sleep(6000);
  const img = await win.webContents.capturePage();
  fs.writeFileSync(out, img.toPNG());
  console.log('saved', out, JSON.stringify(img.getSize()));
  app.exit(0);
});
