// Deskland · 城镇生成（自制，Ink Town 和 Rooftops 共用）：街区网格 → 每个街区上下两排房子，图标所在的地方空出广场
// 房子是略带斜视的俯视：上面是屋顶（屋脊一道线，一半亮一半暗），下面露出一截朝南的墙和窗
// 主题在这段代码前 #define 风格（INK_STYLE），并提供 roofCol / wallCol / 广场、街道颜色
window.CITY_GLSL = `
const vec2 BLOCK = vec2(176.0, 124.0);
const float STREET = 16.0;
// 河：一条弯弯的带子，横穿画面（只在离图标够远的地方）
float riverD(vec2 p) {
  float y = uRes.y * (0.55 + 0.25 * (hash2(vec2(uSeed, 3.0)) - 0.5)) + 90.0 * sin(p.x * 0.0042 + uSeed) + 60.0 * (N(vec2(p.x, 0.0), 1400.0).r - 0.5) * 2.0;
  return abs(p.y - y) - 24.0;
}
// 返回房子信息：info = (是不是房子, 局部 y 比例 0 顶 1 底, 墙的高度比例, 种子)；fp = 在房子里的局部坐标，sz = 房子大小
// kind：0 街道，1 房子，2 院子 / 空地，3 广场
float cityAt(vec2 p, out vec4 info, out vec2 fp, out vec2 sz) {
  info = vec4(0.0); fp = vec2(0.0); sz = vec2(1.0);
  vec2 bi = floor(p / BLOCK);
  vec2 l = p - bi * BLOCK - STREET * 0.5;
  vec2 bs = BLOCK - STREET;
  if (l.x < 0.0 || l.y < 0.0 || l.x > bs.x || l.y > bs.y) return 0.0;
  float row = l.y < bs.y * 0.5 ? 0.0 : 1.0;
  float ry = l.y - row * bs.y * 0.5, rh = bs.y * 0.5;
  // 沿 x 方向切出一块块地
  float x0 = 0.0, w = 0.0, k = 0.0;
  for (int i = 0; i < 9; i++) {
    w = 18.0 + 18.0 * hash2(bi * 7.0 + vec2(row * 31.0 + float(i), 2.0));
    if (x0 + w > bs.x - 12.0) w = bs.x - x0;
    if (l.x < x0 + w) break;
    x0 += w; k += 1.0;
    if (x0 >= bs.x) break;
  }
  vec2 lotC = bi * BLOCK + STREET * 0.5 + vec2(x0 + w * 0.5, row * rh + rh * 0.5);
  if (field(lotC) < 8.0) return 3.0;                                  // 图标旁边空出广场
#ifdef CITY_RIVER
  if (riverD(lotC) + 24.0 * (1.0 - ss(10.0, 70.0, field(lotC))) < rh * 0.5 + 6.0) return 2.0;  // 河边不盖房
#endif
  float seedH = hash2(bi * 13.0 + vec2(k, row * 5.0));
  if (seedH < 0.08) { info = vec4(0.0, 0.0, 0.0, seedH); fp = vec2(l.x - x0, ry); sz = vec2(w, rh); return 2.0; }
  // 房子在地块里缩进一点；后排的房子靠外侧街道
  float inset = 1.5;
  float depth = rh * (0.72 + 0.28 * hash2(vec2(seedH, 9.0)));
  float y0 = row < 0.5 ? 0.0 : rh - depth;
  vec2 q = vec2(l.x - x0 - inset, ry - y0 - inset);
  sz = vec2(w - 2.0 * inset, depth - 2.0 * inset);
  if (q.x < 0.0 || q.y < 0.0 || q.x > sz.x || q.y > sz.y) { fp = vec2(l.x - x0, ry); sz = vec2(w, rh); return 2.0; }
  fp = q;
  float wall = 0.26 + 0.12 * hash2(vec2(seedH, 4.0));
  info = vec4(1.0, q.y / sz.y, wall, seedH);
  return 1.0;
}
`;
