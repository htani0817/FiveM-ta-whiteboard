// 書く画面と板の絵をヘッドレス Chromium で開き、本物のマウス操作で書いて撮影する（追加の部品なし）
// node tests/ui-check.js <出力フォルダ>
// ta-cheki の ui-shot.js と同じく、Playwright が入れた headless_shell を CDP で動かす
const { spawn } = require('child_process');
const fs = require('fs');
const path = require('path');

const outDir = path.resolve(process.argv[2] || 'tests/shots');
const W = 1920;
const H = 1080;
const SHELL = path.join(process.env.LOCALAPPDATA || '', 'ms-playwright/chromium_headless_shell-1148/chrome-win/headless_shell.exe');
const port = 9336;
const htmlDir = path.join(__dirname, '..', 'html');
const fileUrl = (name, q) => 'file:///' + path.join(htmlDir, name).replace(/\\/g, '/') + (q || '');

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const failures = [];
function check(name, ok, detail) {
    console.log((ok ? 'OK   ' : 'NG   ') + name + (detail !== undefined ? '  ' + JSON.stringify(detail) : ''));
    if (!ok) failures.push(name);
}

(async () => {
    const proc = spawn(SHELL, ['--headless', '--disable-gpu', `--remote-debugging-port=${port}`, `--window-size=${W},${H}`,
        '--allow-file-access-from-files', '--hide-scrollbars', 'about:blank'], { stdio: 'ignore' });
    let ws;
    for (let i = 0; i < 50 && !ws; i++) {
        try {
            const list = await (await fetch(`http://127.0.0.1:${port}/json`)).json();
            const pg = list.find((t) => t.type === 'page');
            if (pg) {
                ws = new WebSocket(pg.webSocketDebuggerUrl);
                // 作った直後に待つと open を取りこぼすので、すぐに待ち受ける
                await new Promise((r) => ws.addEventListener('open', r));
                break;
            }
        } catch (e) { /* 起動待ち */ }
        await sleep(200);
    }
    if (!ws) { console.log('ブラウザにつながりません'); proc.kill(); process.exit(1); }
    // 何かで止まっても 90 秒で打ち切る
    setTimeout(() => { console.log('時間切れ'); proc.kill(); process.exit(1); }, 90000);
    let id = 0;
    const pending = new Map();
    const errors = [];
    ws.addEventListener('message', (e) => {
        const m = JSON.parse(e.data);
        if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); }
        if (m.method === 'Runtime.exceptionThrown') errors.push(m.params.exceptionDetails.exception?.description || m.params.exceptionDetails.text);
        if (m.method === 'Runtime.consoleAPICalled' && m.params.type === 'error') errors.push(m.params.args.map((a) => a.value || a.description).join(' '));
    });
    const send = (method, params = {}) => new Promise((r) => { const i = ++id; pending.set(i, r); ws.send(JSON.stringify({ id: i, method, params })); });
    const evalJs = async (expr) => {
        const r = await send('Runtime.evaluate', { expression: expr, returnByValue: true, awaitPromise: true });
        if (r.result.exceptionDetails) throw new Error(r.result.exceptionDetails.exception?.description || 'eval error');
        return r.result.result.value;
    };
    const shot = async (name) => {
        const r = await send('Page.captureScreenshot', { format: 'png' });
        fs.writeFileSync(path.join(outDir, name + '.png'), Buffer.from(r.result.data, 'base64'));
        console.log('shot ' + name);
    };
    const mouse = (type, x, y, extra) => send('Input.dispatchMouseEvent', Object.assign({ type, x, y, button: 'left', buttons: type === 'mouseReleased' ? 0 : 1, clickCount: 1 }, extra || {}));
    const move = (x, y) => send('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y, buttons: 0 });
    // 板の上の割合 (0〜1) を画面の座標にする
    let rect;
    const at = (u, v) => [rect.left + rect.width * u, rect.top + rect.height * v];
    async function drag(points, modifiers) {
        const [x0, y0] = at(...points[0]);
        await move(x0, y0);
        await mouse('mousePressed', x0, y0, { modifiers });
        for (let i = 1; i < points.length; i++) {
            const [x, y] = at(...points[i]);
            await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y, button: 'left', buttons: 1, modifiers });
        }
        const [x1, y1] = at(...points[points.length - 1]);
        await mouse('mouseReleased', x1, y1, { modifiers });
    }
    const click = (sel) => evalJs(`(() => { const el = document.querySelector(${JSON.stringify(sel)}); if (!el) return false; el.click(); return true; })()`);
    const key = async (k, code, vk, modifiers) => {
        await send('Input.dispatchKeyEvent', { type: 'keyDown', key: k, code, windowsVirtualKeyCode: vk, modifiers });
        await send('Input.dispatchKeyEvent', { type: 'keyUp', key: k, code, windowsVirtualKeyCode: vk, modifiers });
    };
    // 絵の 1 点の色
    const pixel = (x, y) => evalJs(`Array.from(window.__wb.paper.getContext('2d').getImageData(${x}, ${y}, 1, 1).data)`);

    fs.mkdirSync(outDir, { recursive: true });
    await send('Page.enable');
    await send('Runtime.enable');
    await send('Emulation.setDeviceMetricsOverride', { width: W, height: H, deviceScaleFactor: 1, mobile: false });

    try {
        // ---------- 書く画面 ----------
        await send('Page.navigate', { url: fileUrl('index.html', '?dev=edit') });
        await sleep(1200);
        rect = await evalJs(`(() => { const r = document.getElementById('paper').getBoundingClientRect(); return { left: r.left, top: r.top, width: r.width, height: r.height }; })()`);
        check('板が 2:1 で出る', Math.abs(rect.width / rect.height - 2) < 0.02, rect);
        await shot('01-empty');

        // ペン（黒）で波線
        const wave = [];
        for (let i = 0; i <= 40; i++) wave.push([0.08 + i * 0.008, 0.2 + Math.sin(i / 4) * 0.05]);
        await drag(wave);
        check('ペンで書ける', (await pixel(Math.round(1536 * 0.08), Math.round(768 * 0.2)))[0] < 120);

        // 赤に変えて四角、青で丸、緑で矢印
        await click('#palette .swatch[data-color="#d93025"]');
        await key('r', 'KeyR', 82);
        await drag([[0.5, 0.15], [0.6, 0.25], [0.7, 0.4]]);
        await click('#palette .swatch[data-color="#1a73e8"]');
        await key('o', 'KeyO', 79);
        await drag([[0.75, 0.15], [0.85, 0.3], [0.95, 0.45]]);
        await click('#palette .swatch[data-color="#188038"]');
        await key('a', 'KeyA', 65);
        await drag([[0.1, 0.8], [0.3, 0.6], [0.45, 0.55]]);
        // 太さを 20 にしてオレンジの直線（Shift で 45 度刻み）
        await evalJs(`(() => { const w = document.getElementById('width'); w.value = 20; w.dispatchEvent(new Event('input')); return true; })()`);
        await click('#palette .swatch[data-color="#e8710a"]');
        await key('l', 'KeyL', 76);
        await drag([[0.55, 0.6], [0.7, 0.66], [0.9, 0.7]], 8);
        check('四角の線が赤', (await pixel(Math.round(1536 * 0.5), Math.round(768 * 0.3))).slice(0, 3).join() === '217,48,37');

        // 文字（日本語）
        await key('t', 'KeyT', 84);
        const [tx, ty] = at(0.08, 0.38);
        await mouse('mousePressed', tx, ty);
        await mouse('mouseReleased', tx, ty);
        await sleep(100);
        await send('Input.insertText', { text: '会議 14:00〜' });
        await sleep(100);
        await shot('02-typing');
        await key('Enter', 'Enter', 13);
        const ops1 = await evalJs('window.__wb.state.ops.map((o) => o.type + ":" + (o.tool || o.text || ""))');
        check('操作が並ぶ', ops1.length === 6, ops1);

        // ペン先の丸（ペンに戻して板の上に置く）
        await key('p', 'KeyP', 80);
        const [cx, cy] = at(0.4, 0.5);
        await move(cx, cy);
        await sleep(100);
        const cur = await evalJs(`(() => { const c = document.getElementById('cursor'); return { hidden: c.hidden, w: c.style.width, color: c.style.borderColor }; })()`);
        check('ペン先の丸が出る', !cur.hidden && parseFloat(cur.w) > 6, cur);
        await shot('03-drawn');

        // 元に戻す・やり直し
        await key('z', 'KeyZ', 90, 2);
        check('元に戻す', (await evalJs('window.__wb.state.ops.length')) === 5);
        await key('y', 'KeyY', 89, 2);
        check('やり直し', (await evalJs('window.__wb.state.ops.length')) === 6);

        // 最近使った色に入る
        const recent = await evalJs(`Array.from(document.querySelectorAll('#recent .swatch[data-color]')).map((s) => s.dataset.color)`);
        check('最近使った色', recent[0] === '#e8710a' && recent.length >= 4, recent);

        // 消しゴム
        await key('e', 'KeyE', 69);
        await drag([[0.08, 0.2], [0.2, 0.2]]);
        check('消しゴムで消える', (await pixel(Math.round(1536 * 0.1), Math.round(768 * 0.2))).slice(0, 3).join() === '251,251,248');

        // 全消去は確認が出る
        await click('#clear');
        await sleep(100);
        check('全消去の確認が出る', await evalJs(`!document.getElementById('dialog').hidden`));
        await shot('04-clear-dialog');
        await click('#dialogNo');

        // 取り消しは変更があれば確認が出る
        await click('#cancel');
        await sleep(100);
        check('取り消しの確認が出る', await evalJs(`!document.getElementById('dialog').hidden`));
        await click('#dialogNo');

        // 確定で PNG ができる
        const png = await evalJs(`window.__wb.paper.toDataURL('image/png')`);
        check('確定の PNG', png.startsWith('data:image/png;base64,') && png.length < 3000000, png.length);
        fs.writeFileSync(path.join(outDir, 'board.txt'), png);

        // 保存した絵を元にもう一度開く（前の絵が残る）
        await evalJs(`window.__wb.openEditor({ image: ${JSON.stringify(png)} }).then(() => true)`);
        await sleep(300);
        check('前の絵の上に書ける', (await pixel(Math.round(1536 * 0.5), Math.round(768 * 0.3))).slice(0, 3).join() === '217,48,37');
        check('開き直した直後は変更なし', (await evalJs('window.__wb.state.ops.length')) === 0);

        // ---------- 見る画面 ----------
        await evalJs(`window.__wb.openViewer({ image: ${JSON.stringify(png)}, owner: '山田 太郎', editor: '佐藤' }).then(() => true)`);
        await sleep(300);
        await shot('05-view');

        // ---------- 板の DUI ----------
        await send('Emulation.setDeviceMetricsOverride', { width: 1024, height: 512, deviceScaleFactor: 1, mobile: false });
        await send('Page.navigate', { url: fileUrl('board.html', '?slot=1') });
        await sleep(600);
        await evalJs(`(window.postMessage(JSON.stringify({ action: 'image', image: ${JSON.stringify(png)} }), '*'), window.postMessage(JSON.stringify({ action: 'editor', name: '佐藤' }), '*'), true)`);
        await sleep(300);
        await shot('06-board-dui');
        await evalJs(`(window.postMessage(JSON.stringify({ action: 'editor', name: null }), '*'), true)`);
        await sleep(100);
        check('帯が消える', await evalJs(`!document.getElementById('editor').classList.contains('on')`));
    } catch (e) {
        failures.push('例外: ' + e.message);
        console.log(e);
    }
    // fetch（Lua への通知）が file:// で失敗するのは想定どおりなので除く
    const real = errors.filter((e) => !/Failed to fetch|ERR_|net::/.test(e));
    check('ページのエラーなし', real.length === 0, real);
    ws.close();
    proc.kill();
    console.log(failures.length ? '\n失敗 ' + failures.length + ' 件' : '\nすべて OK');
    process.exit(failures.length ? 1 : 0);
})();
