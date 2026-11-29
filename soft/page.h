#pragma once

// Control page served at http://soft.local/
const char PAGE_HTML[] PROGMEM = R"HTML(<!doctype html>
<html><head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no,viewport-fit=cover">
<title>Soft</title>
<style>
:root{color-scheme:dark;--pvh:min(30vh,240px);--pw:calc(var(--pvh) * 135 / 240);--h:48px;--k:48px;--p:0px}
html,body{touch-action:manipulation}
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent}
body{margin:0 auto;font:18px/1.3 -apple-system,system-ui,sans-serif;background:#000;color:#ddd;
  padding:28px 0 40px;max-width:480px;-webkit-user-select:none;user-select:none}
.pad{padding:0 max(20px,env(safe-area-inset-right)) 0 max(20px,env(safe-area-inset-left))}

/* palette carousel: each item is a live preview of the board's portrait screen in that
   palette; the centered one is the selection and mirrors the board exactly */
.strip{position:relative;display:flex;gap:14px;overflow-x:auto;scroll-snap-type:x mandatory;scrollbar-width:none;
  padding:0 calc(50% - var(--pw)/2) 10px}
.strip{-webkit-mask-image:linear-gradient(90deg,transparent,#000 28%,#000 72%,transparent);
  mask-image:linear-gradient(90deg,transparent,#000 28%,#000 72%,transparent)}
.strip::-webkit-scrollbar{display:none}
.pal{display:block;flex:none;width:var(--pw);height:var(--pvh);scroll-snap-align:center;scroll-snap-stop:always;border-radius:14px;
  background:#000;image-rendering:pixelated;
  opacity:.3;transition:opacity .25s}
.pal:not(.on){cursor:pointer}
.pal.on{opacity:1}

/* chunky slider: a circle riding in a rounded track */
.ctl{display:flex;gap:12px;margin-top:20px}
.f{display:flex;flex-direction:column;gap:11px;flex:1;min-width:0}
.f.fixed{flex:none}
.lb{font-size:17px;color:#5c5c5c;padding-left:6px}
.sl,.sw{position:relative;height:var(--h);border-radius:calc(var(--h)/2);background:#141414;cursor:pointer;transition:opacity .2s,background .2s}
.sl,.sw{touch-action:none}
/* invisible hit area larger than the visible track */
.sl:before,.sw:before{content:"";position:absolute;inset:-14px -6px}
.sl .fill{position:absolute;top:0;bottom:0;left:0;border-radius:calc(var(--h)/2);background:#262626}
.knob{position:absolute;top:var(--p);width:var(--k);height:var(--k);border-radius:50%;
  background:#e6e6e6;color:#000;display:grid;place-items:center;transition:transform .15s}
.sl .v{position:absolute;left:0;top:0;white-space:nowrap;line-height:var(--h);font-size:17px;color:#7e7e7e;font-variant-numeric:tabular-nums;pointer-events:none}
/* same 4.5:1 contrast on the track (#141414) and on the fill (#262626) */
.sl .v.onfill{color:#8c8c8c}
.sw{width:calc(var(--k) * 1.8)}
.sw .knob{left:var(--p);background:#3a3a3a;color:#888;transition:left .2s,background .2s,color .2s}
.sw.on{background:#262626}
.sw.on .knob{left:calc(100% - var(--k) - var(--p));background:#e6e6e6;color:#000}
.dim{opacity:.35}
/* battery readout above the previews */
/* header: board name top left, battery top right */
.top{display:flex;justify-content:space-between;align-items:center;gap:12px;margin:0 0 36px;
  min-height:20px;font-size:17px;color:#5c5c5c}
#bat{display:flex;align-items:center;gap:10px}
#bat[hidden]{display:flex;visibility:hidden}
#batcv{display:block;image-rendering:pixelated}   /* sized in JS to whole device pixels */
.sl.off{pointer-events:none}   /* disabled while the screen is off */
#err{display:none;color:#777;text-align:center;margin-top:24px;font-size:17px}
</style>
</head><body>
<div class="top pad"><span id="name"></span><div id="bat" hidden><canvas id="batcv" width="1" height="18"></canvas></div></div>
<div class="strip" id="pals"></div>
<div class="pad" id="controls"></div>
<div id="err">Can't reach the board. Are you still on the Soft Wi-Fi?</div>

<script>
const $ = id => document.getElementById(id);
let S = null;

// ---------------------------------------------------------------- preview
// A copy of the firmware's plasma math, run against the board's clock.
const W = 135, H = 240;
const SIN = new Int8Array(256);
for (let i = 0; i < 256; i++) SIN[i] = Math.trunc(127 * Math.sin(i * 2 * Math.PI / 256));
const isin = a => SIN[a & 255];
const f32 = Math.fround;

let PALS = [];   // [[ [r,g,b], ... ], ...]
const P = {from:0, to:0, fadeStart:0, phase:0, drift:0, fade:2000};

const hex = h => [1, 3, 5].map(i => parseInt(h.substr(i, 2), 16));
function sample(p, i) {
  const n = p.length, pos = i * n, seg = pos >> 8, frac = pos & 255;
  const a = p[seg % n], b = p[(seg + 1) % n];
  return a.map((c, j) => c + Math.trunc((b[j] - c) * frac / 256));
}
// RGB565 like the panel, expanded back to 8 bits per channel
const to565 = (r, g, b) => {
  r &= 0xF8; g &= 0xFC; b &= 0xF8;
  return (255 << 24) | ((b | b >> 5) << 16) | ((g | g >> 6) << 8) | (r | r >> 5);
};

const idx = new Uint8Array(W * H);     // palette index per pixel, shared by every preview
const views = [];                      // one canvas per palette

function addView(canvas, i) {
  const ctx = canvas.getContext('2d'), img = ctx.createImageData(W, H);
  const own = new Uint32Array(256);
  for (let j = 0; j < 256; j++) own[j] = to565(...sample(PALS[i], j));
  views.push({canvas, ctx, img, px: new Uint32Array(img.data.buffer), lut: own});
}
const col = new Int32Array(W), row = new Int32Array(H), diag = new Int32Array(W + H);

function localGoTo(i, now) {
  P.from = P.to; P.to = i; P.fadeStart = now;
}

let lastT = performance.now();
function frame(now) {
  requestAnimationFrame(frame);
  const dt = now - lastT; lastT = now;
  if (!S || !PALS.length) return;

  // advance like the board, easing out any drift reported by the last sync
  const nudge = P.drift * 0.1; P.drift -= nudge;
  P.phase = ((P.phase + 2 * S.speed * dt / 33 + nudge) % 512 + 512) % 512;

  const t = Math.trunc(P.phase), k = f32(1 / f32(S.zoom)), t2 = t >> 1;
  for (let x = 0; x < W; x++) col[x] = isin(Math.trunc(f32(x * 3 * k)) + t);
  for (let y = 0; y < H; y++) row[y] = isin(Math.trunc(f32(y * 2 * k)) - t) + isin(Math.trunc(f32(f32(y * k) / 2)) + t2);
  for (let i = 0; i < W + H; i++) diag[i] = isin(Math.trunc(f32(i * 2 * k)) + t2);
  for (let y = 0, o = 0; y < H; y++)
    for (let x = 0; x < W; x++, o++)
      idx[o] = (((col[x] + row[y] + diag[x + y]) >> 2) + t) & 255;

  // The backlight looks far brighter at low PWM than a linear scale suggests, so the
  // preview follows a perceptual (gamma) curve: PWM 5 -> ~17%, half -> ~73%.
  const filter = `brightness(${Math.pow(S.brightness / 255, 0.45).toFixed(3)})`;
  views.forEach((v, i) => {
    const L = v.lut, px = v.px;   // each preview always shows its own palette (no crossfade)
    for (let o = 0; o < idx.length; o++) px[o] = L[idx[o]];
    v.ctx.putImageData(v.img, 0, 0);
    if (v.canvas.style.filter !== filter) v.canvas.style.filter = filter;
  });
  drawBatteryBadge(now);
}
requestAnimationFrame(frame);

// Line the preview's clock up with the board's.
function sync(ns, sentAt) {
  const now = performance.now(), half = (now - sentAt) / 2;
  const remote = (ns.phase + 2 * ns.speed * half / 33) % 512;
  let d = ((remote - P.phase) % 512 + 768) % 512 - 256;   // shortest way round
  if (Math.abs(d) > 40) { P.phase = remote; P.drift = 0; } else P.drift = d;
  if (!(Date.now() - (touched.palette || 0) < HOLD_MS)) {
    P.from = ns.from; P.to = ns.palette;
    P.fadeStart = now - half - ns.sinceFade;
  }
  P.fade = ns.fade || 2000;
}

// ---------------------------------------------------------------- requests
// Requests can overlap and finish out of order, so only the newest response is
// applied, and anything the user touched recently keeps its local value.
let seq = 0, applied = 0, inflight = 0;
const touched = {};
const HOLD_MS = 1500;

async function call(url) {
  const my = ++seq, sentAt = performance.now();
  inflight++;
  try {
    const r = await fetch(url, {cache:'no-store'});
    const ns = await r.json();
    $('err').style.display = 'none';
    if (my < applied) return;   // a newer response already landed
    applied = my;
    if (!PALS.length) PALS = ns.palettes.map(p => p.colors.map(hex));
    sync(ns, sentAt);
    const now = Date.now();
    if (S) for (const k in touched) if (now - touched[k] < HOLD_MS) ns[k] = S[k];
    S = ns;
    render();
  } catch (e) { $('err').style.display = 'block'; }
  finally { inflight--; }
}
const set = (k, v) => {
  const now = Date.now();
  S[k] = v;
  touched[k] = now;
  if (k === 'palette') localGoTo(v, performance.now());
  render();
  return call(`/api/set?${k}=${encodeURIComponent(typeof v === 'boolean' ? (v ? 1 : 0) : v)}`);
};

// ---------------------------------------------------------------- UI
const ICON = {
  speed: '<path d="M5 6l6 6-6 6M12 6l6 6-6 6"/>',
  zoom: '<circle cx="9" cy="14.5" r="4.5"/><circle cx="16.5" cy="7.5" r="2.5"/>',
  on: '<path d="M12 3v8"/><path d="M6.3 6.8a8 8 0 1 0 11.4 0"/>',
  brightness: '<circle cx="12" cy="12" r="3.5"/><path d="M12 3v2M12 19v2M3 12h2M19 12h2M5.6 5.6L7 7M17 17l1.4 1.4M5.6 18.4L7 17M17 7l1.4-1.4"/>',
};
const svg = k => `<svg viewBox="0 0 24 24" width="22" height="22" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round">${ICON[k]}</svg>`;

const SLIDERS = {
  speed:      {min:0,   max:4,   step:0.05, fmt:v => v == 0 ? 'paused' : (+v).toFixed(2) + '×'},
  zoom:       {min:0.4, max:3,   step:0.05, fmt:v => (+v).toFixed(2) + '×'},
  brightness: {min:5,   max:255, step:1,    fmt:v => Math.round(v / 2.55) + '%'},
};

function makeSlider(k) {
  const s = SLIDERS[k];
  const el = document.createElement('div');
  el.className = 'sl';
  el.innerHTML = `<div class="fill"></div><span class="v"></span><div class="knob">${svg(k)}</div>`;
  s.el = el;

  let last = 0, timer;
  const send = v => {
    clearTimeout(timer);
    if (Date.now() - last > 120) { last = Date.now(); set(k, v); }
    else timer = setTimeout(() => { last = Date.now(); set(k, v); }, 150);
  };
  const apply = v => {
    v = Math.min(s.max, Math.max(s.min, Math.round(v / s.step) * s.step));
    v = +v.toFixed(2);
    if (v === +S[k]) return;
    S[k] = v;
    touched[k] = Date.now();
    paint(k);
    send(v);
  };
  const span = () => el.clientWidth - el.querySelector('.knob').offsetWidth - 2 * el.querySelector('.knob').offsetTop;

  // Drag moves the knob relative to where you grabbed it; a tap jumps there.
  let start = null;
  el.onpointerdown = e => {
    el.setPointerCapture(e.pointerId);
    start = {x: e.clientX, v: +S[k], moved: false};
    el.classList.add('drag');
  };
  el.onpointermove = e => {
    if (!start) return;
    const dx = e.clientX - start.x;
    if (Math.abs(dx) > 4) start.moved = true;
    if (start.moved) apply(start.v + dx / span() * (s.max - s.min));
  };
  el.onpointerup = e => {
    if (start && !start.moved) {
      const r = el.getBoundingClientRect(), pad = el.querySelector('.knob').offsetTop;
      const kw = el.querySelector('.knob').offsetWidth;
      apply(s.min + (e.clientX - r.left - pad - kw / 2) / span() * (s.max - s.min));
    }
    start = null;
    el.classList.remove('drag');
  };
  el.onpointercancel = () => { start = null; el.classList.remove('drag'); };
  return el;
}

function paint(k) {
  const s = SLIDERS[k], el = s.el;
  const f = (S[k] - s.min) / (s.max - s.min);
  const knob = el.querySelector('.knob'), pad = knob.offsetTop, kw = knob.offsetWidth || 48;
  knob.style.left = `calc(${pad}px + (100% - ${kw + 2 * pad}px) * ${f})`;
  el.querySelector('.fill').style.width = `calc(${kw + 2 * pad}px + (100% - ${kw + 2 * pad}px) * ${f})`;

  // value sits just right of the knob, or just left of it when there's no room
  const v = el.querySelector('.v'), w = el.clientWidth, gap = 14;
  v.textContent = s.fmt(S[k]);
  const knobLeft = pad + (w - kw - 2 * pad) * f, tw = v.offsetWidth;
  const right = knobLeft + kw + gap;
  const fits = right + tw + gap <= w;
  v.style.left = (fits ? right : knobLeft - gap - tw) + 'px';
  v.classList.toggle('onfill', !fits);
}
addEventListener('resize', () => { if (S) for (const k in SLIDERS) paint(k); });

function build() {
  S.palettes.forEach((p, i) => {
    const b = document.createElement('canvas');
    b.className = 'pal';
    b.width = W; b.height = H;
    b.setAttribute('aria-label', p.name);
    addView(b, i);
    // Tapping an unselected one slides it to the center; the scroll handler then selects it.
    b.onclick = () => {
      if (b.classList.contains('on')) return;
      const strip = $('pals');
      strip.scrollTo({left: b.offsetLeft + b.offsetWidth / 2 - strip.clientWidth / 2, behavior: 'smooth'});
    };
    $('pals').appendChild(b);
  });
  $('pals').addEventListener('scroll', onStripScroll, {passive: true});

  const field = (label, el, fixed) => {
    const f = document.createElement('div');
    f.className = 'f' + (fixed ? ' fixed' : '');
    f.innerHTML = `<span class="lb">${label}</span>`;
    f.appendChild(el);
    return f;
  };
  const row = (...els) => {
    const r = document.createElement('div');
    r.className = 'ctl';
    els.forEach(e => r.appendChild(e));
    $('controls').appendChild(r);
  };


  row(field('Speed', makeSlider('speed')));
  row(field('Blob size', makeSlider('zoom')));
  swEl = document.createElement('div');
  swEl.className = 'sw';
  swEl.setAttribute('role', 'switch');
  swEl.setAttribute('aria-label', 'Screen');
  swEl.innerHTML = `<div class="knob">${svg('on')}</div>`;
  swEl.onclick = () => set('on', !S.on);
  row(field('Screen', swEl, true), field('Brightness', makeSlider('brightness')));
}

// Palette strip: whatever is swiped into the middle becomes the palette.
let centered = -1, userScroll = false, progScrollUntil = 0, settleTimer;

function nearestPal() {
  const strip = $('pals'), mid = strip.scrollLeft + strip.clientWidth / 2;
  let best = 0, bd = Infinity;
  [...strip.children].forEach((b, i) => {
    const d = Math.abs(b.offsetLeft + b.offsetWidth / 2 - mid);
    if (d < bd) { bd = d; best = i; }
  });
  return best;
}
const highlight = i => [...$('pals').children].forEach((b, j) => b.classList.toggle('on', i === j));

function onStripScroll() {
  if (performance.now() < progScrollUntil) return;   // our own centering animation
  userScroll = true;
  highlight(nearestPal());
  clearTimeout(settleTimer);
  settleTimer = setTimeout(() => {
    userScroll = false;
    const i = nearestPal();
    centered = i;
    if (i !== S.palette) set('palette', i); else render();
  }, 160);
}

// Battery readout: a pixel-for-pixel copy of the board's drawBattery() (same ring,
// flush concentric fill, clipped bolt, shimmer and 5x7 font at size 2), laid out side
// by side instead of stacked. Drawn every frame so the shimmer animates.
const FONT = {
  '0': [0x3e, 0x51, 0x49, 0x45, 0x3e], '1': [0x00, 0x42, 0x7f, 0x40, 0x00],
  '2': [0x72, 0x49, 0x49, 0x49, 0x46], '3': [0x21, 0x41, 0x49, 0x4d, 0x33],
  '4': [0x18, 0x14, 0x12, 0x7f, 0x10], '5': [0x27, 0x45, 0x45, 0x45, 0x39],
  '6': [0x3c, 0x4a, 0x49, 0x49, 0x31], '7': [0x41, 0x21, 0x11, 0x09, 0x07],
  '8': [0x36, 0x49, 0x49, 0x49, 0x36], '9': [0x46, 0x49, 0x49, 0x29, 0x1e],
  '%': [0x23, 0x13, 0x08, 0x64, 0x62],
};
const BW = 34, BH = 18, NUB = 4, TGAP = 8;
// >>> 0: to565 returns a signed int, but the Uint32Array pixels read back unsigned
const WHITE = to565(255, 255, 255) >>> 0, BLACK = to565(0, 0, 0) >>> 0;
const B = {cv: null, ctx: null, img: null, px: null, w: 0};

function bSize(w) {
  if (!B.cv) { B.cv = $('batcv'); B.ctx = B.cv.getContext('2d'); }
  if (w !== B.w) {
    B.w = w; B.cv.width = w; B.cv.height = BH;
    B.img = B.ctx.createImageData(w, BH);
    B.px = new Uint32Array(B.img.data.buffer);
  }
  B.px.fill(BLACK);
}
const bPix = (x, y, c) => { if (x >= 0 && y >= 0 && x < B.w && y < BH) B.px[y * B.w + x] = c; };
const bV = (x, y, h, c) => { for (let i = 0; i < h; i++) bPix(x, y + i, c); };
const bRect = (x, y, w, h, c) => { for (let i = 0; i < w; i++) bV(x + i, y, h, c); };
// Adafruit_GFX::fillCircleHelper / fillRoundRect, line for line
function bCircleHelper(x0, y0, r, corners, delta, c) {
  let f = 1 - r, ddx = 1, ddy = -2 * r, x = 0, y = r, px = x, py = y;
  delta++;
  while (x < y) {
    if (f >= 0) { y--; ddy += 2; f += ddy; }
    x++; ddx += 2; f += ddx;
    if (x < y + 1) {
      if (corners & 1) bV(x0 + x, y0 - y, 2 * y + delta, c);
      if (corners & 2) bV(x0 - x, y0 - y, 2 * y + delta, c);
    }
    if (y !== py) {
      if (corners & 1) bV(x0 + py, y0 - px, 2 * px + delta, c);
      if (corners & 2) bV(x0 - py, y0 - px, 2 * px + delta, c);
      py = y;
    }
    px = x;
  }
}
function bRoundRect(x, y, w, h, r, c) {
  const m = Math.trunc(Math.min(w, h) / 2);
  if (r > m) r = m;
  bRect(x + r, y, w - 2 * r, h, c);
  bCircleHelper(x + w - r - 1, y + r, r, 1, h - 2 * r - 1, c);
  bCircleHelper(x + r, y + r, r, 2, h - 2 * r - 1, c);
}
function inTri(px, py, ax, ay, bx, by, cx, cy) {
  const d1 = (px - bx) * (ay - by) - (ax - bx) * (py - by);
  const d2 = (px - cx) * (by - cy) - (bx - cx) * (py - cy);
  const d3 = (px - ax) * (cy - ay) - (cx - ax) * (py - ay);
  return !((d1 < 0 || d2 < 0 || d3 < 0) && (d1 > 0 || d2 > 0 || d3 > 0));
}

function drawBatteryBadge(now) {
  const el = $('bat');
  if (!S || S.battery == null) { el.hidden = true; return; }
  el.hidden = false;
  el.setAttribute('aria-label', `Battery ${S.battery}%${S.charging ? ', charging' : S.plugged ? ', plugged in' : ''}`);

  const pct = Math.max(0, Math.min(100, S.battery)), txt = pct + '%';
  const tw = txt.length * 12 - 2;
  bSize(BW + NUB + 1 + TGAP + tw);

  // ring + nub (same calls as the firmware)
  const bx = 0, by = 0;
  bRoundRect(bx, by, BW, BH, 5, WHITE);
  bRoundRect(bx + 2, by + 2, BW - 4, BH - 4, 3, BLACK);
  bRoundRect(bx + BW + 1, by + 5, 3, BH - 10, 1, WHITE);
  const ix = bx + 2, iy = by + 2, iw = BW - 4, ih = BH - 4;
  const fillEnd = ix + Math.trunc(iw * pct / 100);

  const shimmer = S.charging && fillEnd - ix > 2, band = 14, slant = 0.7;
  let c = 0;
  if (shimmer) {
    const t = (now % 1400) / 1400, span = fillEnd - ix + 2 * band + slant * ih;
    c = ix - band - slant * ih + t * span;
  }
  const bcx = ix + iw / 2, bcy = iy + ih / 2, k = ih / 7;

  for (let y = iy; y < iy + ih; y++)
    for (let x = ix; x < ix + iw; x++) {
      if (B.px[y * B.w + x] !== BLACK) continue;   // ring's rounded inner corners
      const filled = x < fillEnd;
      let col = filled ? WHITE : BLACK;
      if (filled && shimmer) {
        const d = Math.abs(x + 0.5 - (c + slant * (iy + ih - 1 - y))) / band;
        if (d < 1) { const v = 255 - Math.trunc(140 * 0.5 * (1 + Math.cos(Math.PI * d))); col = to565(v, v, v) >>> 0; }
      }
      const px = x + 0.5 - bcx, py = y + 0.5 - bcy;
      if (S.plugged && (inTri(px, py, 1.8 * k, -5.2 * k, -3.0 * k, 1.0 * k, 0.9 * k, 1.0 * k) ||
                        inTri(px, py, -1.8 * k, 5.2 * k, 3.0 * k, -1.0 * k, -0.9 * k, -1.0 * k)))
        col = filled ? BLACK : WHITE;
      B.px[y * B.w + x] = col;
    }

  // percent in the 5x7 GFX font at size 2, vertically centered on the battery
  let tx = BW + NUB + 1 + TGAP;
  const ty = Math.trunc((BH - 14) / 2);
  for (const ch of txt) {
    const g = FONT[ch];
    for (let i = 0; i < 5; i++)
      for (let j = 0, line = g[i]; j < 8; j++, line >>= 1)
        if (line & 1) bRect(tx + i * 2, ty + j * 2, 2, 2, WHITE);
    tx += 12;
  }
  B.ctx.putImageData(B.img, 0, 0);

  // Each badge pixel = a whole number of device pixels (2 on iPhone/retina), so it
  // stays crisp; about 12-18 CSS px tall.
  const n = Math.max(1, Math.round(14 * devicePixelRatio / 18));
  const h = BH * n / devicePixelRatio + 'px', w = B.w * n / devicePixelRatio + 'px';
  if (B.cv.style.height !== h) { B.cv.style.height = h; B.cv.style.width = w; }
  else if (B.cv.style.width !== w) B.cv.style.width = w;
}

let swEl;
function render() {
  if (S.id) $('name').textContent = `Soft Series ${S.id}`;
  if (!$('pals').children.length) build();
  if (!userScroll) {
    highlight(S.palette);
    if (centered !== S.palette) {
      const strip = $('pals'), b = strip.children[S.palette];
      progScrollUntil = performance.now() + (centered < 0 ? 100 : 800);
      strip.scrollTo({left: b.offsetLeft + b.offsetWidth / 2 - strip.clientWidth / 2,
                      behavior: centered < 0 ? 'instant' : 'smooth'});
      centered = S.palette;
    }
  }
  swEl.classList.toggle('on', !!S.on);
  swEl.setAttribute('aria-checked', !!S.on);
  SLIDERS.brightness.el.classList.toggle('dim', !S.on);
  SLIDERS.brightness.el.classList.toggle('off', !S.on);
  SLIDERS.brightness.el.setAttribute('aria-disabled', !S.on);
  $('pals').classList.toggle('dim', !S.on);   // previews dim while the screen is off
  for (const k in SLIDERS) paint(k);
}

call('/api/state');
setInterval(() => { if (!document.hidden && !inflight) call('/api/state'); }, 3000);
</script>
</body></html>
)HTML";
