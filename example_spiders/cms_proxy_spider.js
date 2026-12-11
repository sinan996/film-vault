// 影视仓 JS Spider 示例：把一个苹果 CMS V10 接口包装成 Spider。
// 用法：TVBox 配置里写 {"key":"cmsproxy","name":"CMS 代理 Spider","type":3,
//      "api":"http://你的地址/cms_proxy_spider.js",
//      "ext":"http://127.0.0.1:8933/api.php/provide/vod/"}  // ext = CMS 接口地址
// 演示了 init/home/category/search/detail/play 六个方法与 fv.fetch 的用法。
let CMS = '';

var spider = {
  async init(ext) {
    CMS = String(ext || '').replace(/\/?$/, '/');
    fv.log('cms proxy init: ' + CMS);
  },
  async _get(params) {
    const qs = Object.keys(params)
      .map(k => k + '=' + encodeURIComponent(params[k])).join('&');
    const r = await fv.fetch(CMS + '?' + qs);
    return r.json();
  },
  async home() {
    const j = await this._get({ ac: 'list' });
    return { class: j.class || [], list: j.list || [] };
  },
  async category(tid, pg) {
    const j = await this._get({ ac: 'videolist', t: tid, pg: pg });
    return { list: j.list || [], page: j.page, pagecount: j.pagecount, total: j.total };
  },
  async search(wd, pg) {
    const j = await this._get({ ac: 'videolist', wd: wd, pg: pg });
    return { list: j.list || [], page: j.page, pagecount: j.pagecount, total: j.total };
  },
  async detail(id) {
    const j = await this._get({ ac: 'detail', ids: id });
    return { list: j.list || [] };
  },
  // 本示例的剧集地址已是直链，不需要 play 换址；写出来演示签名。
  async play(flag, id) {
    return { parse: 0, url: id };
  },
};
