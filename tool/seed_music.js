// 继续观看种子截图：在 seed_arc 基础上再注入带进度的播放历史。
// 用法 electron seed_music.js <url> <w> <h> <out.png> <style 0影院|1毛玻璃|2浅色> [clickX clickY ...]
const { app, BrowserWindow } = require('electron');
const fs = require('fs');

app.setPath('userData', '/tmp/fv-profile-' + Date.now());
app.commandLine.appendSwitch('enable-unsafe-swiftshader');
app.commandLine.appendSwitch('use-gl', 'swiftshader');
app.disableHardwareAcceleration();

const scriptIdx = process.argv.findIndex((a) => a.endsWith('seed_music.js'));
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
  const histItem = (id, name, year) => ({
    siteKey: 'archive_org',
    id: id,
    name: name,
    pic: 'http://127.0.0.1:8934/img/' + id,
    year: year,
    area: '',
    typeName: '经典电影',
    remarks: '',
    director: '',
    actor: '',
    tags: [],
  });
  const history = [
    {
      item: histItem('TheFastandtheFuriousJohnIreland1954goofyrip', 'The Fast And The Furious', '1955'),
      sourceName: '默认线路',
      episodeName: '正片',
      playUrl: 'https://archive.org/download/TheFastandtheFuriousJohnIreland1954goofyrip/512kb.mp4',
      positionMs: 32 * 60 * 1000,
      durationMs: 74 * 60 * 1000,
      updatedAt: Date.now() - 3600 * 1000,
    },
    {
      item: histItem('charlie_chaplin_film_fest', 'Charlie Chaplin Festival', '1938'),
      sourceName: '默认线路',
      episodeName: '正片',
      playUrl: 'https://archive.org/download/charlie_chaplin_film_fest/512kb.mp4',
      positionMs: 12 * 60 * 1000,
      durationMs: 58 * 60 * 1000,
      updatedAt: Date.now() - 7200 * 1000,
    },
    {
      item: histItem('sex_madness', 'Sex Madness', '1938'),
      sourceName: '默认线路',
      episodeName: '正片',
      playUrl: 'https://archive.org/download/sex_madness/512kb.mp4',
      positionMs: 51 * 60 * 1000,
      durationMs: 53 * 60 * 1000,
      updatedAt: Date.now() - 86400 * 1000,
    },
  ];

  const musicSources = [
    {
      key: 'mus_demo',
      name: '示例音乐',
      type: 'audio',
      api: '',
      server: 'netease',
      playlistId: '',
      urlsText: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-1.mp3\nhttps://www.soundhelix.com/examples/mp3/SoundHelix-Song-2.mp3\nhttps://www.soundhelix.com/examples/mp3/SoundHelix-Song-3.mp3\nhttps://www.soundhelix.com/examples/mp3/SoundHelix-Song-4.mp3',
    },
  ];
  let js =
    'localStorage.setItem("flutter.fv_manual_sites_v1", ' +
    JSON.stringify(JSON.stringify(JSON.stringify(manualSites))) +
    ');' +
    'localStorage.setItem("flutter.fv_history_v1", ' +
    JSON.stringify(JSON.stringify(JSON.stringify(history))) +
    ');';
  if (styleIdx && styleIdx !== '0') {
    js += 'localStorage.setItem("flutter.fv_theme_style_v1", ' +
      JSON.stringify(styleIdx) + ');';
  }
  js +=
    'localStorage.setItem(\"flutter.fv_music_sources_v1\", ' +
    JSON.stringify(JSON.stringify(JSON.stringify(musicSources))) +
    ');' +
    'localStorage.setItem(\"flutter.fv_music_active_v1\", ' +
    JSON.stringify(JSON.stringify('mus_demo')) +
    ');';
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
