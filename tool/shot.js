// Electron 截图脚本：用法 electron shot.js <url> <w> <h> <out.png> [clickX clickY ...]
const { app, BrowserWindow } = require('electron');
const fs = require('fs');

// 每次用全新 profile，避免旧版 Flutter Web Service Worker 缓存污染新构建。
app.setPath('userData', '/tmp/fv-profile-' + Date.now());
app.commandLine.appendSwitch('enable-unsafe-swiftshader');
app.commandLine.appendSwitch('use-gl', 'swiftshader');
app.disableHardwareAcceleration();

// argv 含 electron 路径与 --no-sandbox 等开关，从脚本名之后开始取参。
const scriptIdx = process.argv.findIndex((a) => a.endsWith('shot.js'));
const args = process.argv.slice(scriptIdx + 1);
const url = args[0];
const w = parseInt(args[1], 10);
const h = parseInt(args[2], 10);
const out = args[3];
const rest = args.slice(4);
const clicks = [];
for (let i = 0; i + 1 < rest.length; i += 2) {
  clicks.push([parseInt(rest[i], 10), parseInt(rest[i + 1], 10)]);
}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

setTimeout(() => { console.log('TIMEOUT'); app.exit(3); }, 90000);

app.whenReady().then(async () => {
  const win = new BrowserWindow({ width: w, height: h, show: true });
  win.webContents.on('console-message', (e, level, msg) => console.log('[page]', msg));
  win.webContents.on('did-fail-load', (e, code, desc) => console.log('[fail-load]', code, desc));
  await win.loadURL(url);
  console.log('loaded');
  await sleep(9000);
  for (const pair of clicks) {
    const x = pair[0];
    const y = pair[1];
    win.webContents.sendInputEvent({ type: 'mouseDown', x: x, y: y, button: 'left', clickCount: 1 });
    win.webContents.sendInputEvent({ type: 'mouseUp', x: x, y: y, button: 'left', clickCount: 1 });
    await sleep(2500);
  }
  const img = await win.webContents.capturePage();
  fs.writeFileSync(out, img.toPNG());
  console.log('saved', out, JSON.stringify(img.getSize()));
  app.exit(0);
});
