#!/usr/bin/env python3
"""Crash structure for cars built on the common Rixof skeleton (nodes 0-47 rails, sills, belts, roof).

    python3 tools/vehicles/crash_cage.py car.truck --hood hood.rormesh --trunk trunk.rormesh [-o out.truck]

What it does, all of it derived from the car itself (node names, meshes, mass):
  * puts crush rows between the nose and the front axle and between the rear axle and the tail, and contact nodes in
    the middle of both faces, so a pole cannot pass between the nodes;
  * makes the nose soft, the bay behind it stiffer and leaves the cabin alone. The strength comes from the mass and
    from how hard the car should slow down (--front, --rear, in g);
  * gives the doors a soft skin between the sill and the belt line;
  * lays the hood and the boot lid as a 3 x 3 grid on their real surface, hinged and latched, soft enough to buckle;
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
    return [(x, top(mesh, x, z), z) for x in (x0, (x0 + x1) / 2, x1) for z in (zz, 0, -zz)]


def numbers(s):
    out = []
    for part in s.split(","):
        part = part.strip()
        if re.fullmatch(r"\d+", part): out.append(int(part))
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("truck"); ap.add_argument("--hood", required=True); ap.add_argument("--trunk", required=True)
    ap.add_argument("--hood-name", default=None); ap.add_argument("--trunk-name", default=None)
    ap.add_argument("--mass", type=float, default=1200., help="mass of the car, kg")
    ap.add_argument("--front", type=float, default=30., help="how hard a full frontal crash slows the car, g")
    ap.add_argument("--rear", type=float, default=26.)
    ap.add_argument("--growth", type=float, default=3., help="how much stronger the bay in front of the axle is than the nose")
    ap.add_argument("--side", type=float, default=.4, help="how hard a door resists being pushed in")
    ap.add_argument("--door-height", type=float, default=.85, help="where a door gives way: 0 - the sill, 1 - the belt line")
    ap.add_argument("--hood-hinge", choices=("front", "rear"), default="rear")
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
    old_panel = set(hood) | set(apex) | set(lid4.values()) | overlay
    free = sorted(overlay)
    top_node = max(pos)
    following = [i for i in sorted(pos) if overlay and i > max(overlay)]                 # e.g. a tow hitch behind them

    new, order = {}, []
    def add(name, p, opt="l 3.5"):
        order.append(name); new[name] = [p, opt]

    # --- crush rows ---
    F, A, R, T = 0, 2, 10, 12           # left rail nodes: nose, front axle, rear axle, tail
    def lerp(p, q, t): return tuple(u + (v - u) * t for u, v in zip(p, q))
    Lr = lambda i, t, j: lerp(pos[i], pos[j], t)
    for s, k in ((1, "L"), (-1, "R")):
        off = 0 if s > 0 else 1
        add("cf1_rail" + k, Lr(F + off, .45, A + off)); add("cf1_belt" + k, Lr(20 + off, .45, 22 + off))
        for r, t in ((1, .35), (2, .68)):
            add(f"cr{r}_rail{k}", Lr(R + off, t, T + off)); add(f"cr{r}_belt{k}", Lr(30 + off, t, 32 + off))
    x0, x1 = pos[F][0] - .01, pos[T][0] + .01
    add("cf1_mid", (Lr(34, .45, 35)[0], .5, 0.)); add("cr1_mid", (Lr(37, .35, 38)[0], .34, 0.)); add("cr2_mid", (Lr(37, .68, 38)[0], .34, 0.))
    for k, z in (("L", .2), ("C", 0.), ("R", -.2)):
        add("face_f" + k, (x0, .47, z)); add("face_r" + k, (x1, .47, z))
    # the door skins: one node in the middle of every side panel (sill, next sill, next belt, belt)
    sides = {}
    for s_, k in ((0, "L"), (1, "R")):
        for n, (p, q) in enumerate(((14, 16), (16, 18))):
            quad = [p + s_, q + s_, q + 10 + s_, p + 10 + s_]
            low, high = (tuple((pos[i][c] + pos[j][c]) / 2 for c in range(3)) for i, j in (quad[:2], quad[2:]))
            add(f"door{n + 1}_{k}", lerp(low, high, a.door_height))
            sides[f"door{n + 1}_{k}"] = quad
    hg = grid(load_mesh(a.hood)); tg = grid(load_mesh(a.trunk))
    nose = {}
    for k, z in (("L", .62), ("C", 0.), ("R", -.62)):
        add("nose_" + k, (hg[0][0], hg[1][1] - .06, z))
    lid = {"fL": lid4["hL"], "fR": lid4["hR"], "rL": lid4["rL"], "rR": lid4["rR"]}
    for k, g in (("fC", 1), ("mL", 3), ("mC", 4), ("mR", 5), ("rC", 7)): add("lid_" + k, tg[g], "cl 3.5")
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
    for i, g in zip(hood, hg): P[i] = g
    hx = [hg[0][0], hg[3][0], hg[6][0]]
    # One brace above and one below the middle: a flat panel with braces on one side only snaps through.
    P[apex[0]] = (hx[1], hg[4][1] + .16, 0.); P[apex[1]] = (hx[1], hg[4][1] - .16, 0.)
    for k, g in (("hL", 0), ("hR", 2), ("rL", 6), ("rR", 8)): P[lid4[k]] = tg[g]
    P[lid4["st"]] = (tg[4][0], tg[4][1] + .16, 0.)
    lidg = [lid["fL"], I("lid_fC"), lid["fR"], I("lid_mL"), I("lid_mC"), I("lid_mR"), lid["rL"], I("lid_rC"), lid["rR"]]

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
    front = [dict(rails=[0, 1], belts=[20, 21], mid=[34, I("nose_L"), I("nose_C"), I("nose_R")] + [I("face_f" + k) for k in "LCR"]),
             dict(rails=[I("cf1_railL"), I("cf1_railR")], belts=[I("cf1_beltL"), I("cf1_beltR")], mid=[I("cf1_mid")]),
             dict(rails=[2, 3], belts=[22, 23], mid=[35, 92])]
    rear = [dict(rails=[12, 13], belts=[32, 33], mid=[38] + [I("face_r" + k) for k in "LCR"]),
            dict(rails=[I("cr2_railL"), I("cr2_railR")], belts=[I("cr2_beltL"), I("cr2_beltR")], mid=[I("cr2_mid")]),
            dict(rails=[I("cr1_railL"), I("cr1_railR")], belts=[I("cr1_beltL"), I("cr1_beltR")], mid=[I("cr1_mid")]),
            dict(rails=[10, 11], belts=[30, 31], mid=[37, 93])]
    out += ["beams", "set_beam_defaults_scale 1, 1, 1, 1", "detacher_group 0", "; --- nose ---"]
    bays(front, W * a.front, a.growth, W * .9)
    out.append("; --- tail ---")
    bays(rear, W * a.rear, 1.35, W * .8)

    out.append("; --- doors ---")
    for k, q in sides.items():
        defaults(W * .25, k=500000, d=120, plastic=.8)
        beams((ids[k], i) for i in q)
        defaults(W * a.side, k=500000, d=120, plastic=.8)
        beams((ids[k], i - 10) for i in q[:2])              # to the floor rails
    defaults(W * .4, k=500000, d=250, plastic=.8)
    beams([(I("door1_L"), I("door2_L")), (I("door1_R"), I("door2_R"))])

    def panel(g, ap_, yld):
        defaults(yld, k=900000, d=300, plastic=.7)
        beams((g[i], g[j]) for i in range(9) for j in range(i + 1, 9) if abs(i // 3 - j // 3) <= 1 and abs(i % 3 - j % 3) <= 1)
        beams((g[i], g[i + 2]) for i in (0, 3, 6))
        defaults(yld * .45, k=800000, d=260, plastic=.7)
        beams([(p, i) for p in ap_ for i in g] + [tuple(ap_)])
    out.append("; --- hood ---")
    panel(hood, apex, W * .55)
    fr, bk = hood[:3], hood[6:]
    hold_f = [(fr[0], 20), (fr[0], 0), (fr[0], I("nose_L")), (fr[0], I("cf1_beltL")), (fr[2], 21), (fr[2], 1), (fr[2], I("nose_R")), (fr[2], I("cf1_beltR")),
              (fr[1], 34), (fr[1], I("nose_L")), (fr[1], I("nose_R"))]
    hold_r = [(bk[0], 24), (bk[0], 36), (bk[0], 4), (bk[2], 25), (bk[2], 36), (bk[2], 5), (bk[1], 36), (bk[1], 24), (bk[1], 25)]
    rest_r = [(24, bk[0]), (25, bk[2]), (36, bk[1])]
    out.append("; hinges, then where the free edge rests")
    defaults(W * 1.6, 95000, d=480, plastic=.4)
    beams(hold_f if a.hood_hinge == "front" else hold_r)
    defaults(16000, 130000, k=1050000, d=360, plastic=.05)
    if a.hood_hinge == "front": beams(rest_r, "is, 60")
    else: beams([(20, fr[0]), (21, fr[2]), (34, fr[1])], "is, 60")
    out.append("; what is under the hood: it can fold up, but not drop into the engine bay")
    defaults(W * 1.5, 130000, k=700000, d=300, plastic=.2)
    beams([(2, hood[3]), (3, hood[5]), (2, hood[4]), (3, hood[4]), (I("cf1_railL"), hood[0]), (I("cf1_railR"), hood[2]),
           (I("cf1_mid"), hood[1]), (4, hood[6]), (5, hood[8]), (4, hood[7]), (5, hood[7])], "is, 60")
    out.append("; --- boot lid ---")
    panel(lidg, [lid4["st"], I("lid_brace")], W * .45)
    defaults(W * 1.6, 95000, d=480, plastic=.4)
    beams([(lidg[0], 30), (lidg[0], 10), (lidg[0], I("cr1_beltL")), (lidg[0], 37), (lidg[2], 31), (lidg[2], 11), (lidg[2], I("cr1_beltR")), (lidg[2], 37),
           (lidg[1], 37), (lidg[1], 30), (lidg[1], 31)])
    defaults(16000, 130000, k=1050000, d=360, plastic=.05)
    beams([(32, lidg[6]), (33, lidg[8]), (38, lidg[7])], "is, 60")

    out.append("; what is under the lid")
    defaults(W * 1.5, 130000, k=700000, d=300, plastic=.2)
    beams([(I("cr1_railL"), lidg[3]), (I("cr1_railR"), lidg[5]), (I("cr1_mid"), lidg[4]), (I("cr2_railL"), lidg[6]), (I("cr2_railR"), lidg[8])], "is, 60")

    # --- rewrite the file ---
    crush = {0, 1, 20, 21, 34, 12, 13, 32, 33, 38}      # everything that used to run from these straight to the axles goes
    keep_ends = set(range(117, 137))                     # bumpers and lamps keep their own mounts, only weaker
    owner = {}                                           # commands of the boxy panels move to the grid
    if overlay:
        near = lambda p, c: min(c, key=lambda i: math.dist(p, P[i]))
        for i in overlay: owner[i] = near(pos[i], [i for i in (hood if pos[i][0] < 0 else lidg)])
    res, sec, group = [], None, 0
    soft = {}
    fb_added = False
    allnew = [ids[k] for k in order if not k.startswith("lid_")]
    def reref(s): return re.sub(r"^(\d+)", lambda m: str(renum.get(int(m[1]), int(m[1]))), s)
    hood_name = a.hood_name or re.sub(r".*/|\.\w+$", "", a.hood) + ".mesh"
    trunk_name = a.trunk_name or re.sub(r".*/|\.\w+$", "", a.trunk) + ".mesh"
    pend = None
    for ln in lines:
        s = ln.split(";")[0].strip()
        if re.fullmatch(r"[a-z_0-9]+", s):
            if s in ("shocks2",) and "cage" not in soft:
                res += [BEGIN] + out + [soft["defaults"], END]; soft["cage"] = True
            if s == "beams" and sec == "nodes":
                res.append(BEGIN)
                res.append("nodes")
                for k in order: res.append("%d, %.4f, %.4f, %.4f, %s ; %s" % (ids[k], *new[k][0], new[k][1], k))
                res += [reref(x) for x in soft.get("tail", [])]
                res.append(END)
            sec = s; res.append(ln); continue
        first = re.match(r"(\d+)\s*,", s)
        if s.startswith("set_beam_defaults "): soft["defaults"] = s
        if sec == "nodes" and first:
            i = int(first[1])
            if i in overlay: continue
            if i in renum: soft.setdefault("tail", []).append(ln); continue
            if i in P and P[i] != pos[i]:
                ln = re.sub(r"^\s*\d+\s*,\s*[-\d.]+\s*,\s*[-\d.]+\s*,\s*[-\d.]+", "%d, %.4f, %.4f, %.4f" % (i, *P[i]), ln)
            res.append(ln); continue
        if sec in ("beams", "shocks", "shocks2", "hydros") and first:
            i, j = numbers(s)[:2]
            if {i, j} & old_panel: continue
            if sec == "beams" and {i, j} & crush and not {i, j} & keep_ends and not {i, j} & {140, 141, 144} and max(i, j) < 144: continue
            res.append(reref(ln)); continue
        if sec == "commands2" and first:
            p = [x.strip() for x in s.split(",")]
            i, j = int(p[0]), int(p[1])
            if j in owner:
                # the same opening, for the new corner: keep the final distance
                j2 = owner[j]; k = math.dist(pos[i], pos[j]) / math.dist(P[i], P[j2])
                p[1] = str(j2); p[5] = "%.6f" % (float(p[5]) * k)
                ln = ", ".join(p)
            res.append(ln); continue
        if sec in ("cab", "contacters") and first:
            n = numbers(s)
            if set(n) & overlay: continue
            t3 = [int(x) for x in re.findall(r"\d+", s)[:3]] if sec == "cab" else []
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
            if sec == "contacters" and "contact" not in soft:
                soft["contact"] = True; res += [BEGIN] + [str(ids[k]) for k in order if not k.startswith("lid_")] + [END]
            continue
        if sec == "flexbodies":
            if s.startswith("forset"):
                if pend == hood_name: ln = "forset " + ", ".join(map(str, hood))
                elif pend == trunk_name: ln = "forset " + ", ".join(map(str, lidg))
                elif re.fullmatch(r"forset\s+0-47", s): ln = "forset 0-47, " + ", ".join(map(str, sorted(allnew)))
            elif first: pend = s.split(",")[-1].strip()
        res.append(reref(ln) if first and sec in ("props", "flares2", "hooks", "ropables", "ties", "beams") and int(first[1]) in renum else ln)
    # lamps, bumpers and pipes were as rigid as the frame: a crash went through them past the soft nose
    t = "\n".join(res)
    head, body = t.split("\nnodes\n", 1)
    zone = None; fixed = []
    for ln in body.split("\n"):
        z = re.match(r"; --- Zone: (\w+)", ln)
        if z: zone = z[1]
        if ln.startswith(BEGIN): zone = None
        m = re.match(r"set_beam_defaults (.+)", ln)
        if m and zone in ("headlight_rigid_pods", "hinge_mount"):
            p = [x.strip() for x in m[1].split(",")]; p[2] = "%d" % min(float(p[2]), W * .7); ln = "set_beam_defaults " + ", ".join(p)
        if m and re.match(r"1400000, 460, 95000", m[1]): ln = ln.replace("95000", "%d" % (W * .5))
        fixed.append(ln)
    t = head + "\nnodes\n" + "\n".join(fixed)
    t = re.sub(r"\n;rixof_smooth_body[^\n]*", "", t)
    first_line, rest = t.split("\n", 1)
    t = first_line + "\n;rixof_smooth_body" + ("" if a.wrinkle == 1 else " %g" % a.wrinkle) + "\n" + rest
    for i in overlay - set(pool[:len(order)]): assert False, "node %d left without a use" % i
    open(a.out or a.truck, "w", encoding="utf-8").write(t)
    print("%s: %d crash nodes, %d beams, front %.0f kN, rear %.0f kN" % (a.out or a.truck, len(order), len(have), W * a.front / 1000, W * a.rear / 1000))


main()
