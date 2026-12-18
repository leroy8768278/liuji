/// Served only by the temporary pairing listener. The QR fragment never appears in a GET request.
enum MobilePairingPage {
    // Only canonical private IPv4 addresses can enter the Android intent.
    // The Mac and the helper use their actual interface masks to check subnet boundaries.
    static let setupScript = #"""
    function privateBlock(ip) {
      if (typeof ip !== 'string') return 0;
      const octets = ip.split('.');
      if (octets.length !== 4 || !octets.every(o => /^(0|[1-9]\d{0,2})$/.test(o) && Number(o) <= 255)) return 0;
      const [a, b, c, d] = octets.map(Number);
      const prefix = a === 10 ? 8 : a === 172 && b >= 16 && b <= 31 ? 12 : a === 192 && b === 168 ? 16 : 0;
      if (!prefix) return 0;
      const mask = (1 << (32 - prefix)) - 1;
      const host = ((b << 16) | (c << 8) | d) & mask;
      return host === 0 || host === mask ? 0 : prefix;
    }

    function validSetup(data) {
      const block = privateBlock(data.host);
      return block !== 0 && data.host === location.hostname &&
        (data.pinnedClient === undefined ||
          (data.pinnedClient !== data.host && privateBlock(data.pinnedClient) === block)) &&
        Number.isInteger(data.port) && data.port > 0 && data.port <= 65535 &&
        typeof data.username === 'string' && data.username.length > 0 &&
        typeof data.passwordSuffix === 'string' && /^[a-z\d_-]{12}$/i.test(data.passwordSuffix) &&
        typeof data.setupToken === 'string' && /^[a-f\d]{32}$/.test(data.setupToken) &&
        typeof data.ssid === 'string' && typeof data.enterprise === 'boolean' &&
        typeof data.hasAPK === 'boolean' && Number.isFinite(data.expires);
    }

    function androidIntent(data) {
      const phone = data.pinnedClient === undefined ? '' : '/' + data.pinnedClient;
      return 'intent://connect/' + data.host + '/' + data.port + '/' + data.setupToken + phone +
        '#Intent;scheme=liuji;package=local.packetscope.helper;end';
    }
    """#

    static let html: String = #"""
    <!doctype html>
    <html lang="zh-CN">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>流迹 · 手机接入</title>
    <style>
    :root {
      color-scheme: light dark;
      --page: #edf4f3; --card: white; --ink: #152c32; --muted: #53676b;
      --accent: #006f65; --fill: #dbf2eb; --line: #e2ebeb;
    }
    @media (prefers-color-scheme: dark) {
      :root {
        --page: #141f24; --card: #1b252b; --ink: #e7f0ef; --muted: #a9bcbd;
        --accent: #67d7c2; --fill: #173c38; --line: #2e3c42;
      }
    }
    body {
      margin: 0 auto; max-width: 440px; padding: 24px 16px; background: var(--page);
      color: var(--ink); font: 15px/1.6 -apple-system, system-ui, sans-serif;
    }
    [hidden] { display: none !important; }
    header { display: flex; align-items: center; gap: 10px; margin: 0 4px 18px; color: var(--muted); }
    strong { color: var(--ink); font-size: 18px; }
    main { padding: 22px 18px; background: var(--card); border: 1px solid var(--line); border-radius: 20px; }
    h1 { margin: 0; font-size: 22px; }
    p { margin: 6px 0 0; color: var(--muted); }
    #platforms { display: flex; gap: 4px; margin: 18px 0; }
    #ssid { white-space: pre-wrap; overflow-wrap: anywhere; color: var(--ink); font-weight: 600; }
    a, summary { color: var(--accent); font-weight: 600; line-height: 1.5; }
    a { display: inline-block; padding: 10px 0; text-underline-offset: 3px; }
    a.primary {
      display: block; padding: 12px; margin: 12px 0; border-radius: 12px; text-align: center;
      color: var(--card); background: var(--accent); text-decoration: none;
    }
    ol { padding-left: 1.5em; margin: 10px 0; }
    li { margin: 6px 0; }
    li::marker { color: var(--accent); font-weight: 600; }
    details { border-top: 1px solid var(--line); margin-top: 14px; }
    summary { padding: 14px 0 8px; cursor: pointer; }
    #expiry { font-size: 14px; margin-top: 14px; }
    #code {
      margin: 20px 0 12px; padding: 18px 0; border-radius: 12px; background: var(--fill);
      text-align: center; font: 600 clamp(28px, 9vw, 40px)/1.3 ui-monospace, monospace;
      color: var(--accent); letter-spacing: .15em; text-indent: .15em;
    }
    #fields { margin: 16px 0; border-top: 1px solid var(--line); }
    .row {
      display: grid; grid-template-columns: 4em minmax(0, 1fr) auto; gap: 8px;
      align-items: center; padding: 6px 0; border-bottom: 1px solid var(--line);
    }
    .row span, small { font-size: 14px; color: var(--muted); }
    .row code { overflow-wrap: anywhere; font-size: 15px; -webkit-user-select: all; user-select: all; }
    button {
      background: transparent; color: var(--accent); border: 0; min-height: 44px; min-width: 48px;
      font: inherit; font-weight: 600; padding: 0 4px; border-radius: 10px;
    }
    button:active, [aria-pressed=true] { background: var(--fill); }
    [aria-pressed] { flex: 1; }
    [aria-pressed=false] { color: var(--muted); }
    small { display: block; margin-top: 16px; }
    </style>
    </head>
    <body>
    <header>
      <svg width="34" height="34" viewBox="0 0 34 34" fill="none" aria-hidden="true">
        <rect width="34" height="34" rx="8" fill="#122c3a"/>
        <path d="M8 12H12C17 12 17 22 22 22H26" stroke="#5598ab" stroke-width="1.5"/>
        <path d="M7 22H11C17 22 17 12 23 12H27" stroke="#55f5cf" stroke-width="2.5" stroke-linecap="round"/>
      </svg>
      <strong>流迹</strong>手机接入
    </header>
    <main>
      <div role="status">
        <h1 id="title">正在联系 Mac…</h1>
        <div id="code" hidden></div>
        <p id="hint">请保持手机和 Mac 连接同一 Wi-Fi。</p>
      </div>
      <noscript>请使用支持 JavaScript 的浏览器重新扫码。</noscript>
      <section id="settings" hidden>
        <div id="setup">
          <div id="platforms" role="group" aria-label="手机系统">
            <button id="ios" type="button" aria-controls="iosSetup">iPhone / iPad</button>
            <button id="android" type="button" aria-controls="androidSetup">Android</button>
          </div>
          <div id="iosSetup" hidden>
            <div id="wifi" hidden>
              <p>仅配置 Wi-Fi「<bdi id="ssid"></bdi>」的代理。请先核对网络名称。</p>
              <a id="profile" class="primary" rel="noreferrer">下载代理描述文件</a>
              <ol>
                <li>在 Safari 中允许下载。前往「设置 → 已下载描述文件」。</li>
                <li>核对「流迹 Wi-Fi 临时代理」仅包含指定的 Wi-Fi 配置后确认安装。重新连接时，系统可能要求输入 Wi-Fi 密码。</li>
              </ol>
              <p>已设为 2 小时后自动移除。提前结束或到时仍未移除，请在「设置 → 通用 → VPN 与设备管理」中移除此描述文件。</p>
            </div>
            <p id="unavailable" hidden></p>
            <details id="surgeOptions">
              <summary>已安装 Surge？</summary>
              <p>仅在允许使用 VPN 的网络中使用。导入后在 Surge 中选择并启动流迹配置。结束时停用并恢复原配置。</p>
              <a id="surge" rel="noreferrer">导入到 Surge</a>
            </details>
          </div>
          <div id="androidSetup" hidden>
            <p>请勿刷新。安装「流迹接入」后，返回此页点「打开流迹助手」。若无法唤起助手，请在 Mac 点「重新扫码接入」，用 Chrome 打开新码。</p>
            <p id="confirmMac" hidden>本次允许跨网段连接。请先在助手中核对 Mac 和手机的 Wi-Fi 地址，点「确认连接此 Mac」。</p>
            <a id="helper" class="primary" rel="noreferrer">打开流迹助手</a>
            <div id="install" hidden>
              <a id="apk" rel="noreferrer">首次使用，下载「流迹接入」安装包</a>
              <p>需要 Android 10 及以上。请先将安装包的 SHA-256 与 Mac 显示的值核对，一致后再安装。</p>
            </div>
            <p id="noAPK" hidden>请先安装可信来源的流迹助手，再回到本页打开。</p>
            <ol>
              <li>核对「流迹接入」和 Mac 上的六位数字，一致后确认接入。请按提示允许通知和系统 VPN 请求。</li>
              <li>调试结束后，在流迹助手或通知栏点「停止代理」。</li>
            </ol>
            <p>已通过 USB 调试连接的 Android 手机，可在 Mac 的「手机接入」里选择「USB 免安装」，无需安装助手或启用 VPN。</p>
          </div>
        </div>
        <p id="expiry" role="status"></p>
        <details>
          <summary>手动接入</summary>
          <p id="guide"></p>
          <div id="fields"></div>
          <p id="copyHint" role="status"></p>
          <p>调试结束后，请恢复原来的 Wi-Fi 代理设置。</p>
        </details>
        <small>仅在可信网络上使用，请勿分享接入链接或代理凭据。支持系统代理的应用请求将发往这台 Mac。结束时请先停用手机端配置，再在 Mac 上停止手机代理。</small>
      </section>
    </main>
    <script>
    (() => {
      const fragment = /^([\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12})\.([a-z\d_-]{12})$/i.exec(location.hash.slice(1));
      history.replaceState(null, '', '/pair');
      const [, token, passwordPrefix] = fragment || [];
      const byID = id => document.getElementById(id);
      const code = byID('code');
      const isAndroid = /Android/i.test(navigator.userAgent);
      const deadline = Date.now() + 300000;
      let failures = 0;

      function expired(title = '接入链接已失效', hint = '请检查 Wi-Fi 连接，在 Mac 上重新生成接入码。') {
        code.hidden = true;
        byID('title').textContent = title;
        byID('hint').textContent = hint + '若 Mac 已确认接入，请点「重新扫码接入」。';
      }

      const scan = '请重新扫描 Mac 上的二维码，Android 用 Chrome 打开，iPhone 用 Safari 打开。';
      if (!token) return expired('接入链接不完整', '刷新页面或复制地址栏链接会丢失接入码。' + scan);
      if (typeof fetch !== 'function' || typeof AbortController !== 'function') {
        return expired('当前浏览器不支持扫码接入', scan);
      }

      function field(label, value) {
        const row = document.createElement('div');
        row.className = 'row';
        const name = document.createElement('span');
        name.textContent = label;
        const text = document.createElement('code');
        text.textContent = value;
        const button = document.createElement('button');
        button.type = 'button';
        button.textContent = '复制';
        button.setAttribute('aria-label', '复制' + label);
        button.onclick = () => {
          // LAN HTTP pages generally cannot use navigator.clipboard.
          const selection = window.getSelection();
          selection.selectAllChildren(text);
          let copied = false;
          try { copied = document.execCommand('copy'); } catch (error) {}
          if (copied) selection.removeAllRanges();
          byID('copyHint').textContent = copied ? label + '已复制' : '请长按选中的' + label + '并复制。';
        };
        row.append(name, text, button);
        byID('fields').append(row);
      }

      function guide(android) {
        byID('ios').setAttribute('aria-pressed', String(!android));
        byID('android').setAttribute('aria-pressed', String(android));
        byID('iosSetup').hidden = android;
        byID('androidSetup').hidden = !android;
        byID('guide').textContent = android
          ? '编辑当前 Wi-Fi，选择「高级选项 → 代理 → 手动」。填写服务器和端口并保存。在支持代理认证的应用中按提示输入用户名和密码。'
          : '在「设置 → Wi-Fi」中轻点当前网络旁的 ⓘ，选择「配置代理 → 手动」。填写服务器和端口，开启「认证」，输入用户名和密码后保存。';
      }

      \#(setupScript)

      function setupLinks(data) {
        const base = 'http://' + data.host + ':' + data.port + '/.well-known/liuji-connect/' + data.setupToken + '/';
        if (data.ssid && !data.enterprise) {
          byID('ssid').textContent = data.ssid;
          byID('profile').href = base + 'Liuji.mobileconfig';
          byID('wifi').hidden = false;
        } else {
          byID('unavailable').textContent = data.enterprise
            ? '企业 Wi-Fi 的认证设置由组织管理。流迹不会覆盖它，请按组织要求选择接入方式。'
            : '未指定 Wi-Fi 名称。如需自动配置，请重新扫码，在 Mac 确认接入前填写个人 Wi-Fi 名称。';
          byID('unavailable').hidden = false;
          byID('surgeOptions').open = true;
        }
        byID('surge').href = 'surge:///install-config?url=' + encodeURIComponent(base + 'Liuji.conf');
        byID('confirmMac').hidden = data.pinnedClient === undefined;
        byID('helper').href = androidIntent(data);
        if (data.hasAPK) {
          byID('apk').href = base + 'Liuji-Android.apk';
          byID('install').hidden = false;
        } else {
          byID('noAPK').hidden = false;
        }

        const until = new Date(data.expires * 1000);
        const links = byID('setup').querySelectorAll('a');
        function checkExpiry(event) {
          if (Date.now() < until.getTime()) return;
          if (event) event.preventDefault();
          for (const link of links) {
            link.removeAttribute('href');
            link.hidden = true;
          }
          byID('install').hidden = true;
          byID('expiry').textContent = '自动配置入口已过期。请在 Mac 的「手机接入」中点「重新扫码接入」。';
        }
        byID('expiry').textContent = '自动配置仅可领取一次，有效至 ' + until.toLocaleTimeString('zh-CN') + '。';
        for (const link of links) link.addEventListener('click', checkExpiry);
        document.addEventListener('visibilitychange', () => checkExpiry());
        setTimeout(checkExpiry, Math.max(0, until.getTime() - Date.now()));
        checkExpiry();
      }

      function approved(data) {
        code.hidden = true;
        byID('title').textContent = 'Mac 已确认';
        byID('hint').textContent = '核对码 ' + data.code + ' · 请选择接入方式';
        field('服务器', data.host);
        field('端口', data.port);
        field('用户名', data.username);
        field('本次密码', passwordPrefix + data.passwordSuffix);
        byID('ios').onclick = () => guide(false);
        byID('android').onclick = () => guide(true);
        setupLinks(data);
        guide(isAndroid);
        byID('settings').hidden = false;
      }

      async function poll() {
        const left = deadline - Date.now();
        if (left <= 0) return expired();
        const request = new AbortController();
        const timeout = setTimeout(() => request.abort(), Math.min(left, 5000));
        try {
          const response = await fetch('/pair', {
            method: 'POST', headers: {'X-Liuji-Token': token, 'X-Liuji-Platform': isAndroid ? 'android' : 'ios'},
            signal: request.signal,
            credentials: 'omit', cache: 'no-store', redirect: 'error'
          });
          if (response.status !== 202 && response.status !== 200) return expired();
          const data = await response.json();
          if (!data || typeof data.code !== 'string' || !/^\d{6}$/.test(data.code) ||
              (!code.hidden && data.code !== code.textContent)) return expired();
          if (response.status === 200) {
            if (!validSetup(data)) return expired();
            return approved(data);
          }
          if (code.hidden) {
            byID('title').textContent = '请在 Mac 上核对';
            code.textContent = data.code;
            code.hidden = false;
            byID('hint').textContent = '核对码一致后，在 Mac 上确认接入。请保留此页面，代理信息会自动显示。';
          }
          failures = 0;
        } catch (error) {
          if (++failures >= 3) return expired();
        } finally {
          clearTimeout(timeout);
        }
        setTimeout(poll, Math.min(1200, deadline - Date.now()));
      }
      poll();
    })();
    </script>
    </body>
    </html>
    """#
}
