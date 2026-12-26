// Deskland · scape-core：本地自制主题共用的引擎（Amrit 的私人版本，不来自上游）
// 一个主题页面只需要：
//   <script>window.SCAPE = { bg, defaults, fieldKeys?, glsl, step?(dt, t), objects? }</script>
//   <script src="scape-core.js"></script><script src="share.js"></script>
// 着色器分两遍：scene(p) 只在图标挪动 / 参数变化时画进缓存（静态），live(p, base) 每帧画动的东西（30fps）。
// 场：field(p) < 0 表示靠近图标 / 小组件（边界在 0），和草地、沙滩主题同一套算法。
// 消息（宿主 / 设置窗口）：icons {r, w, vis} / settings / reset / pause，和其他主题一致。
'use strict';

const QS = new URLSearchParams(location.search);
const SAFE = (v => v.length === 4 && v.every(n => Number.isFinite(n) && n >= 0) ? { t: v[0], r: v[1], b: v[2], l: v[3] } : { t: 0, r: 0, b: 48, l: 0 })
  ((QS.get('safe') || '').split(',').filter(s => s !== '').map(Number));
const CELL_W = 76, CELL_H = 100, GRID_X0 = SAFE.l + 4, GRID_Y0 = SAFE.t + 6, TASKBAR = SAFE.b;
const WALL = QS.has('wallpaper'), PREVIEW = QS.has('preview'), DEMO = !(WALL || PREVIEW);
const SC = window.SCAPE;
// SC.weather：在画面上叠加天气（雨、雪、雾、云影、晨昏暖光）；SC.weatherData：只要实时数据（主题自己画天气）
// wx：0 实时 / 1 晴 / 2 多云 / 3 雨 / 4 雪 / 5 雾 / 6 大风 / 7 关闭；城市用名字 + 经纬度（设置窗口里搜索选好）
const WXP = (SC.weather || SC.weatherData) ? { wx: 0, cityName: 'Bengaluru, India', lat: 12.97, lon: 77.59, night: 2 } : {};
const P = Object.assign({ sigma: 80, warp: 34, adaptive: 1, night: 0, widgetLand: 1 }, SC.cursor ? { cursor: 1, curAmt: 1, curRipple: 0, curPush: 1, curLife: 1 } : {}, WXP, SC.defaults);   // widgetLand：小组件周围的地形范围（倍数，0 = 不长地形）
const DEFAULTS = Object.assign({}, P);
if (DEMO) for (const k in P) if (QS.has(k)) P[k] = +QS.get(k);   // 直接打开页面调试：?night=1&sigma=100
const STEP = 5, MORPH_MS = 1800;
let seed = QS.has('seed') ? (+QS.get('seed') | 0) : (Math.random() * 1e6) | 0;

/* ---------- 样式与画布 ---------- */
document.head.insertAdjacentHTML('beforeend', `<style>
  html, body { margin: 0; height: 100%; overflow: hidden; background: ${SC.bg || '#333'}; }
  #art { position: fixed; inset: 0; width: 100vw; height: 100vh; display: block; }
  #ghosts { position: fixed; inset: 0; pointer-events: none; }
  .ghost { position: absolute; }
  .ghost.widget { border-radius: 16px; background: rgba(255,255,255,.42); box-shadow: inset 0 0 0 1px rgba(255,255,255,.6); }
  .ghost i { position: absolute; left: 50%; top: 4px; width: 48px; height: 48px; margin-left: -24px; border-radius: 9px; background: rgba(255,255,255,.88); box-shadow: 3px 6px 8px rgba(40,60,90,.28); }
  .ghost b { position: absolute; left: 14%; right: 14%; top: 60px; height: 10px; border-radius: 5px; background: rgba(255,255,255,.75); }
  body.clean #ghosts { display: none; }
</style>`);
const cv = document.createElement('canvas'); cv.id = 'art'; document.body.prepend(cv);
const ghostsEl = document.createElement('div'); ghostsEl.id = 'ghosts';
if (!WALL) document.body.appendChild(ghostsEl);
if (QS.has('clean')) document.body.classList.add('clean');

/* ---------- 噪声 ---------- */
function hash2(x, y, k = 0) {
  let h = Math.imul(x | 0, 374761393) ^ Math.imul(y | 0, 668265263) ^ Math.imul(seed + k, 2246822519);
  h = Math.imul(h ^ (h >>> 13), 1274126177);
  return ((h ^ (h >>> 16)) >>> 0) / 4294967296;
}
function vnoise(x, y, k = 0) {
  const ix = Math.floor(x), iy = Math.floor(y), fx = x - ix, fy = y - iy;
  const ux = fx * fx * (3 - 2 * fx), uy = fy * fy * (3 - 2 * fy);
  const a = hash2(ix, iy, k), b = hash2(ix + 1, iy, k), c = hash2(ix, iy + 1, k), d = hash2(ix + 1, iy + 1, k);
  return a + (b - a) * ux + (c - a) * uy + (a - b - c + d) * ux * uy;
}
function fbm(x, y, k = 0) {
  let a = 0.5, s = 0;
  for (let i = 0; i < 4; i++) { s += a * vnoise(x, y, k + i * 7); x = x * 2.03 + 17.1; y = y * 2.03 + 17.1; a *= 0.5; }
  return s;
}
function tileNoise(x, y, px, py, k) {
  const ix = Math.floor(x), iy = Math.floor(y), fx = x - ix, fy = y - iy;
  const ux = fx * fx * (3 - 2 * fx), uy = fy * fy * (3 - 2 * fy);
  const m = (v, p) => ((v % p) + p) % p;
  const x0 = m(ix, px), x1 = m(ix + 1, px), y0 = m(iy, py), y1 = m(iy + 1, py);
  const a = hash2(x0, y0, k), b = hash2(x1, y0, k), c = hash2(x0, y1, k), d = hash2(x1, y1, k);
  return a + (b - a) * ux + (c - a) * uy + (a - b - c + d) * ux * uy;
}
function tileFbm(u, v, periods, k) {
  let s = 0, w = 0.5, tw = 0;
  for (let i = 0; i < periods.length; i++) { s += w * tileNoise(u * periods[i], v * periods[i], periods[i], periods[i], k + i * 13); tw += w; w *= 0.5; }
  return s / tw;
}
function makeNoiseImage() {
  const S = 256, d = new Uint8Array(S * S * 4);
  const chans = [[8, 16, 32, 64], [8, 16, 32, 64], [8, 16, 32], [16, 32, 64, 128]];
  for (let y = 0; y < S; y++) for (let x = 0; x < S; x++) {
    const u = x / S, v = y / S, i = (y * S + x) * 4;
    for (let c = 0; c < 4; c++) d[i + c] = Math.min(Math.max((tileFbm(u, v, chans[c], 100 + c * 50) - 0.5) * 1.9 + 0.5, 0), 1) * 255;
  }
  return { S, d };
}

/* ---------- 场（CPU）：s < 0 靠近图标 ---------- */
let W = innerWidth, H = innerHeight, Gw = 1, Gh = 1, NZ = null;
function buildNoise() {
  NZ = { wx: new Float32Array(Gw * Gh), wy: new Float32Array(Gw * Gh) };
  for (let gy = 0; gy < Gh; gy++) for (let gx = 0; gx < Gw; gx++) {
    const i = gy * Gw + gx, x = gx * STEP, y = gy * STEP;
    NZ.wx[i] = fbm(x * 0.0028, y * 0.0028, 1) - 0.47;
    NZ.wy[i] = fbm(x * 0.0028, y * 0.0028, 2) - 0.47;
  }
}
function computeField(rects) {
  const N = Gw * Gh, f1 = new Float32Array(N);
  const sig = P.sigma, is1 = 1 / (sig * sig), wa = P.warp * 2.2, wmax = wa * 0.5;
  for (const r of rects) {
    const rs = r.sg || sig, ri = 1 / (rs * rs);                    // 小组件可以有自己的 sigma（widgetLand）
    const R = 5.5 * rs + Math.max(r.hw, r.hh) * 0.5 + wmax;
    const gx0 = Math.max(0, Math.floor((r.cx - R) / STEP)), gx1 = Math.min(Gw - 1, Math.ceil((r.cx + R) / STEP));
    const gy0 = Math.max(0, Math.floor((r.cy - R) / STEP)), gy1 = Math.min(Gh - 1, Math.ceil((r.cy + R) / STEP));
    for (let gy = gy0; gy <= gy1; gy++) for (let gx = gx0; gx <= gx1; gx++) {
      const i = gy * Gw + gx;
      const qx = gx * STEP + NZ.wx[i] * wa, qy = gy * STEP + NZ.wy[i] * wa;
      let dx = Math.abs(qx - r.cx) - r.hw * 0.5, dy = Math.abs(qy - r.cy) - r.hh * 0.5;
      if (dx < 0) dx = 0; if (dy < 0) dy = 0;
      f1[i] += Math.exp(-(dx * dx + dy * dy) * ri);
    }
  }
  const c0 = Math.sqrt(-Math.log(0.35)), s = new Float32Array(N), fMin = Math.exp(-30);
  for (let i = 0; i < N; i++) {
    const g = Math.log(Math.max(f1[i], fMin));
    s[i] = sig * (Math.sqrt(Math.max(-g, 0)) - c0) - sig * 0.6 * Math.max(g, 0);
  }
  return { s };
}
function sampleArr(a, x, y) {
  const fx = Math.min(Math.max(x / STEP, 0), Gw - 1.001), fy = Math.min(Math.max(y / STEP, 0), Gh - 1.001);
  const ix = Math.floor(fx), iy = Math.floor(fy), tx = fx - ix, ty = fy - iy, i = iy * Gw + ix;
  return (a[i] * (1 - tx) + a[i + 1] * tx) * (1 - ty) + (a[i + Gw] * (1 - tx) + a[i + Gw + 1] * tx) * ty;
}

/* ---------- 着色器 ---------- */
const VS = `#version 300 es
void main() { vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2)); gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0); }`;
const PRELUDE = `
precision highp float;
uniform sampler2D uNoise, uFA, uFB, uStatic;
uniform vec2 uRes, uGrid;
uniform float uScale, uSeed, uStep, uMix, uTime, uNight;
uniform vec4 uWx;               // 天气：云影、雨、雪、雾（0..1，渐变）
uniform vec2 uWx2;              // 风、晨昏暖光
uniform float uHaze;            // 热气抖动强度（0..1，主题用 SCAPE.haze 打开）
uniform vec4 uCur;              // 光标：位置 xy（CSS px）、速度 zw（px/s，已平滑）
uniform float uCurA;            // 光标活跃度 0..1（停下来几秒后慢慢退到 0）；“推开”开关关掉时为 0
uniform float uCurL;            // 同上，但跟“生灵反应”开关走（着色器里需要的话）
uniform vec4 uRip[8];           // 光标划出的水波：xy 位置、z 年龄（秒）、w 强度
uniform int uRipN;
uniform vec4 uSafe;            // 上、右、下、左（CSS px）
uniform float uP[8];           // 主题参数（SCAPE.uni 列出的键）
uniform vec4 uObj[48];         // 小物体（SCAPE.objects）
uniform int uObjN;
out vec4 o;
float hash2(vec2 p) { vec3 p3 = fract(vec3(p.xyx) * 0.1031); p3 += dot(p3, p3.yzx + 33.33); return fract((p3.x + p3.y) * p3.z); }
float ss(float a, float b, float x) { float t = clamp((x - a) / (b - a), 0.0, 1.0); return t * t * (3.0 - 2.0 * t); }
vec4 N(vec2 p, float scale) { return texture(uNoise, p / scale + uSeed * 0.013); }
float fieldTex(sampler2D t, vec2 p) { return texture(t, (p / uStep + 0.5) / uGrid).r; }
float field(vec2 p) { return mix(fieldTex(uFA, p), fieldTex(uFB, p), uMix); }
float segD(vec2 p, vec2 a, vec2 b) { vec2 pa = p - a, ba = b - a; return length(pa - ba * clamp(dot(pa, ba) / dot(ba, ba), 0.0, 1.0)); }
vec2 rot(vec2 v, float a) { float c = cos(a), s = sin(a); return vec2(c * v.x - s * v.y, s * v.x + c * v.y); }
float grain(vec2 p) { return hash2(floor(p * max(uScale, 1.0))) - 0.5; }
vec4 stat(vec2 p) { return texture(uStatic, vec2(p.x, uRes.y - p.y) / uRes); }   // 读静态缓存（CSS px）
vec3 moon(vec3 col, float n) {                                                // 通用月光调色
  float lum = dot(col, vec3(0.299, 0.587, 0.114));
  vec3 m = mix(vec3(lum), col, 0.35) * vec3(0.46, 0.52, 0.64);
  m += vec3(0.04, 0.045, 0.06) * smoothstep(0.6, 0.95, lum);
  return mix(col, m, n);
}
`;
const WEATHER_GLSL = `
// ---------- 通用天气叠加：云影、雨、雪、雾、晨昏暖光 ----------
float wxStreak(vec2 p, float layer, float spd, float len) {
  vec2 q = p + vec2(p.y * 0.18, 0.0) + vec2(uTime * spd * 0.18, -uTime * spd);   // 斜着往下
  float G = 34.0 - layer * 9.0;
  vec2 c = floor(q / G), f = q - c * G;
  float h = hash2(c + layer * 31.0);
  if (h > 0.35) return 0.0;
  vec2 o = vec2(hash2(c + 7.0 + layer), hash2(c + 3.0 + layer)) * G;
  float d = segD(f, o, o + vec2(-len * 0.18, -len));
  return (1.0 - ss(0.3, 1.0 + layer * 0.25, d)) * (0.5 + 0.5 * h / 0.35);
}
float wxFlake(vec2 p, float layer) {
  float G = 46.0 - layer * 12.0, spd = 22.0 + layer * 14.0;
  vec2 q = p + vec2(sin(uTime * 0.6 + p.y * 0.01 + layer) * 12.0 + uTime * 6.0 * uWx2.x, -uTime * spd);
  vec2 c = floor(q / G), f = q - c * G;
  if (hash2(c + layer * 17.0) > 0.42) return 0.0;
  vec2 o = (0.2 + 0.6 * vec2(hash2(c + 5.0 + layer), hash2(c + 9.0 + layer))) * G;
  float r = 1.2 + layer * 0.9;
  return ss(r + 0.9, r - 0.6, length((f - o) * vec2(1.0, 0.75)));
}
vec3 weatherFx(vec2 p, vec3 col) {
  float day = 1.0 - uNight;
  // 云影：大片柔和的暗块，随风慢慢飘
  if (uWx.x > 0.001) {
    vec2 q = p * 0.45 + vec2(uTime * (6.0 + 18.0 * uWx2.x), uTime * 2.0);
    float cs = ss(0.45, 0.72, N(q, 1500.0).r * 0.7 + N(q + 37.0, 520.0).g * 0.3);
    float lum = dot(col, vec3(0.299, 0.587, 0.114));
    col = mix(col, mix(col, vec3(lum), 0.25) * 0.93, uWx.x * 0.6);          // 阴天整体发灰
    col *= 1.0 - cs * 0.22 * uWx.x * day;
  }
  // 雨：画面变暗变冷，几层斜着的雨丝
  if (uWx.y > 0.001) {
    col = mix(col, col * vec3(0.80, 0.85, 0.92), uWx.y * 0.6);
    float r = wxStreak(p, 0.0, 520.0, 16.0) + wxStreak(p, 1.0, 640.0, 22.0) * 0.8 + wxStreak(p, 2.0, 760.0, 30.0) * 0.6;
    col = mix(col, vec3(0.80, 0.86, 0.95) * (0.55 + 0.45 * day), clamp(r, 0.0, 1.0) * 0.32 * uWx.y);
  }
  // 雪：三层大小不同、轻轻摆动的雪花
  if (uWx.z > 0.001) {
    float sf = wxFlake(p, 0.0) * 0.6 + wxFlake(p, 1.0) * 0.8 + wxFlake(p, 2.0);
    col = mix(col, col * 1.04 + 0.03, uWx.z * 0.4);
    col = mix(col, vec3(0.97, 0.98, 1.0) * (0.6 + 0.4 * day), clamp(sf, 0.0, 1.0) * 0.85 * uWx.z);
  }
  // 雾：贴地的雾带慢慢漂
  if (uWx.w > 0.001) {
    vec2 q = p * 0.35 + vec2(uTime * 5.0, 0.0);
    float f = ss(0.3, 0.75, N(q, 1300.0).b * 0.7 + N(q * 1.7 + 11.0, 600.0).r * 0.3);
    vec3 fogc = mix(vec3(0.86, 0.89, 0.91), vec3(0.16, 0.19, 0.25), uNight);
    col = mix(col, fogc, uWx.w * (0.16 + 0.34 * f));
  }
  // 日出日落：暖色的低角度光
  col = mix(col, col * vec3(1.14, 0.93, 0.76) + vec3(0.03, 0.012, 0.0), uWx2.y * 0.45 * day);
  return col;
}
`;
const CURSOR_GLSL = `
// ---------- 光标互动（主题用 SCAPE.cursor 打开；宿主每帧发来光标位置） ----------
float curRipple(vec2 p) {                 // 水面起伏：每个波纹是往外扩散、渐渐变弱的一圈
  float h = 0.0;
  for (int i = 0; i < 8; i++) {
    if (i >= uRipN) break;
    vec4 r = uRip[i];
    vec2 d2 = p - r.xy;
    float R = 10.0 + r.z * 64.0, w = 10.0 + r.z * 9.0;           // 慢慢扩散的一两圈宽而低的波，越往外越平
    float d = length(d2) - R;
    if (abs(d) > 3.0 * w) continue;
    float env = exp(-r.z * 1.4) * r.w * ss(0.0, 0.35, r.z);
    h += sin(d * 0.15) * exp(-d * d / (2.0 * w * w)) * env * 0.6;
  }
  return h;
}
vec2 curRippleGrad(vec2 p) {              // 水波的斜率（拿来扭曲倒影、算高光）
  if (uRipN == 0) return vec2(0.0);
  const float e = 1.5;
  return vec2(curRipple(p + vec2(e, 0.0)) - curRipple(p - vec2(e, 0.0)), curRipple(p + vec2(0.0, e)) - curRipple(p - vec2(0.0, e))) / (2.0 * e);
}
vec2 curPush(vec2 p, float R) {           // 光标附近往外推开的位移方向（0..1），R 为影响半径
  vec2 d = p - uCur.xy; float l = length(d);
  return uCurA * d / max(l, 1.0) * exp(-l * l / (R * R));
}
float curNear(vec2 p, float R) { vec2 d = p - uCur.xy; return uCurA * exp(-dot(d, d) / (R * R)); }
`;
const MAIN = `
void main() {
  vec2 p = vec2(gl_FragCoord.x, uRes.y * uScale - gl_FragCoord.y) / uScale;
#ifdef STATIC_PASS
  o = scene(p);
#else
  vec4 b = texelFetch(uStatic, ivec2(gl_FragCoord.xy), 0);
#ifdef SCAPE_HAZE
  if (uHaze > 0.001) {                     // 热气：画面像隔着上升的热空气轻轻抖动；HAZE_MODE 0 靠近图标，1 远离图标，2 全屏
    float fh = field(p);
    float hm = HAZE_MODE == 0 ? ss(90.0, 0.0, fh) : HAZE_MODE == 1 ? ss(8.0, 70.0, fh) : 1.0;
    if (hm > 0.01) {
      vec2 wob = (N(p * vec2(1.0, 0.6) + vec2(0.0, uTime * 30.0), 40.0).rg - 0.5) * 3.6 * uHaze * hm;
      b = stat(p + wob);
    }
  }
#endif
  vec3 lc = live(p, b);
#ifdef SCAPE_WEATHER
  lc = weatherFx(p, lc);
#endif
  o = vec4(lc, 1.0);
#endif
}`;

const gl = cv.getContext('webgl2', { antialias: false });
function program(defs) {
  const mk = (type, src) => {
    const s = gl.createShader(type); gl.shaderSource(s, src); gl.compileShader(s);
    if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) { console.error(gl.getShaderInfoLog(s)); throw new Error('shader'); }
    return s;
  };
  const p = gl.createProgram();
  gl.attachShader(p, mk(gl.VERTEX_SHADER, VS));
  gl.attachShader(p, mk(gl.FRAGMENT_SHADER, '#version 300 es\n' + defs + PRELUDE + CURSOR_GLSL + SC.glsl + (SC.weather ? WEATHER_GLSL : '') + MAIN));
  gl.linkProgram(p);
  if (!gl.getProgramParameter(p, gl.LINK_STATUS)) console.error(gl.getProgramInfoLog(p));
  const U = {};
  const n = gl.getProgramParameter(p, gl.ACTIVE_UNIFORMS);
  for (let i = 0; i < n; i++) { const nm = gl.getActiveUniform(p, i).name.replace(/\[0\]$/, ''); U[nm] = gl.getUniformLocation(p, nm); }
  return { p, U };
}
const HAZE_MODES = { near: 0, far: 1, all: 2 };
const PS = program('#define STATIC_PASS\n'), PL = program((SC.weather ? '#define SCAPE_WEATHER\n' : '') + (SC.haze ? `#define SCAPE_HAZE\n#define HAZE_MODE ${HAZE_MODES[SC.haze] ?? 2}\n` : ''));
gl.bindVertexArray(gl.createVertexArray());

let noiseTex = null;
function buildNoiseTex() {
  const { S, d } = makeNoiseImage();
  noiseTex = gl.createTexture();
  gl.bindTexture(gl.TEXTURE_2D, noiseTex);
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, S, S, 0, gl.RGBA, gl.UNSIGNED_BYTE, d);
  gl.generateMipmap(gl.TEXTURE_2D);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.REPEAT);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.REPEAT);
}
const f32 = new Float32Array(1), u32 = new Uint32Array(f32.buffer);
function toHalf(v) {
  f32[0] = v; const x = u32[0];
  const sign = (x >>> 16) & 0x8000, e = ((x >>> 23) & 0xff) - 112, m = x & 0x7fffff;
  if (e <= 0) return sign; if (e >= 31) return sign | 0x7c00;
  return sign | (e << 10) | (m >>> 13);
}
const ftex = [null, null];
let fromI = 0, toI = 0, morphT0 = -1e9, morphDur = MORPH_MS, FA = null, FB = null, curMix = 1;
function allocField() {
  for (let i = 0; i < 2; i++) {
    if (ftex[i]) gl.deleteTexture(ftex[i]);
    ftex[i] = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, ftex[i]);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.R16F, Gw, Gh, 0, gl.RED, gl.HALF_FLOAT, null);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
  }
}
function uploadField(i, Fd) {
  const d = new Uint16Array(Gw * Gh);
  for (let k = 0; k < d.length; k++) d[k] = toHalf(Fd.s[k]);
  gl.bindTexture(gl.TEXTURE_2D, ftex[i]);
  gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
  gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, Gw, Gh, gl.RED, gl.HALF_FLOAT, d);
}

/* ---------- 图标 / 小组件 ---------- */
let icons = [], widgets = [];
// computeField 里用的是 hw * 0.5 当核心半宽：图标小，这样刚好；大的小组件会只剩一半，景色缩在小组件框里面（Amrit 反馈）。
// 所以小组件按整个矩形再往外放一点算，让场的边界和图标一样伸到框外面
const iconRects = () => icons.map(ic => ({ cx: ic.x + ic.w / 2, cy: ic.y + ic.h / 2, hw: Math.max(2, ic.w / 2 - 4), hh: Math.max(2, ic.h / 2 - 2) }))
  .concat(+P.widgetLand > 0.001 ? widgets.map(ic => { const wl = Math.min(2, +P.widgetLand); return { cx: ic.x + ic.w / 2, cy: ic.y + ic.h / 2, hw: ic.w + P.sigma * 0.3 * wl, hh: ic.h + P.sigma * 0.3 * wl, sg: P.sigma * Math.max(0.15, wl) }; }) : []);
const curS = (x, y) => FB ? sampleArr(FA.s, x, y) * (1 - curMix) + sampleArr(FB.s, x, y) * curMix : 999;
function commit(fromEmpty = false) {
  const nf = computeField(P.adaptive ? iconRects() : []);
  const target = 1 - toI;
  if (fromEmpty || !FA || !FB) { FA = computeField([]); uploadField(toI, FA); }
  else if (curMix < 1) {
    const s = new Float32Array(FB.s.length), a = 1 - curMix;
    for (let i = 0; i < s.length; i++) s[i] = FA.s[i] * a + FB.s[i] * curMix;
    FA = { s }; uploadField(toI, FA);
  } else FA = FB;
  FB = nf; uploadField(target, FB);
  fromI = toI; toI = target; curMix = 0;
  morphT0 = performance.now(); morphDur = fromEmpty ? 2600 : MORPH_MS;
  cacheOK = false;
  if (SC.onField) SC.onField();
}
function refresh() {
  FA = FB = computeField(P.adaptive ? iconRects() : []);
  uploadField(toI, FB); fromI = toI; curMix = 1; morphT0 = -1e9; cacheOK = false;
  if (SC.onField) SC.onField();
}
function drawGhosts() {
  ghostsEl.innerHTML = icons.map(ic => `<div class="ghost" style="left:${ic.x}px;top:${ic.y}px;width:${ic.w}px;height:${ic.h}px"><i></i><b></b></div>`).join('')
    + widgets.map(ic => `<div class="ghost widget" style="left:${ic.x}px;top:${ic.y}px;width:${ic.w}px;height:${ic.h}px"></div>`).join('');
}

/* ---------- 静态缓存 ---------- */
let cacheOK = false, sFbo = null, sTex = null, sW = 0, sH = 0;
function ensureStatic() {
  if (sTex && sW === cv.width && sH === cv.height) return;
  sW = cv.width; sH = cv.height; cacheOK = false;
  if (sTex) gl.deleteTexture(sTex);
  if (!sFbo) sFbo = gl.createFramebuffer();
  sTex = gl.createTexture();
  gl.bindTexture(gl.TEXTURE_2D, sTex);
  gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA8, sW, sH);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
  gl.bindFramebuffer(gl.FRAMEBUFFER, sFbo);
  gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, sTex, 0);
  gl.bindFramebuffer(gl.FRAMEBUFFER, null);
}

/* ---------- 尺寸 / 主循环 ---------- */
function resize() {
  W = innerWidth; H = innerHeight;
  const scale = PREVIEW ? 0.45 : Math.min(devicePixelRatio || 1, 2);
  const box = cv.getBoundingClientRect();
  cv.width = Math.round((box.width || W) * scale); cv.height = Math.round((box.height || H) * scale); cv._scale = scale;
  Gw = Math.ceil(W / STEP) + 2; Gh = Math.ceil(H / STEP) + 2;
  buildNoise(); allocField(); cacheOK = false;
}
let nightCur = -1, nightNow = 0;
const sstep = (a, b, x) => { const t = Math.min(Math.max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t); };
// ---------- 实时天气（Open-Meteo，只发送所选城市的经纬度）----------
const WX = { code: 0, cloud: 0, wind: 0, rise: 6.3, set: 18.1, off: null, at: 0, key: '', busy: false, ok: false };
function wxFetch() {
  if (!(SC.weather || SC.weatherData) || WX.busy) return;
  const key = (+P.lat).toFixed(2) + ',' + (+P.lon).toFixed(2), now = Date.now();
  if (key === WX.key && now - WX.at < 20 * 60 * 1000) return;
  WX.busy = true;
  fetch(`https://api.open-meteo.com/v1/forecast?latitude=${(+P.lat).toFixed(3)}&longitude=${(+P.lon).toFixed(3)}&current=weather_code,wind_speed_10m,cloud_cover&daily=sunrise,sunset&timezone=auto&forecast_days=1`)
    .then(r => r.json()).then(j => {
      const c = j.current.weather_code, wind = j.current.wind_speed_10m;
      let w = 1;                                                            // 晴
      if (c === 2 || c === 3) w = 2;                                        // 多云
      if (c === 45 || c === 48) w = 5;                                      // 雾
      if ((c >= 51 && c <= 67) || (c >= 80 && c <= 82) || c >= 95) w = 3;    // 雨（含雷雨）
      if ((c >= 71 && c <= 77) || c === 85 || c === 86) w = 4;              // 雪
      if ((w === 1 || w === 2) && wind > 30) w = 6;                         // 大风
      const hm = s => { const t = s.split('T')[1].split(':'); return +t[0] + t[1] / 60; };
      Object.assign(WX, { code: w, cloud: (j.current.cloud_cover || 0) / 100, wind, rise: hm(j.daily.sunrise[0]), set: hm(j.daily.sunset[0]), off: j.utc_offset_seconds, at: Date.now(), key, ok: true });
    }).catch(() => { WX.at = Date.now() - 15 * 60 * 1000; WX.key = key; })   // 失败：5 分钟后再试
    .finally(() => { WX.busy = false; });
}
// 城市当地时间（小时，0-24）：有实时数据就按城市时区算，否则用本机时间
function cityHour() {
  const d = new Date();
  if (WX.off != null) { const u = d.getUTCHours() + d.getUTCMinutes() / 60 + WX.off / 3600; return ((u % 24) + 24) % 24; }
  return d.getHours() + d.getMinutes() / 60;
}
// 当前生效的天气：0 无 / 1 晴 / 2 多云 / 3 雨 / 4 雪 / 5 雾 / 6 大风
function wxNow() {
  if (!(SC.weather || SC.weatherData)) return 0;
  if (P.wx === 7) return 0;
  if (P.wx === 0) return WX.ok ? WX.code : 1;
  return P.wx;
}
function goldNow() {                                                       // 日出日落前后的暖光 0..1
  if (!(SC.weather || SC.weatherData) || P.wx === 7) return 0;
  const h = cityHour(), b = (c, r) => Math.max(0, 1 - Math.abs(h - c) / r);
  return Math.max(b(WX.rise + 0.4, 1.1), b(WX.set - 0.3, 1.2));
}
function nightTarget() {
  if (P.night === 1) return 1;
  if (P.night !== 2) return 0;
  const h = cityHour();
  return Math.max(sstep(WX.set + 0.1, WX.set + 1.4, h), 1 - sstep(WX.rise - 1.2, WX.rise + 0.2, h));   // 按日出日落（没有数据时约 6:18 / 18:06）
}
const wxCur = { cloud: 0, rain: 0, snow: 0, fog: 0, wind: 0, gold: 0 };
function wxStep(dt) {
  const w = wxNow(), k = wxCur.init ? Math.min(1, dt * 0.25) : 1;        // 天气变化时慢慢过渡（约 10 秒）；刚打开时直接到位
  wxCur.init = true;
  const tg = { cloud: w === 2 ? 0.55 + 0.45 * WX.cloud : w === 3 ? 0.9 : w === 4 ? 0.7 : w === 5 ? 0.4 : w === 6 ? 0.4 : 0,
    rain: w === 3 ? 1 : 0, snow: w === 4 ? 1 : 0, fog: w === 5 ? 1 : 0, wind: w === 6 ? 1 : w === 3 ? 0.4 : 0, gold: goldNow() };
  for (const key in tg) wxCur[key] += (tg[key] - wxCur[key]) * k;
}
const T0 = performance.now();
let lastT = 0, nextT = 0, paused = false, frameN = 0, lastDraw = 0;
const objBuf = new Float32Array(48 * 4);
function setUniforms({ U }, now, live) {
  gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, noiseTex);
  gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, ftex[fromI]);
  gl.activeTexture(gl.TEXTURE2); gl.bindTexture(gl.TEXTURE_2D, ftex[toI]);
  gl.uniform1i(U.uNoise, 0); gl.uniform1i(U.uFA, 1); gl.uniform1i(U.uFB, 2);
  if (live && U.uStatic) { gl.activeTexture(gl.TEXTURE3); gl.bindTexture(gl.TEXTURE_2D, sTex); gl.uniform1i(U.uStatic, 3); }
  gl.uniform2f(U.uRes, cv.width / cv._scale, cv.height / cv._scale);
  gl.uniform2f(U.uGrid, Gw, Gh);
  gl.uniform1f(U.uScale, cv._scale);
  gl.uniform1f(U.uSeed, (seed % 997) * 0.37);
  gl.uniform1f(U.uStep, STEP);
  gl.uniform1f(U.uMix, curMix);
  gl.uniform1f(U.uTime, (now - T0) / 1000);
  gl.uniform1f(U.uNight, nightNow);
  if (U.uWx) gl.uniform4f(U.uWx, wxCur.cloud, wxCur.rain, wxCur.snow, wxCur.fog);
  if (U.uWx2) gl.uniform2f(U.uWx2, wxCur.wind, wxCur.gold);
  if (U.uHaze) gl.uniform1f(U.uHaze, Math.max(0, Math.min(1, +P.shimmer || 0)));
  if (U.uCur) {
    gl.uniform4f(U.uCur, CUR.x, CUR.y, CUR.vx, CUR.vy);
    gl.uniform1f(U.uCurA, Math.min(1.5, CUR.k('push')));
    if (U.uCurL) gl.uniform1f(U.uCurL, Math.min(1.5, CUR.k('life')));
    const n = CUR.on('ripple') ? CUR.rips.length : 0, buf = new Float32Array(32), tn = performance.now() / 1000;
    for (let i = 0; i < n; i++) { const r = CUR.rips[i]; buf.set([r.x, r.y, tn - r.t, r.s], i * 4); }
    if (U.uRip) gl.uniform4fv(U.uRip, buf);
    if (U.uRipN) gl.uniform1i(U.uRipN, n);
  }
  gl.uniform4f(U.uSafe, SAFE.t, SAFE.r, SAFE.b, SAFE.l);
  if (U.uP) gl.uniform1fv(U.uP, (SC.uni || []).map(k => +P[k] || 0).concat([0, 0, 0, 0, 0, 0, 0, 0]).slice(0, 8));
  if (U.uObj) {
    const list = SC.objects || [];
    const n = Math.min(48, list.length);
    objBuf.fill(0);
    for (let i = 0; i < n; i++) objBuf.set(list[i], i * 4);
    gl.uniform4fv(U.uObj, objBuf);
    gl.uniform1i(U.uObjN, n);
  }
}
function draw(now) {
  const dt = Math.min(0.1, Math.max(0, (now - (lastDraw || now)) / 1000)); lastDraw = now;
  const t = nightTarget();
  nightNow = nightCur < 0 ? t : nightCur + (t - nightCur) * Math.min(1, dt * 1.2); nightCur = nightNow;
  ensureStatic();
  const morphing = curMix < 1;
  if (!cacheOK || morphing) {
    gl.bindFramebuffer(gl.FRAMEBUFFER, sFbo);
    gl.viewport(0, 0, sW, sH);
    gl.useProgram(PS.p); setUniforms(PS, now, false);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    cacheOK = !morphing;
  }
  gl.viewport(0, 0, cv.width, cv.height);
  gl.useProgram(PL.p); setUniforms(PL, now, true);
  gl.drawArrays(gl.TRIANGLES, 0, 3);
}
// ---------- 光标 ----------
// 壁纸窗口收不到鼠标事件：macOS 宿主每帧发 {t:'cursor', x, y}（物理像素）；浏览器预览里直接用 mousemove
const CUR = { x: -1e4, y: -1e4, vx: 0, vy: 0, act: 0, t: 0, seen: false, moved: 0, lastRip: 0, rips: [] };
function cursorIn(x, y) {
  const now = performance.now() / 1000;
  const off = x < -5000 || y < -5000, jump = Math.abs(x - CUR.x) + Math.abs(y - CUR.y) > 600;
  if (off) { CUR.x = CUR.y = -1e4; CUR.vx = CUR.vy = 0; CUR.seen = false; return; }   // 光标去了别的屏幕
  if (jump) { CUR.vx = CUR.vy = 0; CUR.x = x; CUR.y = y; CUR.t = now; CUR.seen = true; return; }   // 从别处跳回来：不当成猛甩
  if (CUR.seen && now - CUR.t < 0.5) {
    const dt = Math.max(1 / 120, now - CUR.t), k = 0.35;
    CUR.vx += ((x - CUR.x) / dt - CUR.vx) * k; CUR.vy += ((y - CUR.y) / dt - CUR.vy) * k;
  } else { CUR.vx = CUR.vy = 0; }
  if (Math.abs(x - CUR.x) + Math.abs(y - CUR.y) > 0.5) CUR.moved = now;
  CUR.x = x; CUR.y = y; CUR.t = now; CUR.seen = true;
  const sp = Math.hypot(CUR.vx, CUR.vy);
  // 按走过的距离出波纹（约每 70px 一个），不是按时间：慢慢划只留几圈，快甩也不会一下子堆满
  const lr = CUR.rips[CUR.rips.length - 1];
  if (CUR.on('ripple') && sp > 40 && now - CUR.lastRip > 0.06 && (!lr || Math.hypot(x - lr.x, y - lr.y) > 70)) {
    CUR.rips.push({ x, y, t: now, s: Math.min(1, (0.2 + sp / 1800) * CUR.amt()) }); CUR.lastRip = now;
    if (CUR.rips.length > 6) CUR.rips.shift();
  }
}
function cursorStep(dt) {
  const now = performance.now() / 1000;
  if (now - CUR.moved > 0.12) { const k = Math.min(1, dt * 6); CUR.vx -= CUR.vx * k; CUR.vy -= CUR.vy * k; }
  const target = CUR.seen && now - CUR.moved < 2.5 ? 1 : 0;
  CUR.act += (target - CUR.act) * Math.min(1, dt * (target ? 4 : 0.8));
  while (CUR.rips.length && now - CUR.rips[0].t > 3.2) CUR.rips.shift();
}
// 三个通道，各有开关：ripple 水波 / 拖尾，push 推开 / 吸引 / 弯折，life 生灵反应。主题在 JS 里用 SCAPE_CURSOR.k('life') 等取强度（0..1）
const CUR_KEY = { ripple: 'curRipple', push: 'curPush', life: 'curLife' };
CUR.on = ch => !!SC.cursor && P.cursor !== 0 && (!CUR_KEY[ch] || P[CUR_KEY[ch]] !== 0);
CUR.amt = () => Math.max(0, Math.min(2, P.curAmt == null ? 1 : +P.curAmt));   // 强度：同时放大反应幅度和反应速度
CUR.k = ch => CUR.on(ch) ? CUR.act * CUR.amt() : 0;
window.SCAPE_CURSOR = CUR;
if (!WALL) addEventListener('mousemove', e => cursorIn(e.clientX, e.clientY));
function frame(now) {
  requestAnimationFrame(frame);
  if (paused) { lastT = 0; nextT = 0; return; }
  // 30fps 稳定节拍：按固定的 33.3ms 网格出帧（允许 4ms 提前量），不随 rAF 时间戳的抖动忽快忽慢；落后太多就重新对齐
  if (nextT && now + 4 < nextT) return;
  nextT = nextT && now - nextT < 60 ? nextT + 1000 / 30 : now + 1000 / 30;
  const dt = lastT ? Math.min((now - lastT) / 1000, 0.1) : 0.03;
  lastT = now; frameN++;
  const e = Math.min(Math.max((now - morphT0) / morphDur, 0), 1);
  curMix = e < 0.5 ? 2 * e * e : 1 - Math.pow(-2 * e + 2, 2) / 2;
  if ((SC.weather || SC.weatherData) && frameN % 60 === 1) wxFetch();
  wxStep(dt);
  cursorStep(dt);
  if (SC.step) SC.step(dt, (now - T0) / 1000);
  draw(now);
}

/* ---------- 设置 / 消息 ---------- */
let iconsSeen = DEMO;
function reseed(v) { seed = v; buildNoise(); if (SC.onSeed) SC.onSeed(); if (iconsSeen) commit(true); }
function applySettings(v) {
  if (typeof v.seed === 'number' && v.seed !== seed) reseed(v.seed);
  let field = false, adaptiveChanged = false, any = false;
  for (const k in v) {
    if (k === 'seed' || !(k in DEFAULTS) || typeof v[k] !== typeof P[k] || P[k] === v[k]) continue;
    if (k === 'night' && ![0, 1, 2].includes(v[k])) continue;
    if (k === 'adaptive' && v[k] !== 0 && v[k] !== 1) continue;
    if ((k === 'lat' || k === 'lon') && !Number.isFinite(v[k])) continue;
    if (k === 'lat' || k === 'lon' || k === 'wx') WX.at = 0;
    P[k] = v[k]; any = true;
    if (k === 'adaptive') adaptiveChanged = true;
    if (k === 'sigma' || k === 'warp' || k === 'widgetLand' || (SC.fieldKeys || []).includes(k)) field = true;
  }
  if (!any) return;
  if (adaptiveChanged && FB) commit(); else if (field && FB) refresh();
  cacheOK = false;
  if (SC.onSettings) SC.onSettings();
}
function demoLayout() {
  icons = [];
  const rows = Math.max(1, Math.floor((H - TASKBAR - GRID_Y0) / CELL_H));
  const at = (c, r) => icons.push({ x: GRID_X0 + c * CELL_W, y: GRID_Y0 + r * CELL_H, w: 76, h: 92 });
  for (let r = 0; r < Math.min(rows, 7); r++) at(0, r);
  for (let r = 0; r < Math.min(rows, 4); r++) at(1, r);
  const cc = Math.floor((W - SAFE.r - GRID_X0) / CELL_W * 0.55), cr = Math.floor(rows * 0.45);
  at(cc, cr); at(cc + 1, cr); at(cc, cr + 1);
  widgets = [{ x: W - SAFE.r - 360, y: SAFE.t + 24, w: 330, h: 160 }];
  drawGhosts();
}
function startHosted() {
  commit(true);
  let first = true;
  const settlePaused = () => { if (!paused || !iconsSeen) return; curMix = 1; morphT0 = -1e9; draw(performance.now()); };
  const handle = m => {
    if (m.t === 'pause') {
      const next = PREVIEW ? false : !!m.v;
      if (next === paused) return;
      if (!next && curMix < 1) { const pr = curMix < 0.5 ? Math.sqrt(curMix / 2) : 1 - Math.sqrt((1 - curMix) / 2); morphT0 = performance.now() - pr * morphDur; }
      paused = next; if (paused) settlePaused();
      return;
    }
    if (m.t === 'settings') { applySettings(m.v || {}); if (paused) draw(performance.now()); return; }
    if (m.t === 'reset') { applySettings(Object.assign({}, DEFAULTS, m.v || {})); if (paused) draw(performance.now()); return; }
    if (m.t === 'cursor') { const kk = window.devicePixelRatio || 1; if (Number.isFinite(m.x) && Number.isFinite(m.y)) cursorIn(m.x / kk, m.y / kk); return; }
    if (m.t !== 'icons') return;
    const k = window.devicePixelRatio || 1;
    const rect = ([l, t, r, b]) => ({ x: l / k, y: t / k, w: (r - l) / k, h: (b - t) / k });
    const valid = a => Array.isArray(a) ? a.filter(q => Array.isArray(q) && q.length === 4 && q.every(Number.isFinite) && q[2] > q[0] && q[3] > q[1]) : [];
    icons = m.vis ? valid(m.r).map(rect) : [];
    widgets = valid(m.w).map(rect);
    if (PREVIEW) drawGhosts();
    iconsSeen = true;
    commit(first); first = false;
    settlePaused();
  };
  if (PREVIEW) {
    addEventListener('message', ev => { if (ev.source === parent) { try { handle(typeof ev.data === 'string' ? JSON.parse(ev.data) : ev.data); } catch {} } });
    parent.postMessage(JSON.stringify({ t: 'ready' }), '*');
    return;
  }
  const host = window.chrome && window.chrome.webview;
  if (!host) return;
  host.addEventListener('message', ev => { let m; try { m = JSON.parse(ev.data); } catch { return; } if (m && typeof m === 'object') handle(m); });
  host.postMessage('ready');
}
let resizeT = 0;
addEventListener('resize', () => {
  clearTimeout(resizeT);
  resizeT = setTimeout(() => { resize(); if (DEMO) demoLayout(); refresh(); if (SC.onResize) SC.onResize(); }, 100);
});

window.SCAPE_WX = WX; window.SCAPE_WXNOW = wxNow; window.SCAPE_CITYHOUR = cityHour;
window.__dbg = {
  P, get icons() { return icons; }, commit, refresh,
  bench() {
    const px = new Uint8Array(4), ts = [], tsS = [];
    for (let i = 0; i < 8; i++) { cacheOK = false; let a = performance.now(); draw(performance.now()); gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, px); tsS.push(performance.now() - a);
      a = performance.now(); draw(performance.now()); gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, px); ts.push(performance.now() - a); }
    ts.sort((a, b) => a - b); tsS.sort((a, b) => a - b);
    return { live: +ts[4].toFixed(2), withStatic: +tsS[4].toFixed(2), canvas: cv.width + 'x' + cv.height };
  },
  // 缩略图：按画布中间裁成 w×h，返回 dataURL（不含示例图标）
  thumb(w = 560, h = 298, type = 'image/webp', q = 0.86) {
    cacheOK = false; draw(performance.now());
    const c = document.createElement('canvas'); c.width = w; c.height = h;
    const sw = cv.width, sh = cv.height, k = Math.max(w / sw, h / sh);
    c.getContext('2d').drawImage(cv, (w - sw * k) / 2, (h - sh * k) / 2, sw * k, sh * k);
    return c.toDataURL(type, q);
  },
};

resize();
buildNoiseTex();
nightNow = nightCur = nightTarget();
if (SC.init) SC.init();
if (DEMO) { demoLayout(); commit(true); }
else startHosted();
requestAnimationFrame(frame);
