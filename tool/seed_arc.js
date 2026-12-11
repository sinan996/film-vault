// Archive 片库种子截图：注入 archive.org 适配器站点（+可选界面风格）后截图。
// 用法 electron seed_arc.js <url> <w> <h> <out.png> <style 0影院|1毛玻璃|2浅色> [clickX clickY ...]
const { app, BrowserWindow } = require('electron');
const fs = require('fs');

app.setPath('userData', '/tmp/fv-profile-' + Date.now());
app.commandLine.appendSwitch('enable-unsafe-swiftshader');
app.commandLine.appendSwitch('use-gl', 'swiftshader');
app.disableHardwareAcceleration();

const scriptIdx = process.argv.findIndex((a) => a.endsWith('seed_arc.js'));
const args = process.argv.slice(scriptIdx + 1);
const url = args[0];
const w = parseInt(args[1], 10);
const h = parseInt(args[2], 10);
const out = args[3];
const styleIdx = args[4];
const rest = args.slice(5);
const clicks = [];
for (let i = 0; i + 1 < rest.length; i += 2) {
  clicks.push([parseInt(rest[i], 10), parseInt(rest[i + 1], 10)]);
}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

setTimeout(() => { console.log('TIMEOUT'); app.exit(3); }, 170000);

app.whenReady().then(async () => {
  const win = new BrowserWindow({ width: w, height: h, show: true });
  const origin = new URL(url).origin;
  await win.loadURL(origin + '/favicon.ico');
  await sleep(1000);

  const manualSites = [
    {
      key: 'archive_org',
      name: '公共领域片库',
      type: 1,
      api: 'http://127.0.0.1:8934/api.php/provide/vod/',
      searchable: 1,
      ext: '',
    },
  ];
  let js =
    'localStorage.setItem("flutter.fv_manual_sites_v1", ' +
    JSON.stringify(JSON.stringify(JSON.stringify(manualSites))) +
    ');';
  if (styleIdx && styleIdx !== '0') {
    js += 'localStorage.setItem("flutter.fv_theme_style_v1", ' +
      JSON.stringify(styleIdx) + ');';
  }
  js += ' true;';
  await win.webContents.executeJavaScript(js);

  await win.loadURL(url);
  await sleep(24000);
  for (const pair of clicks) {
    const x = pair[0];
    const y = pair[1];
    win.webContents.sendInputEvent({ type: 'mouseDown', x: x, y: y, button: 'left', clickCount: 1 });
    win.webContents.sendInputEvent({ type: 'mouseUp', x: x, y: y, button: 'left', clickCount: 1 });
    await sleep(6000);
  }
  const img = await win.webContents.capturePage();
  fs.writeFileSync(out, img.toPNG());
  console.log('saved', out, JSON.stringify(img.getSize()));
  app.exit(0);
});
