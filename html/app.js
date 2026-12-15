// ta-whiteboard 書く画面・見る画面
// ・書いた内容は「操作の並び（ops）」で持ち、元に戻す／やり直しは並びを描き直して作る
// ・確定すると 1 枚の PNG（data URI）にして Lua へ送る。Lua がサーバーに保存する
(function () {
    'use strict';

    const BOARD_BG = '#fbfbf8';
    const FONT = '600 {size}px "Yu Gothic UI", "Meiryo UI", "Hiragino Sans", "Noto Sans JP", sans-serif';
    const LINE_HEIGHT = 1.25;
    const RECENT_KEY = 'ta-whiteboard:recent';

    // FiveM の外（ブラウザで確かめるとき）は ?dev=edit / ?dev=view で開く
    const inGame = typeof GetParentResourceName === 'function';
    const resourceName = inGame ? GetParentResourceName() : 'ta-whiteboard';

    let config = {
        width: 1536, height: 768,
        colors: ['#1b1b1f', '#5f6368', '#d93025', '#f28b82', '#e8710a', '#f9ab00',
            '#188038', '#81c995', '#1a73e8', '#8ab4f8', '#9334e6', '#795548'],
        recentColors: 6,
        widths: { min: 2, max: 40, default: 6 },
        textSizes: { min: 16, max: 120, default: 40 },
        maxHistory: 200,
        maxChars: 3000000,
    };

    const $ = (id) => document.getElementById(id);
    const app = $('app');
    const editorEl = $('editor');
    const viewerEl = $('viewer');
    const board = $('board');
    const stage = $('stage');
    const paper = $('paper');
    const overlay = $('overlay');
    const pctx = paper.getContext('2d');
    const octx = overlay.getContext('2d');
    const cursor = $('cursor');
    const textInput = $('textInput');
    const statusEl = $('status');

    // ---------- Lua とのやりとり ----------

    function post(name, body) {
        if (!inGame) return Promise.resolve({ ok: true, dev: true });
        return fetch('https://' + resourceName + '/' + name, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json; charset=UTF-8' },
            body: JSON.stringify(body || {}),
        }).then((r) => r.json()).catch(() => ({ ok: false, message: '送れませんでした' }));
    }

    function applyConfig(c) {
        if (!c || typeof c !== 'object') return;
        for (const k of Object.keys(config)) {
            if (c[k] !== undefined && c[k] !== null) config[k] = c[k];
        }
    }

    // ---------- 状態 ----------

    const state = {
        mode: null,          // 'edit' | 'view' | null
        tool: 'pen',
        color: config.colors[0],
        width: 6,
        textSize: 40,
        base: null,          // 元の絵（Image）。白なら null
        ops: [],             // 書いた操作（確定前の下書き）
        undone: [],          // やり直し用
        drawing: null,       // 書いている途中の操作
        saving: false,
        cleanAt: 0,          // 変更なしとみなす ops の長さ（画面を開いた時点は 0）
    };

    function isDirty() {
        return state.ops.length !== state.cleanAt;
    }

    // ---------- 描く ----------

    function fillBackground(ctx) {
        ctx.save();
        ctx.globalCompositeOperation = 'source-over';
        ctx.fillStyle = BOARD_BG;
        ctx.fillRect(0, 0, config.width, config.height);
        ctx.restore();
    }

    function strokeStyle(ctx, op) {
        ctx.lineCap = 'round';
        ctx.lineJoin = 'round';
        ctx.lineWidth = op.width;
        ctx.strokeStyle = op.tool === 'eraser' ? BOARD_BG : op.color;
        ctx.fillStyle = ctx.strokeStyle;
    }

    // 点の並びを、中点をつなぐ二次曲線でなめらかに引く
    function drawStroke(ctx, op) {
        const p = op.points;
        if (p.length === 0) return;
        strokeStyle(ctx, op);
        if (p.length === 1) {
            ctx.beginPath();
            ctx.arc(p[0][0], p[0][1], op.width / 2, 0, Math.PI * 2);
            ctx.fill();
            return;
        }
        ctx.beginPath();
        ctx.moveTo(p[0][0], p[0][1]);
        for (let i = 1; i < p.length - 1; i++) {
            const mx = (p[i][0] + p[i + 1][0]) / 2;
            const my = (p[i][1] + p[i + 1][1]) / 2;
            ctx.quadraticCurveTo(p[i][0], p[i][1], mx, my);
        }
        const last = p[p.length - 1];
        ctx.lineTo(last[0], last[1]);
        ctx.stroke();
    }

    function drawShape(ctx, op) {
        strokeStyle(ctx, op);
        const { x1, y1, x2, y2 } = op;
        ctx.beginPath();
        if (op.tool === 'line' || op.tool === 'arrow') {
            ctx.moveTo(x1, y1);
            ctx.lineTo(x2, y2);
            ctx.stroke();
            if (op.tool === 'arrow' && Math.hypot(x2 - x1, y2 - y1) > 1) {
                const a = Math.atan2(y2 - y1, x2 - x1);
                const len = Math.max(14, op.width * 3.5);
                const spread = Math.PI / 7;
                ctx.beginPath();
                ctx.moveTo(x2 - len * Math.cos(a - spread), y2 - len * Math.sin(a - spread));
                ctx.lineTo(x2, y2);
                ctx.lineTo(x2 - len * Math.cos(a + spread), y2 - len * Math.sin(a + spread));
                ctx.stroke();
            }
        } else if (op.tool === 'rect') {
            ctx.strokeRect(Math.min(x1, x2), Math.min(y1, y2), Math.abs(x2 - x1), Math.abs(y2 - y1));
        } else if (op.tool === 'ellipse') {
            const rx = Math.abs(x2 - x1) / 2;
            const ry = Math.abs(y2 - y1) / 2;
            ctx.ellipse((x1 + x2) / 2, (y1 + y2) / 2, Math.max(rx, 0.5), Math.max(ry, 0.5), 0, 0, Math.PI * 2);
            ctx.stroke();
        }
    }

    function drawText(ctx, op) {
        ctx.save();
        ctx.font = FONT.replace('{size}', op.size);
        ctx.fillStyle = op.color;
        // textarea（CSS）と同じ置き方にする: 行の高さ 1.25 の行の中に、フォントの上下の高さを真ん中に置き、
        // その上端から ascent 下がった所が基準線。枠線 1px ぶん右下へずらす
        ctx.textBaseline = 'alphabetic';
        const m = ctx.measureText('あ');
        const ascent = m.fontBoundingBoxAscent || op.size * 0.88;
        const descent = m.fontBoundingBoxDescent || op.size * 0.12;
        const lineH = op.size * LINE_HEIGHT;
        const lines = op.text.split('\n');
        for (let i = 0; i < lines.length; i++) {
            const baseline = op.y + 1 + i * lineH + (lineH - (ascent + descent)) / 2 + ascent;
            ctx.fillText(lines[i], op.x + 1, baseline);
        }
        ctx.restore();
    }

    function drawOp(ctx, op) {
        if (op.type === 'stroke') drawStroke(ctx, op);
        else if (op.type === 'shape') drawShape(ctx, op);
        else if (op.type === 'text') drawText(ctx, op);
        else if (op.type === 'clear') fillBackground(ctx);
    }

    function renderAll() {
        fillBackground(pctx);
        if (state.base) pctx.drawImage(state.base, 0, 0, config.width, config.height);
        for (const op of state.ops) drawOp(pctx, op);
    }

    function clearOverlay() {
        octx.clearRect(0, 0, config.width, config.height);
    }

    function pushOp(op) {
        state.ops.push(op);
        state.undone = [];
        // 古い操作は元の絵に焼き込んで、並びが長くなりすぎないようにする
        if (state.ops.length > config.maxHistory) {
            const keep = state.ops.slice(1);
            state.ops = [state.ops[0]];
            const flat = document.createElement('canvas');
            flat.width = config.width;
            flat.height = config.height;
            const fctx = flat.getContext('2d');
            fillBackground(fctx);
            if (state.base) fctx.drawImage(state.base, 0, 0, config.width, config.height);
            drawOp(fctx, state.ops[0]);
            state.base = flat;
            state.ops = keep;
            state.cleanAt = -1; // 焼き込んだので「変更なし」には戻らない
        }
        drawOp(pctx, op);
        if (op.color && op.tool !== 'eraser') rememberColor(op.color);
        updateButtons();
    }

    function undo() {
        if (state.ops.length === 0 || state.drawing) return;
        state.undone.push(state.ops.pop());
        renderAll();
        updateButtons();
    }

    function redo() {
        if (state.undone.length === 0 || state.drawing) return;
        const op = state.undone.pop();
        state.ops.push(op);
        drawOp(pctx, op);
        updateButtons();
    }

    // ---------- 道具 ----------

    const ICONS = {
        pen: '<path d="M4 20l1.2-4.6L16.5 4.1a2 2 0 012.8 0l.6.6a2 2 0 010 2.8L8.6 18.8z"/><path d="M14.5 6l3.5 3.5"/>',
        eraser: '<path d="M8 20h12"/><path d="M5.5 15.5l9-9a2 2 0 012.8 0l2.2 2.2a2 2 0 010 2.8L12 19H8.9z"/><path d="M9 12l4.5 4.5"/>',
        text: '<path d="M5 6V4.5h14V6"/><path d="M12 4.5V20"/><path d="M9 20h6"/>',
        line: '<path d="M5 19L19 5"/>',
        arrow: '<path d="M5 19L19 5"/><path d="M10 5h9v9"/>',
        rect: '<rect x="4" y="6" width="16" height="12" rx="1"/>',
        ellipse: '<ellipse cx="12" cy="12" rx="8.5" ry="6.5"/>',
        undo: '<path d="M9 7L4.5 11.5 9 16"/><path d="M5 11.5h9.5a5 5 0 010 10H11"/>',
        redo: '<path d="M15 7l4.5 4.5L15 16"/><path d="M19 11.5H9.5a5 5 0 000 10H13"/>',
        clear: '<path d="M5 7h14"/><path d="M10 7V5h4v2"/><path d="M7 7l1 13h8l1-13"/>',
    };

    function icon(name) {
        return '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">'
            + ICONS[name] + '</svg>';
    }

    const TOOLS = [
        { id: 'pen', label: 'ペン', key: 'p' },
        { id: 'eraser', label: '消しゴム', key: 'e' },
        { id: 'text', label: '文字', key: 't' },
        { id: 'line', label: '直線', key: 'l' },
        { id: 'arrow', label: '矢印', key: 'a' },
        { id: 'rect', label: '四角', key: 'r' },
        { id: 'ellipse', label: '丸', key: 'o' },
    ];

    function buildTools() {
        const rail = $('tools');
        rail.innerHTML = '';
        for (const t of TOOLS) {
            const b = document.createElement('button');
            b.type = 'button';
            b.className = 'tool-btn';
            b.dataset.tool = t.id;
            b.title = t.label + ' (' + t.key.toUpperCase() + ')';
            b.innerHTML = icon(t.id) + '<span>' + t.label + '</span>';
            b.addEventListener('click', () => setTool(t.id));
            rail.appendChild(b);
        }
        $('undo').innerHTML = icon('undo');
        $('redo').innerHTML = icon('redo');
        $('clear').innerHTML = icon('clear');
    }

    function setTool(id) {
        finishText(true);
        state.tool = id;
        for (const b of document.querySelectorAll('#tools .tool-btn')) {
            b.classList.toggle('active', b.dataset.tool === id);
        }
        board.classList.toggle('text-mode', id === 'text');
        $('widthBox').classList.toggle('off', id === 'text');
        $('sizeBox').classList.toggle('off', id !== 'text');
        updateCursorShape();
    }

    // ---------- 色 ----------

    function normalizeColor(c) {
        return typeof c === 'string' && /^#[0-9a-f]{6}$/i.test(c) ? c.toLowerCase() : null;
    }

    function loadRecent() {
        try {
            const list = JSON.parse(localStorage.getItem(RECENT_KEY) || '[]');
            return Array.isArray(list) ? list.map(normalizeColor).filter(Boolean) : [];
        } catch (e) {
            return [];
        }
    }

    let recent = loadRecent();

    function rememberColor(c) {
        c = normalizeColor(c);
        if (!c) return;
        recent = [c].concat(recent.filter((x) => x !== c)).slice(0, config.recentColors);
        try { localStorage.setItem(RECENT_KEY, JSON.stringify(recent)); } catch (e) { /* 保存できなくても使える */ }
        buildRecent();
    }

    function swatch(color, onPick) {
        const b = document.createElement('button');
        b.type = 'button';
        b.className = 'swatch';
        b.style.background = color;
        b.title = color;
        b.dataset.color = color;
        b.addEventListener('click', () => onPick(color));
        return b;
    }

    function buildPalette() {
        const box = $('palette');
        box.innerHTML = '';
        for (const c of config.colors) box.appendChild(swatch(normalizeColor(c) || '#000000', setColor));
    }

    function buildRecent() {
        const box = $('recent');
        box.innerHTML = '';
        for (let i = 0; i < config.recentColors; i++) {
            if (recent[i]) {
                box.appendChild(swatch(recent[i], setColor));
            } else {
                const e = document.createElement('span');
                e.className = 'swatch empty';
                box.appendChild(e);
            }
        }
        markColor();
    }

    function markColor() {
        for (const s of document.querySelectorAll('.swatch[data-color]')) {
            s.classList.toggle('active', s.dataset.color === state.color);
        }
    }

    function setColor(c) {
        c = normalizeColor(c);
        if (!c) return;
        state.color = c;
        $('picker').value = c;
        if (state.tool === 'eraser') setTool('pen');
        markColor();
        if (!textInput.hidden) {
            textInput.style.color = c;
            textInput.focus();
        }
        updateCursorShape();
    }

    // ---------- 太さ ----------

    function setupSliders() {
        const w = $('width');
        w.min = config.widths.min;
        w.max = config.widths.max;
        w.value = state.width;
        w.oninput = () => { state.width = Number(w.value); $('widthValue').textContent = state.width + 'px'; updateCursorShape(); };
        $('widthValue').textContent = state.width + 'px';

        const s = $('textSize');
        s.min = config.textSizes.min;
        s.max = config.textSizes.max;
        s.value = state.textSize;
        s.oninput = () => {
            state.textSize = Number(s.value);
            $('textSizeValue').textContent = state.textSize + 'px';
            if (!textInput.hidden) { layoutTextInput(); textInput.focus(); }
        };
        $('textSizeValue').textContent = state.textSize + 'px';
    }

    // ---------- 大きさを画面に合わせる ----------

    function displayScale() {
        // 画面上の 1px が絵の何 px か
        const r = paper.getBoundingClientRect();
        return r.width > 0 ? config.width / r.width : 1;
    }

    function fitBoard(stageEl, boardEl) {
        const border = 20;
        const sw = stageEl.clientWidth - border;
        const sh = stageEl.clientHeight - border;
        if (sw <= 0 || sh <= 0) return;
        const ratio = config.width / config.height;
        let w = sw;
        let h = w / ratio;
        if (h > sh) { h = sh; w = h * ratio; }
        boardEl.style.width = Math.floor(w + border) + 'px';
        boardEl.style.height = Math.floor(h + border) + 'px';
    }

    function fitAll() {
        if (state.mode === 'edit') {
            fitBoard(stage, board);
            if (!textInput.hidden) layoutTextInput();
            updateCursorShape();
        } else if (state.mode === 'view') {
            fitBoard($('viewStage'), $('viewBoard'));
        }
    }
    window.addEventListener('resize', fitAll);

    // ---------- ペン先の丸 ----------

    let lastPointer = null;

    function updateCursorShape() {
        const tool = state.tool;
        const scale = displayScale();
        if (tool === 'text') {
            cursor.hidden = true;
            return;
        }
        const size = tool === 'pen' || tool === 'eraser'
            ? Math.max(6, state.width / scale)
            : 18;
        cursor.classList.toggle('cross', tool !== 'pen' && tool !== 'eraser');
        cursor.style.width = size + 'px';
        cursor.style.height = size + 'px';
        if (tool === 'pen') {
            cursor.style.borderColor = state.color;
            cursor.style.background = hexToRgba(state.color, 0.25);
        } else if (tool === 'eraser') {
            cursor.style.borderColor = '#5f6368';
            cursor.style.background = 'rgba(255,255,255,0.6)';
        } else {
            cursor.style.borderColor = '';
            cursor.style.background = '';
        }
        if (lastPointer) moveCursor(lastPointer.x, lastPointer.y);
    }

    function hexToRgba(hex, a) {
        const n = parseInt(hex.slice(1), 16);
        return 'rgba(' + (n >> 16 & 255) + ',' + (n >> 8 & 255) + ',' + (n & 255) + ',' + a + ')';
    }

    function moveCursor(clientX, clientY) {
        // cursor は板の内側（canvas と同じ左上）を基準に置かれている
        const r = paper.getBoundingClientRect();
        const w = parseFloat(cursor.style.width) || 0;
        const h = parseFloat(cursor.style.height) || 0;
        cursor.style.transform = 'translate(' + (clientX - r.left - w / 2) + 'px,' + (clientY - r.top - h / 2) + 'px)';
    }

    // ---------- 書く操作 ----------

    function toPaper(e) {
        const r = paper.getBoundingClientRect();
        const x = (e.clientX - r.left) * (config.width / r.width);
        const y = (e.clientY - r.top) * (config.height / r.height);
        return [Math.round(Math.max(0, Math.min(config.width, x)) * 10) / 10,
            Math.round(Math.max(0, Math.min(config.height, y)) * 10) / 10];
    }

    // Shift で 45 度刻み（直線・矢印）・正方形と正円（四角・丸）
    function constrain(op, shift) {
        if (!shift) return;
        const dx = op.x2 - op.x1;
        const dy = op.y2 - op.y1;
        if (op.tool === 'line' || op.tool === 'arrow') {
            const a = Math.round(Math.atan2(dy, dx) / (Math.PI / 4)) * (Math.PI / 4);
            const len = Math.hypot(dx, dy);
            op.x2 = op.x1 + Math.cos(a) * len;
            op.y2 = op.y1 + Math.sin(a) * len;
        } else {
            const s = Math.max(Math.abs(dx), Math.abs(dy));
            op.x2 = op.x1 + Math.sign(dx || 1) * s;
            op.y2 = op.y1 + Math.sign(dy || 1) * s;
        }
    }

    board.addEventListener('pointerdown', (e) => {
        if (state.mode !== 'edit' || state.saving || e.button !== 0) return;
        if (e.target === textInput) return;
        const [x, y] = toPaper(e);
        if (state.tool === 'text') {
            e.preventDefault();
            if (!textInput.hidden) { finishText(true); return; }
            startText(x, y);
            return;
        }
        board.setPointerCapture(e.pointerId);
        if (state.tool === 'pen' || state.tool === 'eraser') {
            state.drawing = { type: 'stroke', tool: state.tool, color: state.color, width: state.width, points: [[x, y]] };
        } else {
            state.drawing = { type: 'shape', tool: state.tool, color: state.color, width: state.width, x1: x, y1: y, x2: x, y2: y };
        }
        drawPreview();
    });

    board.addEventListener('pointermove', (e) => {
        lastPointer = { x: e.clientX, y: e.clientY };
        if (state.tool !== 'text') {
            cursor.hidden = false;
            moveCursor(e.clientX, e.clientY);
        }
        const op = state.drawing;
        if (!op) return;
        const events = typeof e.getCoalescedEvents === 'function' ? e.getCoalescedEvents() : [e];
        if (op.type === 'stroke') {
            for (const ev of (events.length ? events : [e])) {
                const p = toPaper(ev);
                const last = op.points[op.points.length - 1];
                if (Math.hypot(p[0] - last[0], p[1] - last[1]) >= 1.5) op.points.push(p);
            }
        } else {
            const [x, y] = toPaper(e);
            op.x2 = x;
            op.y2 = y;
            constrain(op, e.shiftKey);
        }
        drawPreview();
    });

    function endDrawing() {
        const op = state.drawing;
        if (!op) return;
        state.drawing = null;
        clearOverlay();
        if (op.type === 'shape' && Math.hypot(op.x2 - op.x1, op.y2 - op.y1) < 2) return;
        pushOp(op);
    }

    board.addEventListener('pointerup', endDrawing);
    board.addEventListener('pointercancel', endDrawing);
    board.addEventListener('pointerleave', () => { if (!state.drawing) cursor.hidden = true; });

    // 書いている途中は上の層に出し、離したら下の層に焼く
    function drawPreview() {
        clearOverlay();
        if (state.drawing) drawOp(octx, state.drawing);
    }

    // ---------- 文字 ----------

    let textAt = null;

    function startText(x, y) {
        textAt = { x, y, color: state.color };
        textInput.value = '';
        textInput.hidden = false;
        textInput.style.color = state.color;
        layoutTextInput();
        setTimeout(() => textInput.focus(), 0);
    }

    function layoutTextInput() {
        if (!textAt) return;
        const scale = displayScale();
        const size = state.textSize / scale;
        textInput.style.left = (textAt.x / scale) + 'px';
        textInput.style.top = (textAt.y / scale) + 'px';
        textInput.style.fontSize = size + 'px';
        const lines = textInput.value.split('\n');
        textInput.style.height = (lines.length * size * LINE_HEIGHT + 2) + 'px';
        // 文字の幅を測って広げる
        const ctx = octx;
        ctx.save();
        ctx.font = FONT.replace('{size}', state.textSize);
        let maxW = 0;
        for (const l of lines) maxW = Math.max(maxW, ctx.measureText(l).width);
        ctx.restore();
        const room = (config.width - textAt.x) / scale;
        textInput.style.width = Math.min(room, Math.max(size, maxW / scale + size)) + 'px';
    }

    function finishText(keep) {
        if (textInput.hidden || !textAt) return;
        const text = textInput.value.replace(/\s+$/, '');
        const at = textAt;
        textAt = null;
        textInput.hidden = true;
        textInput.blur();
        if (keep && text !== '') {
            pushOp({ type: 'text', x: at.x, y: at.y, text, color: state.color, size: state.textSize });
        }
    }

    textInput.addEventListener('input', layoutTextInput);
    textInput.addEventListener('keydown', (e) => {
        e.stopPropagation();
        if (e.isComposing || e.keyCode === 229) return; // 日本語の変換中は Enter を奪わない
        if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); finishText(true); }
        else if (e.key === 'Escape') { e.preventDefault(); finishText(false); }
    });
    textInput.addEventListener('blur', () => {
        // 色や太さの操作で一瞬外れるときは残す。板の外を押したら確定
        setTimeout(() => {
            if (!textInput.hidden && document.activeElement !== textInput
                && !(document.activeElement && document.activeElement.closest('.bar.bottom'))) {
                finishText(true);
            }
        }, 120);
    });

    // ---------- ボタン ----------

    function updateButtons() {
        $('undo').disabled = state.ops.length === 0 || state.saving;
        $('redo').disabled = state.undone.length === 0 || state.saving;
        $('clear').disabled = state.saving;
        $('commit').disabled = state.saving;
        $('cancel').disabled = state.saving;
    }

    function setStatus(text, isError) {
        statusEl.textContent = text || '';
        statusEl.classList.toggle('error', !!isError);
    }

    // 画面の中の確認（NUI では window.confirm が使えないため）
    function ask(text, yes, no) {
        return new Promise((resolve) => {
            $('dialogText').textContent = text;
            $('dialogYes').textContent = yes;
            $('dialogNo').textContent = no;
            $('dialog').hidden = false;
            const done = (v) => {
                $('dialog').hidden = true;
                $('dialogYes').onclick = null;
                $('dialogNo').onclick = null;
                dialogAnswer = null;
                resolve(v);
            };
            dialogAnswer = done;
            $('dialogYes').onclick = () => done(true);
            $('dialogNo').onclick = () => done(false);
            $('dialogNo').focus();
        });
    }
    let dialogAnswer = null;

    $('undo').addEventListener('click', undo);
    $('redo').addEventListener('click', redo);
    $('clear').addEventListener('click', async () => {
        finishText(true);
        if (await ask('ボードを全部消しますか？\n（確定するまではボードに出ません。元に戻すこともできます）', '全部消す', 'やめる')) {
            pushOp({ type: 'clear' });
        }
    });

    $('cancel').addEventListener('click', cancelEdit);

    async function cancelEdit() {
        if (state.saving) return;
        finishText(true);
        if (isDirty() && !(await ask('書いた内容を捨てて閉じますか？', '捨てる', '書き続ける'))) return;
        await post('cancel');
        hideAll();
    }

    $('commit').addEventListener('click', async () => {
        if (state.saving) return;
        finishText(true);
        if (!isDirty()) {
            // 何も変えていないなら保存せずに閉じる
            await post('cancel');
            hideAll();
            return;
        }
        const image = paper.toDataURL('image/png');
        if (image.length > config.maxChars) {
            setStatus('絵が細かすぎて保存できません。少し消してください', true);
            return;
        }
        state.saving = true;
        updateButtons();
        setStatus('保存しています…');
        const res = await post('commit', { image });
        state.saving = false;
        updateButtons();
        if (res && res.ok) {
            setStatus('');
            if (!inGame) hideAll();
        } else {
            setStatus((res && res.message) || '保存できませんでした', true);
        }
    });

    $('closeView').addEventListener('click', closeView);

    function closeView() {
        post('closeView');
        hideAll();
    }

    // ---------- キー ----------

    document.addEventListener('keydown', (e) => {
        if (!$('dialog').hidden) {
            if (e.key === 'Escape' && dialogAnswer) dialogAnswer(false);
            return;
        }
        if (state.mode === 'view') {
            if (e.key === 'Escape') closeView();
            return;
        }
        if (state.mode !== 'edit' || state.saving) return;
        if (e.target && e.target.tagName === 'INPUT' && e.target.type !== 'range' && e.target.type !== 'color') return;
        const k = e.key.toLowerCase();
        if (e.ctrlKey && k === 'z' && !e.shiftKey) { e.preventDefault(); undo(); return; }
        if (e.ctrlKey && (k === 'y' || (k === 'z' && e.shiftKey))) { e.preventDefault(); redo(); return; }
        if (e.key === 'Escape') { e.preventDefault(); cancelEdit(); return; }
        if (e.ctrlKey || e.altKey) return;
        const t = TOOLS.find((x) => x.key === k);
        if (t) setTool(t.id);
    });

    // ---------- 開く・閉じる ----------

    function loadImage(src) {
        return new Promise((resolve) => {
            if (typeof src !== 'string' || src.indexOf('data:image/png;base64,') !== 0) { resolve(null); return; }
            const img = new Image();
            img.onload = () => resolve(img);
            img.onerror = () => resolve(false);
            img.src = src;
        });
    }

    function prepareCanvases() {
        paper.width = overlay.width = config.width;
        paper.height = overlay.height = config.height;
    }

    async function openEditor(data) {
        applyConfig(data.config);
        prepareCanvases();
        const img = await loadImage(data.image);
        if (img === false) {
            // 読めない絵の上に書くと消してしまうので開かない
            await post('cancel');
            return;
        }
        state.mode = 'edit';
        state.base = img;
        state.ops = [];
        state.undone = [];
        state.drawing = null;
        state.saving = false;
        state.cleanAt = 0;
        state.width = Math.min(Math.max(state.width || config.widths.default, config.widths.min), config.widths.max);
        state.textSize = Math.min(Math.max(state.textSize || config.textSizes.default, config.textSizes.min), config.textSizes.max);
        if (!config.colors.map(normalizeColor).includes(state.color) && !recent.includes(state.color)) state.color = normalizeColor(config.colors[0]);
        buildPalette();
        buildRecent();
        setupSliders();
        setTool(state.tool || 'pen');
        $('picker').value = state.color;
        setStatus('');
        app.hidden = false;
        viewerEl.hidden = true;
        editorEl.hidden = false;
        renderAll();
        clearOverlay();
        updateButtons();
        requestAnimationFrame(fitAll);
    }

    async function openViewer(data) {
        applyConfig(data.config);
        state.mode = 'view';
        const img = $('viewImage');
        if (typeof data.image === 'string' && data.image.indexOf('data:image/png;base64,') === 0) {
            img.src = data.image;
            img.hidden = false;
        } else {
            img.removeAttribute('src');
            img.hidden = true;
        }
        const info = [];
        if (data.owner) info.push('置いた人: ' + data.owner);
        if (data.editor) info.push(data.editor + ' さんが書いています');
        if (!data.image) info.push('まだ何も書かれていません');
        $('viewInfo').textContent = info.join('・');
        app.hidden = false;
        editorEl.hidden = true;
        viewerEl.hidden = false;
        requestAnimationFrame(fitAll);
    }

    function hideAll() {
        finishText(false);
        state.mode = null;
        state.drawing = null;
        state.base = null;
        state.ops = [];
        state.undone = [];
        $('dialog').hidden = true;
        app.hidden = true;
        editorEl.hidden = true;
        viewerEl.hidden = true;
        $('viewImage').removeAttribute('src');
    }

    window.addEventListener('message', (event) => {
        const data = event.data;
        if (!data || typeof data !== 'object') return;
        if (data.action === 'edit') openEditor(data);
        else if (data.action === 'view') openViewer(data);
        else if (data.action === 'hide') hideAll();
    });

    buildTools();
    post('ready').then((c) => { if (c && !c.dev) applyConfig(c); });

    // ブラウザで確かめる用
    if (!inGame) {
        const dev = new URLSearchParams(location.search).get('dev');
        if (dev === 'edit') openEditor({ image: null });
        else if (dev === 'view') openViewer({ image: null, owner: '山田 太郎' });
        window.__wb = { state, openEditor, openViewer, pushOp, renderAll, paper };
    }
})();
