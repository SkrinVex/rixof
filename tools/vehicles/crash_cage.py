#!/usr/bin/env python3
"""Crash structure for cars built on the common Rixof skeleton (nodes 0-47 rails, sills, belts, roof).

    python3 tools/vehicles/crash_cage.py car.truck --hood hood.rormesh --trunk trunk.rormesh [-o out.truck]

What it does, all of it derived from the car itself (node names, meshes, mass):
  * puts crush rows between the nose and the front axle and between the rear axle and the tail, and contact nodes in
    the middle of both faces, so a pole cannot pass between the nodes;
  * makes the nose soft, the bay behind it stiffer and leaves the cabin alone. The strength comes from the mass and
    from how hard the car should slow down (--front, --rear, in g);
  * gives the doors a soft skin between the sill and the belt line. Doors that open get it inside their own frame, and
    the sides get collision triangles, so that another car hits the metal instead of driving into the cabin;
  * lays the hood and the boot lid as a 3 x 3 grid on their real surface, hinged and latched, soft enough to buckle;
  * with --shell closes the skin all round with contact triangles of some 40 cm: nose, hood, wings, glass, roof, lid, tail and
    the doors down to the sill. Through the gaps of a coarse skin the corners of another car got in and hooked there;
  * with --front-bumper and --rear-bumper gives each bumper a skin of its own, 19 nodes on its real outside in three rows (upper edge,
    middle, lower lip), sets the end of the frame back behind it and takes the skin of the sills down to their lower edge;
  * binds the meshes to these nodes and switches on the smooth body.
Start from the original file: it refuses its own output."""
import argparse, math, re, struct

MARK = ";crash_cage"
BEGIN, END = MARK + " begin", MARK + " end"


def load_mesh(path):
    d = open(path, "rb").read()
    assert d[:4] == b"RORM", path + ": a plain .rormesh is needed"
    ver, = struct.unpack_from("<I", d, 4)
    o, n = (12, struct.unpack_from("<I", d, 8)[0]) if ver == 3 else (8, 1)
    stride, V, T = (40 if ver == 2 else 32), [], []
    for _ in range(n):
        m, = struct.unpack_from("<I", d, o); o += 4 + m
        vc, ic = struct.unpack_from("<II", d, o); o += 8
        base = len(V)
        V += [struct.unpack_from("<3f", d, o + i * stride) for i in range(vc)]; o += vc * stride
        idx = struct.unpack_from("<%dI" % ic, d, o); o += 4 * ic
        T += [tuple(base + i for i in idx[k:k + 3]) for k in range(0, ic, 3)]
    return V, T


def top(mesh, x, z):
    """Height of the panel over a point, or of the nearest vertex when the point is off the panel."""
    V, T = mesh; best = None
    for t in T:
        a, b, c = (V[i] for i in t)
        d = (b[2] - c[2]) * (a[0] - c[0]) + (c[0] - b[0]) * (a[2] - c[2])
        if abs(d) < 1e-12: continue
        u = ((b[2] - c[2]) * (x - c[0]) + (c[0] - b[0]) * (z - c[2])) / d
        v = ((c[2] - a[2]) * (x - c[0]) + (a[0] - c[0]) * (z - c[2])) / d
        if min(u, v, 1 - u - v) < -1e-6: continue
        y = u * a[1] + v * b[1] + (1 - u - v) * c[1]
        best = y if best is None else max(best, y)
    return best if best is not None else min(V, key=lambda p: (p[0] - x) ** 2 + (p[2] - z) ** 2)[1]


def grid(mesh):
    """3 x 3 points on the panel, front to back, left to right, a little inside its edges."""
    V = mesh[0]
    x0, x1 = min(v[0] for v in V) + .02, max(v[0] for v in V) - .02
    zz = max(abs(v[2]) for v in V) * .88
    g = [(x, top(mesh, x, z), z) for x in (x0, (x0 + x1) / 2, x1) for z in (zz, 0, -zz)]
    for i in (1, 7):                    # a lip folded down in the middle would hook the node under the front of the car
        g[i] = (g[i][0], max(g[i][1], min(g[i - 1][1], g[i + 1][1])), g[i][2])
    return g


LOW = .165                              # a lip lower than this would drag on the road whenever the car dips


class Paint:
    """The visible outside of a car: how far it reaches in some direction."""
    def __init__(self, files, step=.018):
        seen = {}                       # one point per centimetre; the middle of the car above the sills is of no interest
        for V, T in map(load_mesh, files):
            for t in T:
                a, b, c = (V[i] for i in t)
                if max(abs(p[0]) for p in (a, b, c)) < 1.3 and min(p[1] for p in (a, b, c)) > .4: continue
                n = max(1, min(80, int(max(math.dist(a, b), math.dist(b, c), math.dist(a, c)) / step)))
                for i in range(n + 1):
                    for j in range(n + 1 - i):
                        u, v = i / n, j / n; w = 1 - u - v
                        q = (a[0] * w + b[0] * u + c[0] * v, a[1] * w + b[1] * u + c[1] * v, abs(a[2] * w + b[2] * u + c[2] * v))
                        seen[int(q[0] * 100), int(q[1] * 100), int(q[2] * 100)] = q
        self.Q = list(seen.values())

    def out(self, sg, y, z, w=.03):
        """The outermost x of the front (-1) or the rear (1) at a height, None where there is nothing."""
        x = max((sg * q[0] for q in self.Q if abs(q[1] - y) < w and abs(abs(q[2]) - abs(z)) < w and sg * q[0] > .8), default=None)
        return x if x is None else sg * x


def same_angle(old, new, far):
    """(corner, hinge, foot of the strut) of a lid, before and now. It used to open until the corner was `far` from the foot: how far is that now?"""
    def turned(q, h, t):
        x, y = q[0] - h[0], q[1] - h[1]; t = t if x > 0 else -t
        return h[0] + x * math.cos(t) - y * math.sin(t), h[1] + x * math.sin(t) + y * math.cos(t), q[2]
    t = next((k / 1000 for k in range(3000) if math.dist(old[2], turned(old[0], old[1], k / 1000)) >= far), None)
    return far if t is None else math.dist(new[2], turned(new[0], new[1], t))


def bumper_grid(part, whole, sg, wheel):
    """Four stations from the middle of a bumper round to its end at the wheel (C, M, K the corner, E), each with an upper, a middle and a lower
    point just inside the paint; (x, y, z) with z to the left. wheel: x of the axle, the grid ends where the wheel arch begins. part: the bumper itself, whole: the car, its lower edge may belong to the body."""
    Q = [(sg * x, y, abs(z)) for x, y, z in part.Q]; W = max(q[2] for q in Q)
    first = min(q[0] for q in Q); A = Q + [q for q in ((sg * x, y, z) for x, y, z in whole.Q) if q[0] > first]
    outer = lambda z: max((q[0] for q in Q if abs(q[2] - z) < .012), default=None)
    xe = max(min(q[0] for q in Q if q[2] > W - .10) + .04, sg * wheel + .39)
    m = (outer(.45 * W), .45 * W); e = (xe, max(q[2] for q in Q if abs(q[0] - xe) < .03))
    far = lambda p: abs((p[0] - m[0]) * (e[1] - m[1]) - (p[1] - m[1]) * (e[0] - m[0]))
    k = max(((outer(z), z) for z in (m[1] + (W - .01 - m[1]) * i / 59 for i in range(60)) if outer(z)), key=far); c = math.sqrt(.5)
    grid_ = {}
    for name, (ox, oz, dx, dz) in {"C": (0, 0, 1, 0), "M": (0, m[1], 1, 0), "K": (k[0] - c, k[1] - c, c, c), "E": (xe, 0, 0, 1)}.items():
        def profile(pts):
            p = [((x - ox) * dx + (z - oz) * dz, y) for x, y, z in pts if abs((x - ox) * dz - (z - oz) * dx) < .018]
            far_ = max(r_ for r_, _ in p); return far_, [q for q in p if q[0] > far_ - .12]
        rm, own = profile(Q); _, all_ = profile(A)
        hi, lo = max(y for _, y in own) - .01, max(min(y for _, y in all_) + .01, LOW)
        for lvl, y in (("t", hi), ("m", (hi + lo) / 2), ("b", lo)):
            r_ = max((q[0] for q in all_ if abs(q[1] - y) < .03), default=rm) - .012
            grid_[lvl + name] = (sg * (ox + r_ * dx), y, oz + r_ * dz)
    return grid_


def numbers(s):
    out = []
    for part in s.split(","):
        part = part.strip()
        if re.fullmatch(r"\d+", part): out.append(int(part))
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("truck"); ap.add_argument("--hood", required=True); ap.add_argument("--trunk", required=True, nargs="+", help="all meshes of the lid; a hatch has its glass here too")
    ap.add_argument("--mass", type=float, default=1200., help="mass of the car, kg")
    ap.add_argument("--front", type=float, default=30., help="how hard a full frontal crash slows the car, g")
    ap.add_argument("--rear", type=float, default=26.)
    ap.add_argument("--growth", type=float, default=3., help="how much stronger the bay in front of the axle is than the nose")
    ap.add_argument("--spine", type=float, default=0., help="share of --front carried straight from the nose to the axle: it goes on resisting when the nose has passed the row behind it, and the car stops smoothly instead of in one jerk")
    ap.add_argument("--tail-spine", type=float, default=0., help="the same for --rear, from the tail to the rear axle")
    ap.add_argument("--row", type=float, default=.45, help="where the row between the nose (0) and the front axle (1) is: nearer to the nose on a car with a long one, or it folds up instead of giving way")
    ap.add_argument("--bumper", type=float, default=0., help="kN that tear a bumper off; its mounts then hold on to the nose and the tail too. 0 - leave the mounts alone")
    ap.add_argument("--frame", help="regex: meshes that stay on the frame when the nose is pushed in (the floor, the wheel arches)")
    ap.add_argument("--side", type=float, default=.4, help="how hard a door resists being pushed in")
    ap.add_argument("--door-height", type=float, default=.85, help="where a door gives way: 0 - the sill, 1 - the belt line")
    ap.add_argument("--hood-yield", type=float, default=.55, help="how hard the hood is to bend, in weights of the car")
    ap.add_argument("--hood-hinge", choices=("front", "rear"), default="rear")
    ap.add_argument("--lid-mount", type=float, default=95, help="force in kN that tears the boot lid off its hinges")
    ap.add_argument("--lid-hinge", choices=("deck", "roof"), default="deck", help="roof: a hatchback")
    ap.add_argument("--shell", action="store_true", help="close the whole skin with contact triangles, or two crushed cars hook into each other")
    ap.add_argument("--front-bumper", nargs="+", default=[], help="all outer meshes of the front bumper; it gets a contact skin of its own then")
    ap.add_argument("--rear-bumper", nargs="+", default=[])
    ap.add_argument("--body", nargs="+", default=[], help="the outer meshes of the rest of the car, with --front-bumper: frame and sills follow them")
    ap.add_argument("--bumper-weight", type=float, default=1.6, help="kg of one node of a bumper")
    ap.add_argument("--crush-weight", type=float, default=3.5, help="kg of one node of the rows that crumple; a light car cannot spare as much")
    ap.add_argument("--balance", action="store_true", help="keep the centre of mass where it was, front to back")
    ap.add_argument("--wrinkle", type=float, default=1.)
    ap.add_argument("-o", "--out")
    a = ap.parse_args()
    text = open(a.truck, encoding="utf-8").read()
    assert BEGIN not in text, "already has a crash structure: start from the original file"
    lines = text.split("\n")

    # --- the skeleton, by the names in the comments ---
    names, pos = {}, {}
    sec = None
    for ln in lines:
        s = ln.split(";")[0].strip()
        if re.fullmatch(r"[a-z_0-9]+", s): sec = s
        m = re.match(r"(\d+)\s*,\s*([-\d.]+)\s*,\s*([-\d.]+)\s*,\s*([-\d.]+)", s)
        if sec == "nodes" and m:
            i = int(m[1]); pos[i] = tuple(float(m[k]) for k in (2, 3, 4))
            c = re.match(r"\s*(\w+)", ln.split(";", 1)[1]) if ";" in ln else None
            if c: names[c[1]] = i
    N = names.__getitem__
    hood = [N(k) for k in ("hood_fL", "hood_fC", "hood_fR", "hood_mL", "hood_mC", "hood_mR", "hood_hL", "hood_hC", "hood_hR")]
    apex = [N("hood_st_f"), N("hood_st_r")]
    lid4 = {k: N("trunk_" + k) for k in ("hL", "hR", "rL", "rR", "st")}
    overlay = {i for k, i in names.items() if re.fullmatch(r"(Hood|Trunk)_\d", k)}      # an older, boxy hood and lid
    raw = dict(pos); shapes = {}
    if a.front_bumper:
        whole = Paint(a.front_bumper + a.rear_bumper + a.body); lid_paint = Paint(a.trunk)
        for pre, files, sg in (("f", a.front_bumper, -1), ("r", a.rear_bumper, 1)): shapes[pre] = bumper_grid(Paint(files), whole, sg, pos[2 if pre == "f" else 10][0])
    def behind(pre, p, gap=.035):      # 15 cm behind the bumper two S86 hooked head on in 16 crashes of 36, at 7 cm in 14, at 3 cm in 8
        """Where a node at the end of the frame belongs: behind the bumper, or where there is none just inside the paint."""
        if pre not in shapes: return p
        sg, g = (-1 if pre == "f" else 1), shapes[pre]; x, y, z = p; st = sorted((g["m" + c][2], c) for c in "CMKE")
        n = next((i for i in range(1, 4) if st[i][0] >= abs(z)), 3); (z0, c0), (z1, c1) = st[n - 1], st[n]; t = min(max((abs(z) - z0) / (z1 - z0), 0), 1)
        at = lambda l, k: g[l + c0][k] + (g[l + c1][k] - g[l + c0][k]) * t
        yb, ym, yt = at("b", 1), at("m", 1), at("t", 1)
        if yb - .06 < y < yt + .05:
            u = min(max((y - yb) / max(yt - yb, .01), 0), 1); q = (at("b", 0), at("m", 0), at("t", 0))
            x1 = q[0] + (q[1] - q[0]) * 2 * u if u < .5 else q[1] + (q[2] - q[1]) * (2 * u - 1)
            return (sg * (sg * x1 - gap), y, z)
        edge = whole.out(sg, y, z); flap = lid_paint.out(1, y, z) if sg > 0 else None
        if flap: edge = flap - .06      # the lid moves, the frame must not touch it
        return p if edge is None else (sg * min(sg * x, sg * edge - .015), y, z)
    for pre, ends in (("f", (0, 1, 20, 21, 34)), ("r", (12, 13, 32, 33, 38))):
        for i in ends: pos[i] = behind(pre, pos[i])
    old_panel = set(hood) | set(apex) | set(lid4.values()) | overlay
    free = sorted(overlay)
    top_node = max(pos)
    following = [i for i in sorted(pos) if overlay and i > max(overlay)]                 # e.g. a tow hitch behind them

    flat = [set(map(int, re.findall(r"\d+", ln.split(";")[0])[:3])) for ln in text.split("\ncab\n", 1)[1].split("\ncontacters")[0].split("\n")]
    hinged = "door_L_mid" in names and not any(t and t <= {14, 16, 24, 26} for t in flat)    # doors with nodes of their own

    new, order = {}, []
    def add(name, p, opt="l %g" % a.crush_weight):
        order.append(name); new[name] = [p, opt]

    # --- crush rows ---
    F, A, R, T = 0, 2, 10, 12           # left rail nodes: nose, front axle, rear axle, tail
    def lerp(p, q, t): return tuple(u + (v - u) * t for u, v in zip(p, q))
    Lr = lambda i, t, j: lerp(pos[i], pos[j], t)
    for s, k in ((1, "L"), (-1, "R")):
        off = 0 if s > 0 else 1
        add("cf1_rail" + k, Lr(F + off, a.row, A + off)); add("cf1_belt" + k, Lr(20 + off, a.row, 22 + off))
        for r, t in ((1, .35), (2, .68)):
            add(f"cr{r}_rail{k}", Lr(R + off, t, T + off)); add(f"cr{r}_belt{k}", Lr(30 + off, t, 32 + off))
    for s, k in ((1, "L"), (-1, "R")):                  # the lower corners of the wings, or they end up on the wheels
        add("cf1_skirt" + k, (min(new["cf1_belt" + k][0][0], pos[A][0] - .36), .42, .84 * s))
        add("cr1_skirt" + k, (max(new["cr1_belt" + k][0][0], pos[R][0] + .36), .42, .84 * s))
    x0, x1 = pos[F][0] - .01, pos[T][0] + .01
    if a.shell: x0, x1 = pos[F][0] + .045, pos[T][0] - .045       # the bumper must not lie on the skin behind it, contact starts at 2 cm
    add("cf1_mid", (Lr(34, a.row, 35)[0], .5, 0.)); add("cr1_mid", (Lr(37, .35, 38)[0], .34, 0.)); add("cr2_mid", (Lr(37, .68, 38)[0], .34, 0.))
    for k, z in (("L", .2), ("C", 0.), ("R", -.2)):
        add("face_f" + k, behind("f", (x0, .47, z)), "l %g" % min(2, a.crush_weight) if shapes else "l 3.5"); add("face_r" + k, behind("r", (x1, .47, z)), "l %g" % min(2, a.crush_weight) if shapes else "l 3.5")
    if a.bumper:                        # without a node in the middle a pole cannot dent a bumper
        for k, pre in (("f", "fb"), ("r", "rb")):
            q = [pos[N(pre + "_CL")], pos[N(pre + "_CR")]]; add("bump_" + k, tuple((u + v) / 2 for u, v in zip(*q)), "cl 2.5" if a.shell else "cl 3.5")
    grids = {}                          # a bumper: name in the grid -> node; the seven it had find new places
    for pre, g in shapes.items():
        side = lambda c, k: (*g[c][:2], g[c][2] * (1 if k == "L" else -1))
        had = {"bEL": N(pre + "b_L"), "bER": N(pre + "b_R"), "mML": N(pre + "b_CL"), "mMR": N(pre + "b_CR"), "tML": N(pre + "b_topL"), "tMR": N(pre + "b_topR")}
        for k, i in had.items(): pos[i] = side(k[:2], k[2])
        new["bump_" + pre] = [g["mC"], "l %g" % a.bumper_weight]; grids[pre] = {**had, "mC": "bump_" + pre}
        for k in ("tEL", "tKL", "tC", "tKR", "tER", "mKL", "mKR", "bKL", "bML", "bC", "bMR", "bKR"):
            add("grid_%s_%s" % (pre, k), g["%sC" % k[0]] if k[1] == "C" else side(k[:2], k[2]), "l %g" % a.bumper_weight); grids[pre][k] = "grid_%s_%s" % (pre, k)
    # the door skins: one node in the middle of every side panel (sill, next sill, next belt, belt)
    sides, doors = {}, {}
    for s_, k in ((0, "L"), (1, "R")) if not hinged else ():
        for n, (p, q) in enumerate(((14, 16), (16, 18))):
            quad = [p + s_, q + s_, q + 10 + s_, p + 10 + s_]
            low, high = (tuple((pos[i][c] + pos[j][c]) / 2 for c in range(3)) for i, j in (quad[:2], quad[2:]))
            add(f"door{n + 1}_{k}", lerp(low, high, a.door_height))
            sides[f"door{n + 1}_{k}"] = quad
    for s_, k in ((0, "L"), (1, "R")) if hinged else ():
        d = {n: N(f"door_{k}_{n}") for n in ("hb", "ht", "lb", "lt", "st", "mid")}
        z = lambda i: pos[i][2]
        belt_y = (pos[24 + s_][1] + pos[26 + s_][1]) / 2
        yy = pos[d["hb"]][1] + (belt_y - pos[d["hb"]][1]) * a.door_height
        xf, xr = pos[d["hb"]][0], pos[d["lb"]][0]
        for n, x in (("bf", xf), ("br", xr)): add(f"dr{k}_{n}", (x, belt_y, z(24 + s_)), "l 3.5")      # a lighter door bounces off its stop and falls shut
        for n, t in (("mf", .25), ("mr", .75)): add(f"dr{k}_{n}", (xf + (xr - xf) * t, yy, z(d["mid"])), "l 3.5")
        pos_mid = ((xf + xr) / 2, yy, z(d["mid"]))
        for n, y in (("sb", pos[16 + s_][1]), ("st", belt_y)): add(f"pillar{k}_{n}", (xr + .02, y, z(26 + s_)))
        doors[k] = (d, pos_mid, s_)
    if a.shell:
        for s_, k in ((0, "L"), (1, "R")):
            z = pos[14 + s_][2]; sg = 1 if s_ == 0 else -1
            # the lower corners of both ends
            add("cf0_skirt" + k, behind("f", (raw[F][0] + .05, .44, .72 * sg)), "l 2" if shapes else "l 2.5"); add("cr2_skirt" + k, behind("r", (raw[T][0] - .10, .46, .76 * sg)), "l 2" if shapes else "l 2.5")
            if shapes:                  # the lower edge of the sill, from one wheel arch to the other
                for n, x in enumerate((pos[A][0] + .37, pos[16 + s_][0], pos[R][0] - .37)):
                    q = [v for v in whole.Q if abs(v[0] - x) < .08 and abs(z) - .16 < abs(v[2]) and v[1] < .4]
                    y = max(min((v[1] for v in q), default=.2) + .01, LOW); w = max((abs(v[2]) for v in q if v[1] < y + .05), default=abs(z))
                    add(f"low{k}_{n}", (x, y, sg * (w - .015)), "l 2")
            for n, i in enumerate((14, 16, 18)): add(f"rock{k}_{n}", (pos[i + s_][0], pos[i + s_][1] + .13, z * .985), "l 2.5")
            if k in doors:
                d, mid, _ = doors[k]; y = pos[d["hb"]][1] + .22
                xf, xr = pos[d["hb"]][0], pos[d["lb"]][0]
                for n, t in (("lf", .25), ("lm", .5), ("lr", .75)): add(f"dr{k}_{n}", (xf + (xr - xf) * t, y, lerp(pos[d["hb"]], mid, .4)[2]), "l 2.5")
    if shapes:                          # the corners of the tail between bumper and belt line, where the lamps are
        g = shapes["r"]; y = (g["tK"][1] + pos[32][1]) / 2; z = (g["tM"][2] + g["tK"][2]) / 2; flap = lid_paint.out(1, y, z)
        x = min(whole.out(1, y, z) or 9., flap - .05 if flap else 9., (g["tM"][0] + g["tK"][0]) / 2 - .04) - .015      # a lamp may leave a hole in the paint
        for k, sg in (("L", 1), ("R", -1)): add("tail" + k, (x, y, z * sg), "l 2")
    hg = grid(load_mesh(a.hood))
    i = 1 if a.hood_hinge == "front" else 7            # hinges off one line would bend the hood whenever it opens
    hg[i] = (hg[i][0], (hg[i - 1][1] + hg[i + 1][1]) / 2, hg[i][2])
    lid_mesh = ([], [])
    for f in a.trunk:
        V, T = load_mesh(f); base = len(lid_mesh[0])
        lid_mesh[0].extend(V); lid_mesh[1].extend(tuple(i + base for i in t) for t in T)
    tg = grid(lid_mesh)
    lips = []                           # the lid reaches down to the bumper: without that face it was a roof other cars got under
    for k, i in (("L", 6), ("C", 7), ("R", 8)) if shapes else ():
        q = [v for v in lid_paint.Q if abs(v[2] - abs(tg[i][2])) < .03 and v[0] > 1.3]; xm = max(v[0] for v in q); at = lambda y: max(v[0] for v in q if abs(v[1] - y) < .03) - .012
        hi, lo = max(v[1] for v in q if v[0] > xm - .06) - .01, min(v[1] for v in q if v[0] > xm - .12) + .012
        tg[i] = (at(hi), hi, tg[i][2])
        if lo < hi - .07: lips.append(("lid_lip" + k, (at(lo), lo, tg[i][2])))
    if len(lips) < 3: lips = []
    if a.lid_hinge == "roof":           # a curved roof: hinges off one line would strain the lid whenever it turns
        tg[1] = (tg[1][0], (tg[0][1] + tg[2][1]) / 2, tg[1][2])
    nose = {}
    for k, z in (("L", .62), ("C", 0.), ("R", -.62)):
        add("nose_" + k, behind("f", (hg[0][0], hg[1][1] - (.09 if shapes else .06), z), .05))
    if shapes: pos[34] = (pos[34][0], min(pos[34][1], hg[1][1] - .035), 0.)      # it came to lie under the edge of the hood
    lid = {"fL": lid4["hL"], "fR": lid4["hR"], "rL": lid4["rL"], "rR": lid4["rR"]}
    for k, g in (("fC", 1), ("mL", 3), ("mC", 4), ("mR", 5), ("rC", 7)): add("lid_" + k, tg[g], "l 3.5" if shapes and k == "rC" else "cl 3.5")
    for k, p in lips: add(k, p, "l 1.8")
    add("lid_brace", (tg[4][0], tg[4][1] - .16, 0.), "cl 3.5")

    ids = {}
    pool = free + list(range(top_node + 1 + (len(following) and 0), top_node + 200))
    renum = {}
    if following:                       # keep the numbers without holes: the extra nodes go behind ours
        pool = free + list(range(min(following), min(following) + 200))
        renum = {i: (min(following) + len(order) - len(free)) + n for n, i in enumerate(following)}
    for n, k in enumerate(order): ids[k] = pool[n]
    P = dict(pos)
    for k in order: P[ids[k]] = new[k][0]
    I = ids.__getitem__
    for d, p, _ in doors.values(): P[d["mid"]] = p
    for i, g in zip(hood, hg): P[i] = g
    hx = [hg[0][0], hg[3][0], hg[6][0]]
    # One brace above and one below the middle: a flat panel with braces on one side only snaps through.
    P[apex[0]] = (hx[1], hg[4][1] + .16, 0.); P[apex[1]] = (hx[1], hg[4][1] - .16, 0.)
    for k, g in (("hL", 0), ("hR", 2), ("rL", 6), ("rR", 8)): P[lid4[k]] = tg[g]
    P[lid4["st"]] = (tg[4][0], tg[4][1] + .16, 0.)
    lidg = [lid["fL"], I("lid_fC"), lid["fR"], I("lid_mL"), I("lid_mC"), I("lid_mR"), lid["rL"], I("lid_rC"), lid["rR"]]
    lips = [I(k) for k, _ in lips]

    # --- the car must not get heavier: the frame gives up what the new nodes weigh, each end its own share ---
    weight, donors = {}, []
    for ln in lines:
        m = re.match(r"(\d+)\s*,[^;]*?,\s*c?l\s+([\d.]+)\s*;\s*(rail_|sill_|sub_|usub_)", ln)
        if m and int(m[1]) not in weight and float(m[2]) > 5: weight[int(m[1])] = float(m[2]); donors.append(int(m[1]))
    give = dict.fromkeys(donors, 0.)
    extra = {k: float(new[k][1].split()[1]) for k in order}
    for i in overlay: extra[i] = -3.58
    of_bumper = {i for g in grids.values() for i in g.values() if isinstance(i, int)}
    for ln in lines:
        m = re.match(r"(\d+)\s*,[^;]*?,\s*c?l\s+([\d.]+)", ln)
        if m and int(m[1]) in of_bumper: extra[int(m[1])] = a.bumper_weight - float(m[2])
    for k, kg in extra.items():
        x, z = (new[k][0] if k in new else pos[k])[0::2]
        share = {i: weight[i] * math.exp(-abs(pos[i][0] - x) / .5) * (1 if pos[i][2] * z >= -.01 else .05) for i in donors}
        for i in donors: give[i] += kg * share[i] / sum(share.values())
    lighter = {i: max(weight[i] - give[i], weight[i] * .4, 4.) for i in donors}
    left = sum(weight[i] - give[i] - lighter[i] for i in donors)
    room = {i: lighter[i] - max(weight[i] * .4, 4.) for i in donors}
    for i in donors: lighter[i] += left * room[i] / sum(room.values())

    if a.balance:                       # the weight goes back and forth along the frame until the centre of mass is where it was
        kg_of = {}
        for ln in lines:
            m = re.match(r"(\d+)\s*,[^;]*?,\s*c?l\s+([\d.]+)", ln)
            if m and int(m[1]) in pos: kg_of.setdefault(int(m[1]), float(m[2]))
        want = sum(kg * pos[i][0] for i, kg in kg_of.items()) - sum(kg * P[i][0] for i, kg in kg_of.items() if i not in lighter and i not in overlay) \
            - sum(extra[k] * new[k][0][0] for k in order)
        total = sum(lighter.values())
        def tilt(b):
            w = {i: lighter[i] * math.exp(b * P[i][0]) for i in donors}
            for _ in range(30):
                f = total / sum(w.values()); w = {i: max(w[i] * f, 4.) for i in donors}
            return w
        lo, hi = -3., 3.
        for _ in range(60):
            b = (lo + hi) / 2
            if sum(kg * P[i][0] for i, kg in tilt(b).items()) > want: hi = b
            else: lo = b
        lighter = tilt(b)

    # --- beams ---
    out = []
    dist = lambda i, j: math.dist(P[i], P[j])
    def defaults(yld, brk=25e6, k=1450000, d=520, plastic=.6):
        out.append("set_beam_defaults %d, %d, %d, %d, 0.02, tracks/beamblack, %.2f" % (k, d, yld, brk, plastic))
    have = set()
    def beams(pairs, opt="i"):
        for i, j in pairs:
            key = (min(i, j), max(i, j))
            if i == j or key in have: continue
            have.add(key); out.append(f"{i}, {j}, {opt}")

    def bays(rows, total, growth, tie):
        """rows of (rails, belts, middle); total N for the first bay, each next bay `growth` times stronger."""
        for b, (p, q) in enumerate(zip(rows, rows[1:])):
            f = total * growth ** b
            out.append(f"; bay {b + 1}: {f / 1000:.0f} kN")
            for grp, share in (("rails", .24), ("belts", .11)):
                defaults(f * share)
                beams(zip(p[grp], q[grp]))
            mid = [(i, j) for i in p["mid"] for j in q["mid"]]
            defaults(f * .12 / len(mid))
            beams(mid)
            ps, qs = (r["rails"] + r["belts"] + r["mid"] for r in (p, q))
            cross = [(i, j) for i in ps for j in qs if dist(i, j) < 1.05 and (min(i, j), max(i, j)) not in have]
            defaults(f * .30 / len(cross), plastic=.75)
            beams(cross)
        out.append("; the rows themselves")
        for n, r in enumerate(rows[:-1]):
            defaults(tie * (1 if n else .7), plastic=.75)
            rs = r["rails"] + r["belts"] + r["mid"]
            beams((i, j) for i in rs for j in rs if i < j and dist(i, j) < 1.6)

    W = a.mass * 9.81
    # 92 and 93 are the anti-roll bars: they move with the wheels, nothing here may hold on to them.
    front = [dict(rails=[0, 1], belts=[20, 21], mid=[34, I("nose_L"), I("nose_C"), I("nose_R")] + [I("face_f" + k) for k in "LCR"]),
             dict(rails=[I("cf1_railL"), I("cf1_railR")], belts=[I("cf1_beltL"), I("cf1_beltR")], mid=[I("cf1_mid")]),
             dict(rails=[2, 3], belts=[22, 23], mid=[35, 50, 55])]
    rear = [dict(rails=[12, 13], belts=[32, 33], mid=[38] + [I("face_r" + k) for k in "LCR"]),
            dict(rails=[I("cr2_railL"), I("cr2_railR")], belts=[I("cr2_beltL"), I("cr2_beltR")], mid=[I("cr2_mid")]),
            dict(rails=[I("cr1_railL"), I("cr1_railR")], belts=[I("cr1_beltL"), I("cr1_beltR")], mid=[I("cr1_mid")]),
            dict(rails=[10, 11], belts=[30, 31], mid=[37, 60, 65])]
    out += ["beams", "set_beam_defaults_scale 1, 1, 1, 1", "detacher_group 0", "; --- nose ---"]
    bays(front, W * a.front, a.growth, W * .9)
    if a.spine:
        out.append("; from the nose straight to the axle")
        for grp, share in (((0, 2), .28), ((1, 3), .28), ((20, 22), .16), ((21, 23), .16), ((34, 35), .12)):
            defaults(W * a.front * a.spine * share); beams([grp])
    out.append("; --- tail ---")
    bays(rear, W * a.rear, 1.35, W * .8)
    if a.tail_spine:
        out.append("; from the tail straight to the axle")
        for grp, share in (((12, 10), .28), ((13, 11), .28), ((32, 30), .16), ((33, 31), .16), ((38, 37), .12)):
            defaults(W * a.rear * a.tail_spine * share); beams([grp])

    out.append("; the lower corners of the wings")
    defaults(W * .6, k=700000, d=300, plastic=.7)
    for k, o in (("L", 0), ("R", 1)):
        beams([(I("cf1_skirt" + k), i) for i in (I("cf1_belt" + k), I("cf1_rail" + k), 20 + o, 0 + o, 22 + o, (48, 53)[o])])
        beams([(I("cr1_skirt" + k), i) for i in (I("cr1_belt" + k), I("cr1_rail" + k), I("cr2_belt" + k), I("cr2_rail" + k), 30 + o, (59, 64)[o])])
    out.append("; the nose and the tail are pushed in, they do not sag onto the road")
    defaults(W * 4, plastic=.1)
    beams([(I("cf1_railL"), 51), (I("cf1_railR"), 56), (I("cf1_railL"), 50), (I("cf1_railR"), 55),
           (I("cr1_railL"), 62), (I("cr1_railR"), 67), (I("cr1_railL"), 60), (I("cr1_railR"), 65)])

    if grids:
        ROW = {"t": ("EL", "KL", "ML", "C", "MR", "KR", "ER"), "m": ("KL", "ML", "C", "MR", "KR"), "b": ("EL", "KL", "ML", "C", "MR", "KR", "ER")}
        for g, pre in ((1, "f"), (2, "r")):
            G = {k: i if isinstance(i, int) else I(i) for k, i in grids[pre].items()}; grids[pre] = G
            out.append("; --- %s bumper: a skin of its own ---" % ("front" if g == 1 else "rear"))
            out.append("detacher_group 0"); defaults(W * .35, k=450000, d=150, plastic=.8)
            for l, r_ in ROW.items(): beams([(G[l + r_[n]], G[l + r_[n + s]]) for s in (1, 2) for n in range(len(r_) - s)])
            for n, c in enumerate(ROW["t"]):
                beams([(G["t" + c], G["b" + c])] + ([(G["t" + c], G["m" + c]), (G["m" + c], G["b" + c])] if "m" + c in G else []))
                for c2 in ROW["t"][n + 1:n + 2]: beams([(G[p + c], G[q + c2]) for p, q in ("tm", "mt", "bm", "mb", "tb", "bt") if p + c in G and q + c2 in G])
            beams([(G[l + c + "L"], G[l + c + "R"]) for l in "tb" for c in "MKE"] + [(G[l + "E" + p], G[l + "K" + q]) for l in "tb" for p, q in ("LR", "RL")])
            # what carries it: every node on the four nearest of the metal behind
            out.append("detacher_group %d" % g); defaults(W * .3, max(a.bumper, 1) * 1000, k=450000, d=150, plastic=.8)
            hold = [0, 1, 20, 21, 34, 22, 23, 2, 3] + [I(k) for k in ("face_fL", "face_fC", "face_fR", "nose_L", "nose_C", "nose_R", "cf0_skirtL", "cf0_skirtR", "cf1_railL", "cf1_railR", "cf1_beltL", "cf1_beltR", "cf1_skirtL", "cf1_skirtR", "cf1_mid")] if g == 1 else \
                [12, 13, 32, 33, 38, 30, 31, 10, 11] + [I(k) for k in ("face_rL", "face_rC", "face_rR", "cr2_skirtL", "cr2_skirtR", "cr2_railL", "cr2_railR", "cr2_beltL", "cr2_beltR", "cr1_skirtL", "cr1_skirtR", "cr1_beltL", "cr1_beltR", "cr1_railL", "cr1_railR", "cr2_mid", "tailL", "tailR")]
            for i in G.values():
                cand = sorted((j for j in hold if dist(i, j) > .06 and P[i][2] * P[j][2] > -.02), key=lambda j: dist(i, j))
                picked = cand[:5]
                if abs(P[i][2]) < 1e-3 and len(cand) > 5 and abs(dist(i, cand[4]) - dist(i, cand[5])) < 1e-2:
                    picked = cand[:6]
                beams([(i, j) for j in picked])
        out.append("detacher_group 0")
    if a.bumper and not grids:
        out.append("; the bumpers go along with the metal behind them")
        for g, pre, mid in ((1, "fb", "f"), (2, "rb", "r")):
            out.append("detacher_group 0"); defaults(W * .5, k=700000, d=300, plastic=.8)
            beams([(I("bump_" + mid), N(f"{pre}_{c}")) for c in ("CL", "CR", "topL", "topR", "L", "R")])
            out.append("detacher_group %d" % g); defaults(W * .9, a.bumper * 1000, k=700000, d=300, plastic=.8)
            beams([(I("bump_" + mid), I(f"face_{mid}{k}")) for k in "LCR"])
            for k, c in (("L", "CL"), ("R", "CR")):
                beams([(N(f"{pre}_{c}"), I(f"face_{mid}{k}")), (N(f"{pre}_{c}"), I(f"face_{mid}C")), (N(f"{pre}_{k}"), I(("cf1_skirt", "cr1_skirt")[g - 1] + k)),
                       (N(f"{pre}_{k}"), I(("cf1_rail", "cr1_rail")[g - 1] + k)), (N(f"{pre}_top{k}"), I(f"face_{mid}{k}"))])
                if g == 1: beams([(N(f"fb_top{k}"), I("nose_" + k)), (N(f"fb_top{k}"), I("cf1_belt" + k)), (N(f"fb_{c}"), I("nose_" + k))])
                else: beams([(N(f"rb_top{k}"), I("cr2_belt" + k)), (N(f"rb_top{k}"), I("cr2_rail" + k))])
        out.append("detacher_group 0")
    out.append("; --- doors ---")
    for k, (d, _, s_) in doors.items():
        bf, br, mf, mr = (I(f"dr{k}_{n}") for n in ("bf", "br", "mf", "mr"))
        defaults(W * 1.6, k=1200000, d=420, plastic=.8)
        beams([(bf, d["hb"]), (br, d["lb"]), (bf, br), (bf, d["lb"]), (br, d["hb"]), (d["hb"], d["lb"]), (d["ht"], d["lt"])])
        # the window frame gives way at the belt line: a stiff door would turn as a whole and its top would stand out
        defaults(W * 1.2, k=1000000, d=350, plastic=.8)
        beams([(bf, d["ht"]), (br, d["lt"]), (bf, d["lt"]), (br, d["ht"]), (bf, d["st"]), (br, d["st"]), (d["hb"], d["ht"]), (d["lb"], d["lt"]),
               (d["hb"], d["lt"]), (d["lb"], d["ht"])] + [(d["st"], d[n]) for n in ("hb", "ht", "lb", "lt")])
        defaults(W * a.side * .6, k=500000, d=120, plastic=.8)
        beams([(m, i) for m in (mf, d["mid"], mr) for i in (d["hb"], d["lb"], bf, br)] + [(mf, d["mid"]), (d["mid"], mr)])
        # out-of-plane bracing to door stiffener apex so interior door skin cannot wobble like jelly
        defaults(W * a.side * .45, k=800000, d=260, plastic=.8)
        beams([(d["st"], m) for m in (mf, d["mid"], mr)])
        # what the door leans on when something pushes it in; it opens freely (and releases if door detaches)
        out.append("detacher_group %d" % (-4 - s_))
        defaults(W * a.side, k=500000, d=120, plastic=.8)
        beams([(m, i) for m, n in ((mf, 4), (d["mid"], 6), (mr, 8)) for i in (n, n + 1)], "is, 60")
        defaults(W * 1.2, k=900000, d=200, plastic=.6)
        beams([(br, 8 + s_), (br, 6 + s_), (d["lb"], 8 + s_), (d["lb"], 6 + s_), (d["lt"], 42 + s_), (d["lt"], 45 + s_)], "is, 60")
        # the front corner carries its share when the car drops onto its wheels: a little spare strength
        defaults(W * 2, k=900000, d=200, plastic=.6)
        beams([(bf, 36)], "is, 60")
        defaults(W * 2, k=1200000, d=420, plastic=.5)
        sb, st = I(f"pillar{k}_sb"), I(f"pillar{k}_st")
        beams([(d["lb"], st), (br, sb)], "is, 60")          # the latch: a shut door cannot ride up or down
        out.append("detacher_group 0")
        beams([(sb, i + s_) for i in (16, 18, 8, 6, 26, 28)] + [(st, i + s_) for i in (26, 28, 16, 18, 8, 42)] + [(sb, st)])
    if a.shell:
        for s_, k in ((0, "L"), (1, "R")):
            defaults(W * .6, k=700000, d=300, plastic=.7)
            beams([(I("cf0_skirt" + k), i) for i in (0 + s_, 20 + s_, I("cf1_skirt" + k), I("cf1_rail" + k), I("cf1_belt" + k), I("face_f" + k))])
            if grids: beams([(I("tail" + k), i) for i in (12 + s_, 32 + s_, 38, I("face_r" + k), I("cr2_belt" + k), I("cr2_rail" + k), I("cr2_skirt" + k), I("cr2_mid"))])
            beams([(I("cr2_skirt" + k), i) for i in (12 + s_, 32 + s_, I("cr1_skirt" + k), I("cr2_rail" + k), I("cr2_belt" + k), I("face_r" + k))])
            q = [I(f"rock{k}_{n}") for n in range(3)]
            out.append("; the sill has a height"); defaults(W * 1.6, k=1200000, d=420, plastic=.7)
            beams([(q[n], i + s_) for n, m in enumerate((14, 16, 18)) for i in (m, m - 10, m + 10)] + [(q[0], 16 + s_), (q[1], 14 + s_), (q[1], 18 + s_), (q[2], 16 + s_), (q[0], q[1]), (q[1], q[2])])
            if grids:
                w = [I(f"low{k}_{n}") for n in range(3)]; out.append("; and a lower edge"); defaults(W * 1.2, k=700000, d=250, plastic=.7)
                beams([(w[n], i) for n, m in enumerate((14, 16, 18)) for i in (m + s_, m - 10 + s_, q[n])] + [(w[0], 16 + s_), (w[0], 6 + s_), (w[1], 14 + s_), (w[1], 18 + s_), (w[2], 16 + s_), (w[2], 6 + s_), (w[1], 4 + s_), (w[1], 8 + s_), (w[0], w[1]), (w[1], w[2])])
            if k not in doors: continue
            d = doors[k][0]; bf, br, mf, mr, lf, lm, lr = (I(f"dr{k}_{n}") for n in ("bf", "br", "mf", "mr", "lf", "lm", "lr"))
            defaults(W * a.side * .6, k=500000, d=120, plastic=.8)
            beams([(m, i) for m in (lf, lm, lr) for i in (d["hb"], d["lb"], mf, d["mid"], mr)] + [(lf, lm), (lm, lr), (lf, bf), (lr, br)])
            defaults(W * a.side * .45, k=800000, d=260, plastic=.8)
            beams([(d["st"], m) for m in (lf, lm, lr)])
            out.append("detacher_group %d" % (-4 - s_))
            defaults(W * a.side, k=500000, d=120, plastic=.8)
            beams([(m, i) for m, n in ((lf, 4), (lm, 6), (lr, 8)) for i in (n, n + 1)], "is, 60")
            out.append("detacher_group 0")
    for k, q in sides.items():
        defaults(W * .25, k=500000, d=120, plastic=.8)
        beams((ids[k], i) for i in q)
        defaults(W * a.side, k=500000, d=120, plastic=.8)
        beams((ids[k], i - 10) for i in q[:2])              # to the floor rails
    defaults(W * .4, k=500000, d=250, plastic=.8)
    if sides: beams([(I("door1_L"), I("door2_L")), (I("door1_R"), I("door2_R"))])

    def panel(g, ap_, yld):
        defaults(yld, k=900000, d=300, plastic=.7)
        beams((g[i], g[j]) for i in range(9) for j in range(i + 1, 9) if abs(i // 3 - j // 3) <= 1 and abs(i % 3 - j % 3) <= 1)
        beams((g[i], g[i + 2]) for i in (0, 3, 6))
        defaults(yld * .45, k=800000, d=260, plastic=.7)
        beams([(p, i) for p in ap_ for i in g] + [tuple(ap_)])
    out.append("; --- hood ---")
    panel(hood, apex, W * a.hood_yield)
    fr, bk = hood[:3], hood[6:]
    hold_f = [(fr[0], 20), (fr[0], 0), (fr[0], I("nose_L")), (fr[0], I("cf1_beltL")), (fr[2], 21), (fr[2], 1), (fr[2], I("nose_R")), (fr[2], I("cf1_beltR")),
              (fr[1], 34), (fr[1], I("nose_L")), (fr[1], I("nose_R"))]
    hold_r = [(bk[0], 24), (bk[0], 36), (bk[0], 4), (bk[2], 25), (bk[2], 36), (bk[2], 5), (bk[1], 36), (bk[1], 24), (bk[1], 25)]
    if abs(P[bk[0]][0] - P[24][0]) < .08:              # hinges right above the row they hang on: nothing held them lengthwise
        hold_r += [(bk[0], 2), (bk[2], 3), (bk[1], 2), (bk[1], 3)]
    rest_r = [(24, bk[0]), (25, bk[2]), (36, bk[1])]
    out.append("; hinges, then where the free edge rests")
    if not overlay: out.append("detacher_group 3")
    defaults(W * 1.6, 95000, d=480, plastic=.4)
    beams(hold_f if a.hood_hinge == "front" else hold_r)
    if not overlay: out.append("detacher_group 0")
    defaults(16000, 130000, k=1050000, d=360, plastic=.05)
    if a.hood_hinge == "front": beams(rest_r, "is, 60")
    else: beams([(20, fr[0]), (21, fr[2]), (34, fr[1])], "is, 60")
    out.append("; what is under the hood: it can fold up, but not drop into the engine bay")
    defaults(W * 1.5, 130000, k=700000, d=300, plastic=.2)
    beams([(2, hood[3]), (3, hood[5]), (2, hood[4]), (3, hood[4]), (I("cf1_railL"), hood[0]), (I("cf1_railR"), hood[2]),
           (I("cf1_mid"), hood[1]), (4, hood[6]), (5, hood[8]), (4, hood[7]), (5, hood[7])], "is, 60")
    out.append("; --- boot lid ---")
    panel(lidg, [lid4["st"], I("lid_brace")], W * .45)
    if lips:
        defaults(W * .45, k=600000, d=200, plastic=.7)
        beams([(lips[n], i) for n in range(3) for i in (*lidg[6:], lidg[3 + n], I("lid_brace"))] + [(lips[0], lips[1]), (lips[1], lips[2]), (lips[0], lips[2])])
    defaults(W * 1.6, a.lid_mount * 1000, d=480, plastic=.4)
    if not overlay: out.append("detacher_group 6")
    if a.lid_hinge == "roof":
        beams([(lidg[0], 45), (lidg[0], 47), (lidg[0], 30), (lidg[0], 42), (lidg[2], 46), (lidg[2], 47), (lidg[2], 31), (lidg[2], 43),
               (lidg[1], 47), (lidg[1], 45), (lidg[1], 46), (lidg[1], 44)])
    else:
        beams([(lidg[0], 30), (lidg[0], 10), (lidg[0], I("cr1_beltL")), (lidg[0], 37), (lidg[2], 31), (lidg[2], 11), (lidg[2], I("cr1_beltR")), (lidg[2], 37),
               (lidg[1], 37), (lidg[1], 30), (lidg[1], 31)])
    if not overlay: out.append("detacher_group 0")
    defaults(16000, 130000, k=1050000, d=360, plastic=.05)
    # a corner below its support would press against it all the way up
    beams([(i, j) for i, j in ((32, lidg[6]), (33, lidg[8]), (38, lidg[7])) if P[j][1] > P[i][1]], "is, 60")

    out.append("; what is under the lid")
    defaults(W * 1.5, 130000, k=700000, d=300, plastic=.2)
    beams([(I("cr1_railL"), lidg[3]), (I("cr1_railR"), lidg[5]), (I("cr1_mid"), lidg[4]), (I("cr2_railL"), lidg[6]), (I("cr2_railR"), lidg[8])], "is, 60")

    # --- rewrite the file ---
    crush = {0, 1, 20, 21, 34, 12, 13, 32, 33, 38}      # everything that used to run from these straight to the axles goes
    keep_ends = set(range(117, 137))                     # bumpers and lamps keep their own mounts, only weaker
    # The top of the engine bay is a collision surface. A flat hood lies on it or a little below, and it caught the hood on its way up.
    bay = ([P[i] for i in range(48)], [(20, 22, 35), (20, 35, 34), (34, 35, 23), (34, 23, 21), (22, 24, 36), (22, 36, 35), (35, 36, 25), (35, 25, 23)])
    caught = {i for i in hood if P[i][1] - top(bay, P[i][0], P[i][2]) < .03} if not overlay else set()
    if a.shell:
        b1, b2 = (I("cr1_beltL"), I("cr1_beltR")), (I("cr2_beltL"), I("cr2_beltR"))
        deck = ([P[i] for i in range(48)] + [P[i] for i in b1 + b2], [(30, 37, 48), (31, 37, 49), (48, 50, 37), (49, 51, 37), (50, 38, 37), (51, 38, 37), (50, 32, 38), (51, 33, 38)])
        caught |= {i for i in lidg if P[i][1] - top(deck, P[i][0], P[i][2]) < .03}
    owner = {}                                           # commands of the boxy panels move to the grid
    if overlay:
        near = lambda p, c: min(c, key=lambda i: math.dist(p, P[i]))
        for i in overlay: owner[i] = near(pos[i], [i for i in (hood if pos[i][0] < 0 else lidg)])
    res, sec, group = [], None, 0
    soft = {}
    fb_added = False
    allnew = [ids[k] for k in order if not k.startswith(("lid_", "dr", "bump_", "grid_"))]
    skins = [(set(hood) | set(apex), hood), (set(lid4.values()), lidg + lips)]      # which old set of nodes a mesh hangs on -> the new one
    for pre, new_ in (("Hood", hood), ("Trunk", lidg + lips)): skins.append(({i for k, i in names.items() if re.fullmatch(pre + r"_\d", k)}, new_))
    for k, (d, _, _) in doors.items():
        skins.append((set(d.values()), [i for n, i in d.items() if n != "st"] + [I(f"dr{k}_{n}") for n in ("bf", "br", "mf", "mr") + (("lf", "lm", "lr") if a.shell else ())]))
    if a.bumper:
        for k, lo in (("f", 117), ("r", 123)): skins.append((set(range(lo, lo + 6)), sorted(grids[k].values()) if grids else list(range(lo, lo + 6)) + [I("bump_" + k)]))
    framed = set()                                       # flexbodies that stay on the frame, by the line of their forset
    if a.frame:
        for n, ln in enumerate(lines):
            if ln.startswith("forset") and re.search(a.frame, lines[n - 1]): framed.add(n)
    def outward(t, zs):                                  # turns a triangle of the left or right side to face away from the car
        (ax, ay, _), (bx, by, _), (cx, cy, _) = (P[i] for i in t)
        return t if ((bx - ax) * (cy - ay) - (by - ay) * (cx - ax)) * zs > 0 else (t[0], t[2], t[1])
    def side_cab():
        for k, (d, _, s_) in doors.items():
            zs = 1 if s_ == 0 else -1
            bf, br, mf, mr = (I(f"dr{k}_{n}") for n in ("bf", "br", "mf", "mr"))
            sb, st, m, hb, lb = I(f"pillar{k}_sb"), I(f"pillar{k}_st"), d["mid"], d["hb"], d["lb"]
            for t in [(hb, lb, m), (hb, m, mf), (hb, mf, bf), (bf, mf, m), (bf, m, br), (br, m, mr), (br, mr, lb), (lb, mr, m),
                      (sb, 18 + s_, 28 + s_), (sb, 28 + s_, st), (20 + s_, 14 + s_, 22 + s_), (22 + s_, 14 + s_, 24 + s_),
                      (18 + s_, 30 + s_, 28 + s_), (18 + s_, 32 + s_, 30 + s_)]:
                yield "%d, %d, %d, u" % outward(t, zs)
    def shell_cab():
        """The whole skin. Two rows of nodes at a time, front to back or side to side."""
        t = []
        def strip(p, q):
            i = j = 0
            while i < len(p) - 1 or j < len(q) - 1:
                di = dist(p[i + 1], q[j]) if i < len(p) - 1 else 1e9
                dj = dist(p[i], q[j + 1]) if j < len(q) - 1 else 1e9
                if di <= dj: t.append((p[i], p[i + 1], q[j])); i += 1
                else: t.append((p[i], q[j + 1], q[j])); j += 1
        skF, skR = (I("cf1_skirtL"), I("cf1_skirtR")), (I("cr1_skirtL"), I("cr1_skirtR"))
        face = lambda k, sk: [sk[0]] + [I(f"face_{k}{c}") for c in "LCR"] + [sk[1]]
        cF, cR = (I("cf0_skirtL"), I("cf0_skirtR")), (I("cr2_skirtL"), I("cr2_skirtR"))
        strip([cF[0], 0, 1, cF[1]], face("f", cF))
        strip(face("f", cF), [cF[0], 20, 34, 21, cF[1]])
        strip([20, 34, 21], [I("cf1_beltL"), I("nose_L"), I("nose_C"), I("nose_R"), I("cf1_beltR")])
        strip([cR[0], 12, 13, cR[1]], face("r", cR))
        strip(face("r", cR), [32, I("tailL"), 38, I("tailR"), 33] if grids else [32, 38, 33])
        if grids: t.extend([(32, 38, I("tailL")), (33, I("tailR"), 38)])
        for g in (hood, lidg):
            strip(g[:3], g[3:6]); strip(g[3:6], g[6:])
        if lips: strip(lidg[6:], lips)
        strip([30, 37, 31], [I("cr1_beltL"), 37, I("cr1_beltR")])         # the deck under the lid, up to its edges
        for s_, k in ((0, "L"), (1, "R")): t.extend([(I("cr1_belt" + k), I("cr2_belt" + k), 37), (I("cr2_belt" + k), 38, 37), (I("cr2_belt" + k), 32 + s_, 38)])
        lid_front = [lidg[0], lidg[1], lidg[2]]
        strip([24, 36, 25], [39, 41, 40]); strip([45, 47, 46], lid_front)
        for s_, k in ((0, "L"), (1, "R")):
            f, r1, r2, sf, sr = I("cf1_belt" + k), I("cr1_belt" + k), I("cr2_belt" + k), skF[s_], skR[s_]
            rock = [I(f"rock{k}_{n}") for n in range(3)]
            strip([sf, 22 + s_], [20 + s_, f, 22 + s_]); t.extend([(cF[s_], sf, 20 + s_), (cF[s_], 0 + s_, sf), (0 + s_, I("cf1_rail" + k), sf)])
            t.extend([(cR[s_], 32 + s_, r2), (cR[s_], r2, sr), (cR[s_], sr, 12 + s_), (12 + s_, sr, I("cr2_rail" + k))])
            t.extend([(sf, 22 + s_, rock[0]), (22 + s_, 24 + s_, rock[0]), (rock[2], 30 + s_, 28 + s_), (rock[2], sr, 30 + s_), (30 + s_, sr, r1), (sr, r2, r1)])
            low = [I(f"low{k}_{n}") for n in range(3)] if grids else []
            strip([14 + s_, 16 + s_, 18 + s_], rock); strip([4 + s_, 6 + s_, 8 + s_], low or [14 + s_, 16 + s_, 18 + s_])
            if low: strip(low, [14 + s_, 16 + s_, 18 + s_]); t.extend([(low[0], 14 + s_, rock[0]), (low[2], 18 + s_, rock[2])])
            strip([24 + s_, 26 + s_, 28 + s_], [39 + s_, 42 + s_, 45 + s_])
            strip([45 + s_], [28 + s_, 30 + s_, r1]); t.extend([(45 + s_, r1, lidg[2 * s_]), (r1, r2, lidg[2 * s_])])
            if k in doors:
                d = doors[k][0]; mf, mr, lf, lm, lr = (I(f"dr{k}_{n}") for n in ("mf", "mr", "lf", "lm", "lr"))
                strip([d["hb"], d["lb"]], [lf, lm, lr]); strip([lf, lm, lr], [mf, d["mid"], mr])
                t.extend([(d["hb"], lf, mf), (d["lb"], mr, lr)])
        # No slot between a bumper and the metal behind it: the corners of another car got in there (8 crashes of 36, closed 4). Only above the rear
        # one it stays open: a ledge under the boot lid held them (S13 16 of 36, without it 8).
        for G, rear_ in ((g, k == "r") for k, g in grids.items()):
            up, mid_, down = ([G[l + c] for c in ROW[l]] for l in "tmb")
            if rear_: strip(down, [skR[0], 12, 13, skR[1]]); strip([12, 13], [I("cr2_railL"), I("cr2_railR")])
            else: strip(up, [22, 20, I("nose_L"), 34, I("nose_R"), 21, 23]); strip(down, [skF[0], 0, 1, skF[1]]); strip([0, 1], [I("cf1_railL"), I("cf1_railR")])
            strip(up, mid_); strip(mid_, down); t.extend([(up[0], mid_[0], down[0]), (up[-1], mid_[-1], down[-1])])
        return ["%d, %d, %d, u" % x for x in t if len(set(x)) == 3]
    def facing_out(ln):
        """Turns a contact triangle away from the middle of the car, seen from outside it runs counter-clockwise."""
        m = re.match(r"\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)(.*)", ln)
        if not m: return ln
        i, j, k = (int(m[n]) for n in (1, 2, 3)); o, p, q = P[i], P[j], P[k]
        u, v = [p[c] - o[c] for c in range(3)], [q[c] - o[c] for c in range(3)]
        n = (u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0])
        mid = [(o[c] + p[c] + q[c]) / 3 for c in range(3)]
        core = (min(max(mid[0], P[2][0]), P[10][0]), .55, min(max(mid[2], -.3), .3))
        return ln if sum(n[c] * (mid[c] - core[c]) for c in range(3)) > 0 else "%d, %d, %d%s" % (i, k, j, m[4])
    coarse = [{0, 20, 21}, {0, 21, 1}, {13, 33, 32}, {13, 32, 12}] + [{i + s_ for i in t} for s_ in (0, 1) for t in ((20, 14, 22), (22, 14, 24), (18, 30, 28), (18, 32, 30))]
    if a.shell:                                          # the lower half of the door is finer now
        for k, (d, _, _) in doors.items():
            mf, mr = I(f"dr{k}_mf"), I(f"dr{k}_mr"); coarse += [{d["hb"], d["lb"], d["mid"]}, {d["hb"], d["mid"], mf}, {d["lb"], mr, d["mid"]}]
    def coarse_(ln): return a.shell and set(map(int, re.findall(r"\d+", ln.split(";")[0])[:3])) in coarse
    def reref(s): return re.sub(r"^(\d+)", lambda m: str(renum.get(int(m[1]), int(m[1]))), s)
    for at, ln in enumerate(lines):
        s = ln.split(";")[0].strip()
        if sec == "contacters" and s.isdigit():
            if int(s) not in caught: res.append(ln)
            continue
        if re.fullmatch(r"[a-z_0-9]+", s):
            if s in ("shocks2",) and "cage" not in soft:
                res += [BEGIN] + out + [soft["defaults"], END]; soft["cage"] = True
            if s == "beams" and sec == "nodes":
                res.append(BEGIN)
                res.append("nodes")
                for k in order: res.append("%d, %.4f, %.4f, %.4f, %s ; %s" % (ids[k], *new[k][0], new[k][1], k))
                res += [reref(x) for x in soft.get("tail", [])]
                res.append(END)
            if s == "contacters" and sec == "cab" and doors: res += [BEGIN] + [x for x in side_cab() if not coarse_(x)] + (shell_cab() if a.shell else []) + [END]
            sec = s; res.append(ln); continue
        first = re.match(r"(\d+)\s*,", s)
        if s.startswith("set_beam_defaults "): soft["defaults"] = s
        if sec == "nodes" and first:
            i = int(first[1])
            if i in overlay: continue
            if i in renum: soft.setdefault("tail", []).append(ln); continue
            if i in P and P[i] != raw[i]:
                ln = re.sub(r"^\s*\d+\s*,\s*[-\d.]+\s*,\s*[-\d.]+\s*,\s*[-\d.]+", "%d, %.4f, %.4f, %.4f" % (i, *P[i]), ln)
            if i in of_bumper: ln = re.sub(r",\s*c?l\s+[\d.]+", ", l %g" % a.bumper_weight, ln, count=1)
            if i in lighter: ln = re.sub(r"(,\s*c?l\s+)[\d.]+", lambda m: m[1] + "%.2f" % lighter[i], ln, count=1)
            res.append(ln); continue
        if sec in ("beams", "shocks", "shocks2", "hydros") and first:
            i, j = numbers(s)[:2]
            if {i, j} & old_panel and (overlay or sec == "beams"): continue
            if sec == "beams" and {i, j} & of_bumper: continue
            if sec == "beams" and any(d["mid"] in (i, j) or {i, j} <= set(d.values()) for d, _, _ in doors.values()): continue
            if shapes and sec == "beams" and {i, j} & {20, 21} and {i, j} & set(range(129, 137)):
                # Pop-up lamps: these corners now stay at the wheel arch when the nose goes back, and the mounts tore at once. The front edge goes with it.
                i, j = (I({20: "nose_L", 21: "nose_R"}.get(n)) if n in (20, 21) else n for n in (i, j))
                ln = re.sub(r"^\s*\d+\s*,\s*\d+", "%d, %d" % (i, j), ln)
            if sec == "beams" and {i, j} & crush and not {i, j} & keep_ends and not {i, j} & {140, 141, 144} and max(i, j) < 144: continue
            if sec == "shocks" and not overlay and {i, j} & set(apex):      # the strut of the hood must not end before the hood is open
                p = [x.strip() for x in s.split(",")]; top_ = i if i in apex else j
                p[5] = "%.3f" % max(float(p[5]), 1.4 * math.dist(P[top_], P[hood[1 if a.hood_hinge == "front" else 7]]) / math.dist(P[i], P[j]))
                p[4] = "0.950"                          # and its lower end passes close by the mount on the way up
                ln = ", ".join(p)
            res.append(reref(ln)); continue
        if sec == "commands2" and first:
            p = [x.strip() for x in s.split(",")]
            i, j = int(p[0]), int(p[1])
            if j in owner:
                # the same opening, for the new corner: keep the final distance
                j2 = owner[j]; far = float(p[5]) * math.dist(pos[i], pos[j])
                k = far / float(p[5]) / math.dist(P[i], P[j2])
                p[1] = str(j2); p[5] = "%.6f" % (float(p[5]) * k)
                ln = ", ".join(p)
            elif not overlay and {i, j} & old_panel:
                far = float(p[5]) * math.dist(pos[i], pos[j])
                h = lidg[0] if j in lidg else hood[0 if a.hood_hinge == "front" else 6]
                if shapes and h in pos: far = same_angle((pos[j], pos[h], pos[i]), (P[j], P[h], P[i]), far)
                p[5] = "%.4f" % (far / math.dist(P[i], P[j]))
                ln = ", ".join(p)
            res.append(ln); continue
        if sec == "cab" and first:
            n = numbers(s)
            if set(n) & overlay or coarse_(s): continue
            t3 = [int(x) for x in re.findall(r"\d+", s)[:3]]
            # A bumper or a lamp comes off, and a triangle tied to it would then stretch under the car and hold it up.
            loose = {117: 14, 120: 15, 123: 18, 126: 19}
            if set(t3) & set(range(117, 137)):
                t3 = [loose.get(i, i) for i in t3]
                if len(set(t3)) < 3 or set(t3) & (set(range(117, 137)) | {0, 1, 12, 13}): continue
                ln = "%d, %d, %d, u" % tuple(t3)
            hit = next((k for k, q in sides.items() if t3 and set(t3) <= set(q)), None)
            if hit:                                         # the flat side becomes a pyramid over the door node
                q, c = sides[hit], ids[hit]
                if hit not in soft:
                    soft[hit] = True
                    turn = t3[(t3.index(q[0]) + 1) % 3] == q[1] if q[0] in t3 and q[1] in t3 else t3[(t3.index(q[2]) + 1) % 3] == q[3]
                    for m in range(4):
                        e = (q[m], q[(m + 1) % 4]) if turn else (q[(m + 1) % 4], q[m])
                        res.append("%d, %d, %d, u" % (*e, c))
                continue
            res.append(ln)
            continue
        if sec == "flexbodies":
            if s.startswith("forset"):
                have_ = set()
                for part in s[6:].split(","):
                    lo, _, hi = part.strip().partition("-"); have_ |= set(range(int(lo), int(hi or lo) + 1))
                new_ = next((n for o, n in skins if o == have_), None)
                if at in framed: ln = "forset " + ", ".join(map(str, sorted(have_ - crush)))
                elif new_: ln = "forset " + ", ".join(map(str, new_))
                elif re.fullmatch(r"forset\s+0-47", s): ln = "forset 0-47, " + ", ".join(map(str, sorted(allnew)))
        res.append(reref(ln) if first and sec in ("props", "flares2", "hooks", "ropables", "ties", "beams") and int(first[1]) in renum else ln)
    # lamps, bumpers and pipes were as rigid as the frame: a crash went through them past the soft nose
    t = "\n".join(res)
    if shapes:
        # The engine lifts every node to this weight: at 3.5 the light new ones made the car 80-100 kg heavier than written, and it pulled away worse.
        t = re.sub(r"(?m)^set_default_minimass\s+([\d.]+)", lambda m: "set_default_minimass %g" % min(float(m[1]), 1.), t)
    head, body = t.split("\nnodes\n", 1)
    zone = None; fixed = []
    for ln in body.split("\n"):
        z = re.match(r"; --- Zone: (\w+)", ln)
        if z: zone = z[1]
        if ln.startswith(BEGIN): zone = None
        m = re.match(r"set_beam_defaults (.+)", ln)
        if m and zone == "hinge_mount" and doors: hinge = m[1]
        elif m and zone in ("headlight_rigid_pods", "hinge_mount"):
            p = [x.strip() for x in m[1].split(",")]; p[2] = "%d" % min(float(p[2]), W * .7); ln = "set_beam_defaults " + ", ".join(p)
        if a.bumper and m and zone == "detachable_mount":
            p = [x.strip() for x in m[1].split(",")]; p[3] = "%d" % (a.bumper * 1000); ln = "set_beam_defaults " + ", ".join(p)
        if m and re.match(r"1400000, 460, 95000", m[1]): ln = ln.replace("95000", "%d" % (W * .5))
        fixed.append(ln)
        if zone == "hinge_mount" and doors and ln.strip() == "detacher_group 7":        # only the lamps, not the hinges of the doors
            p = [x.strip() for x in hinge.split(",")]; p[2] = "%d" % (W * .7); fixed.append("set_beam_defaults " + ", ".join(p))
    t = head + "\nnodes\n" + "\n".join(fixed)
    t = re.sub(r"\n;rixof_smooth_body[^\n]*", "", t)
    if a.shell:
        head, body = t.split("\ncab\n", 1); body, tail_ = body.split("\ncontacters\n", 1)
        body = [facing_out(ln) for ln in body.split("\n")]
        of_door = [set(d.values()) | {I(f"dr{k}_{n}") for n in ("bf", "br", "mf", "mr", "lf", "lm", "lr")} for k, (d, _, _) in doors.items()]
        def loose_(ln):                                  # an open door has two sides
            q = set(map(int, re.findall(r"\d+", ln.split(";")[0])[:3])); return any(q <= d for d in of_door)
        fixed_, moving = [ln for ln in body if not loose_(ln) or not ln.strip()], [ln for ln in body if ln.strip() and loose_(ln)]
        t = "\n".join([head, "cab", *(ln for ln in fixed_ if ln.strip() and not ln.startswith(MARK)), *moving, "", "contacters", tail_])
    first_line, rest = t.split("\n", 1)
    t = first_line + "\n;rixof_smooth_body" + ("" if a.wrinkle == 1 else " %g" % a.wrinkle) + "\n" + rest
    for i in overlay - set(pool[:len(order)]): assert False, "node %d left without a use" % i
    open(a.out or a.truck, "w", encoding="utf-8").write(t)
    print("%s: %d crash nodes, %d beams, front %.0f kN, rear %.0f kN" % (a.out or a.truck, len(order), len(have), W * a.front / 1000, W * a.rear / 1000))


main()
