// Deskland · scape-life：会游、会追、会逃的小动物（自制，水族箱 / 深海 / 太空等主题共用）
// 用法：SCAPE.life = makeLife(species)；在 SCAPE.step 里调 life.step(dt, t)，SCAPE.objects = life.objects()
// species：{ type, n: () => 数量, speed, turn, size?, mode: 'day'|'night'|'any', avoid: 离图标场多远就拐弯(px),
//            predator?: [猎物 type…], flee?: true, sideView?: true（侧视：不让头朝正上正下）, wrap?: true（从一边出去另一边进来） }
// 输出给着色器：[x, y, 朝向, type + 可见度 * 0.99]，最多 32 个；主题用 floor(w) 区分种类、fract(w) 淡入淡出
window.makeLife = function (species) {
  const agents = [];
  const rnd = Math.random;
  const usable = () => ({ x0: SAFE.l + 20, x1: W - SAFE.r - 20, y0: SAFE.t + 20, y1: H - SAFE.b - 20 });
  function spawn(sp, edge) {
    const u = usable();
    let x = 0, y = 0;
    for (let k = 0; k < 60; k++) {
      x = edge ? (rnd() < 0.5 ? u.x0 - 60 : u.x1 + 60) : u.x0 + rnd() * (u.x1 - u.x0);
      y = u.y0 + (sp.band ? sp.band[0] + rnd() * (sp.band[1] - sp.band[0]) : rnd()) * (u.y1 - u.y0);
      if (!FB || curS(Math.min(Math.max(x, 0), W), y) > (sp.avoid || 40) + 20) break;
    }
    const a = sp.sideView ? (x < W / 2 ? 0 : Math.PI) + (rnd() - 0.5) * 0.5 : rnd() * 6.283;
    const night = typeof nightNow === 'number' ? nightNow : 0;
    const now = sp.mode === 'any' || (sp.mode === 'night' ? night > 0.5 : night <= 0.5);
    return { sp, x, y, a, v: sp.speed, vis: !edge && now ? 1 : 0, ph: rnd() * 100, tgt: null, boost: 0 };
  }
  function sync() {
    for (const sp of species) {
      const want = Math.round(sp.n());
      const mine = agents.filter(a => a.sp === sp);
      for (let i = want; i < mine.length; i++) mine[i].dead = true;
      for (let i = mine.filter(a => !a.dead).length; i < want; i++) {
        const g = spawn(sp, false);
        if (sp.flock) {                                   // 鱼群：分成几群，新来的鱼放到自己那群旁边
          g.grp = i % (sp.groups || 1);
          const mate = agents.find(a => a.sp === sp && a.grp === g.grp && !a.dead);
          if (mate) { g.x = mate.x + (rnd() - 0.5) * 50; g.y = mate.y + (rnd() - 0.5) * 30; g.a = mate.a + (rnd() - 0.5) * 0.3; g.vis = mate.vis; }
          g.spd = 0.85 + rnd() * 0.3;
        }
        g.idx = i;
        agents.push(g);
      }
    }
  }
  const angDiff = (a, b) => Math.atan2(Math.sin(b - a), Math.cos(b - a));
  function step(dt, t) {
    sync();
    const night = typeof nightNow === 'number' ? nightNow : 0;
    const u = usable();
    for (let i = agents.length - 1; i >= 0; i--) {
      const g = agents[i], sp = g.sp;
      // 昼夜交替不是一刀切：每只在黄昏 / 清晨里自己的时间点（夜晚值 0.25~0.75）出来或回去，淡入淡出约 2.5 秒
      if (g.thr === undefined) g.thr = 0.25 + 0.5 * rnd();
      const want = !g.dead && !g.lost && (sp.mode === 'any' || (sp.mode === 'night' ? night > g.thr : night <= g.thr));
      g.vis = Math.max(0, Math.min(1, g.vis + (want ? 0.4 : g.lost ? -2.5 : -0.4) * dt));
      if (g.dead && g.vis <= 0) { agents.splice(i, 1); continue; }
      // 图标挪过来、脚下长出陆地 / 石头：先在原地很快淡出，再到空地里悄悄出现（不会带着尾迹压在新地形上）
      if (g.lost && g.vis <= 0) {
        const keep = { grp: g.grp, spd: g.spd, idx: g.idx };
        Object.assign(g, spawn(sp, false), keep, { vis: 0, lost: false, tgt: null, panic: 0 });
        continue;
      }
      if (g.vis <= 0 && !want) continue;
      // 漫游
      let steer = (vnoise(t * 0.3 * (sp.wander || 1) + g.ph, g.ph, 7) - 0.5) * 2.2;
      let speed = sp.speed * (g.spd || 1);
      // 鱼群（boids）：对齐、聚拢、分开；每条鱼自己算，鱼群会自然地拉长、转弯、散开再聚拢
      if (sp.flock) {
        let ax = 0, ay = 0, cx = 0, cy = 0, sx = 0, sy = 0, n = 0;
        for (const o of agents) {
          if (o === g || o.sp !== sp || o.grp !== g.grp || o.vis <= 0) continue;
          const dx = o.x - g.x, dy = o.y - g.y, d = Math.hypot(dx, dy);
          if (d > (sp.flockR || 90)) continue;
          ax += Math.cos(o.a); ay += Math.sin(o.a); cx += dx; cy += dy; n++;
          const sep = sp.sepR || 16;
          if (d < sep) { sx -= dx / (d + 0.1) * (sep - d); sy -= dy / (d + 0.1) * (sep - d); }
        }
        if (n) {
          const vx = ax / n + cx / n * 0.007 + sx * 0.16, vy = ay / n + cy / n * 0.007 + sy * 0.16;
          steer = steer * 0.35 + angDiff(g.a, Math.atan2(vy, vx)) * 2.2;
          speed *= 1 + Math.max(-0.2, Math.min(0.35, (cx * Math.cos(g.a) + cy * Math.sin(g.a)) / n * 0.004));   // 落在后面就快一点
        }
      }
      // 跟随：跟在某种动物的第 idx 只后面一点（比如母鸭跟着公鸭）
      if (sp.follow != null) {
        const leaders = agents.filter(o => o.sp.type === sp.follow && !o.dead);
        const L = leaders.length ? leaders[g.idx % leaders.length] : null;
        if (L) {
          const tx = L.x - Math.cos(L.a) * 26 - Math.sin(L.a) * 12, ty = L.y - Math.sin(L.a) * 26 + Math.cos(L.a) * 12;
          const d = Math.hypot(tx - g.x, ty - g.y);
          steer = steer * 0.2 + angDiff(g.a, d > 6 ? Math.atan2(ty - g.y, tx - g.x) : L.a) * 2.5;
          speed = L.v * (d > 30 ? 1.6 : d > 8 ? 1.1 : 0.9);
          if (d > 400) { g.x = tx; g.y = ty; }
        }
      }
      // 掠食者：追最近的猎物；猎物：躲开掠食者
      if (sp.predator) {
        let best = null, bd = sp.sight || 320;
        for (const o of agents) if (o.vis > 0.5 && sp.predator.includes(o.sp.type)) { const d = Math.hypot(o.x - g.x, o.y - g.y); if (d < bd) { bd = d; best = o; } }
        if (best) { steer += angDiff(g.a, Math.atan2(best.y - g.y, best.x - g.x)) * 2.5; speed *= 1.6; }
      }
      if (sp.flee) {
        for (const o of agents) if (o.vis > 0.5 && o.sp.predator && o.sp.predator.includes(sp.type)) {
          const d = Math.hypot(o.x - g.x, o.y - g.y);
          if (d < 170) { steer += angDiff(g.a, Math.atan2(g.y - o.y, g.x - o.x)) * 3.5 * (1 - d / 170); speed *= 2.2; }
        }
      }
      // 避开图标（场）：看前方三个方向，往空的那边拐
      if (FB && sp.avoid) {
        const look = 40 + sp.speed;
        const s0 = curS(g.x + Math.cos(g.a) * look, g.y + Math.sin(g.a) * look);
        if (s0 < sp.avoid) {
          const sl = curS(g.x + Math.cos(g.a - 0.7) * look, g.y + Math.sin(g.a - 0.7) * look);
          const sr = curS(g.x + Math.cos(g.a + 0.7) * look, g.y + Math.sin(g.a + 0.7) * look);
          steer += (sr > sl ? 1 : -1) * 3;
        }
      }
      // 屏幕边
      if (!sp.wrap && (g.x < u.x0 || g.x > u.x1 || g.y < u.y0 || g.y > u.y1)) steer += angDiff(g.a, Math.atan2((u.y0 + u.y1) / 2 - g.y, (u.x0 + u.x1) / 2 - g.x)) * 2.5;
      if (sp.band) {
        const yb0 = u.y0 + sp.band[0] * (u.y1 - u.y0), yb1 = u.y0 + sp.band[1] * (u.y1 - u.y0);
        if (g.y < yb0) steer += angDiff(g.a, Math.PI / 2) * 1.2; else if (g.y > yb1) steer += angDiff(g.a, -Math.PI / 2) * 1.2;
      }
      g.a += Math.max(-1, Math.min(1, steer)) * (sp.turn || 1) * dt;
      if (sp.sideView) {                                     // 侧视：头尽量朝左右
        const fwd = Math.cos(g.a) >= 0 ? 0 : Math.PI;
        const d = angDiff(fwd, g.a);
        if (Math.abs(d) > 0.6) g.a = fwd + Math.sign(d) * 0.6;
      }
      g.v += (speed - g.v) * Math.min(1, dt * 2);
      g.x += Math.cos(g.a) * g.v * dt; g.y += Math.sin(g.a) * g.v * dt;
      if (sp.wrap) {
        if (g.x < u.x0 - 120) g.x = u.x1 + 100; else if (g.x > u.x1 + 120) g.x = u.x0 - 100;
        if (g.y < u.y0 - 120) g.y = u.y1 + 100; else if (g.y > u.y1 + 120) g.y = u.y0 - 100;
      }
      // 被困在图标场里（图标挪过来了）：标记为迷路，下一帧起快速淡出再换地方
      if (FB && sp.avoid && !g.lost && g.vis > 0 && curS(g.x, g.y) < (sp.lostAt ?? 0)) g.lost = true;
    }
  }
  function objects() {
    const out = [];
    for (const g of agents) if (g.vis > 0.01 && out.length < 48) out.push([g.x, g.y, g.a, g.sp.type + Math.min(g.vis, 1) * 0.99]);
    return out;
  }
  return { agents, step, objects, reset() { agents.length = 0; } };
};
