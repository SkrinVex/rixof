#!/usr/bin/env python3
"""Crash structure for a car with a skeleton of its own. (Cars on the common Rixof skeleton: crash_cage.py.)

    python3 tools/vehicles/crash_skin.py car.truck crash/car.json --meshes car/meshes [--weights file] [-o out.truck]

The car keeps its frame and its suspension. A short description says where its sheet metal is; the tool makes nodes,
beams, contacts and collision triangles of it, switches on the smooth body and keeps the mass. See docs/TRUCK_EXTENSIONS.md.

    "limits":  [{"box": [x0, x1], "limit": N, "new": N, "not": nodes} | {"nodes": nodes, "limit": N}]    existing beams bend earlier; "new": those of the sheets too
    "sheets":  [{"name", "out": [x, y, z],        which way the metal faces
                 "rows": [[point, ...], ...],     a point: a node number, coordinates [x, y, z] (a node that is there already is used), or null for a hole
                 "back": nodes, "reach": 1.2,     what the new nodes lean on, and how far away that may be
                 "brace": nodes, "brace_push": g, nodes on the far side of the cabin that hold against a deep intrusion
                 "skin": g, "push": g,            how hard the sheet bends and gives way, in weights of the car
                 "kg": 3,                         weight of a new node (also outside "sheets", for all of them)
                 "free": true,                    it only leans: a door, a tailgate
                 "swing": [node, node, degrees],  the hinge line of a door: it will not lean on what it comes nearer to as it opens
                 "limits": false,                 the "limits" are not for this sheet: a tailgate must stand its own swing
                 "group": -4, "mesh": regex, "drop": nodes, "mirror": true, "mirror_*": what differs on the other side}]
    "lid":     {"nodes": 9 of them, front to back and left to right, "apex": [2], "mesh": file, "skin": g,
                "hinge": [[i, nodes]], "rest": [[i, nodes]], "under": [[i, nodes]], "group", "skins": regex, "lining": [regex, m]}    the inner panel goes this much lower
A car whose weight is only in "globals" (nodes without "l kg") needs --weights: lines "total kg", "per_metre kg" (dry mass by
the length of all beams) and "<node> kg metres" (half of its beams) as the game sees them. "dry": 0.4 leaves that share of it in "globals"
(it goes to the new beams as well, so many of them need a small one), the rest becomes loads of the nodes.
"forsets": [[regex of the mesh, nodes]]   more nodes for a flexbody: meshes that touch must hang on the same nodes.
In a list of nodes a point [x, y, z] stands for the node that is there: numbers may differ between the versions of a car.
Start from the plain file: it refuses its own output."""
import argparse, json, math, os, re

MARK = ";crash_skin"
BEGIN, END = MARK + " begin", MARK + " end"
G = 9.81
cage = {}
_src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "crash_cage.py"), encoding="utf-8").read()
exec(_src[_src.index("import argparse"):_src.index("def numbers(")], cage)          # load_mesh(), top(), grid()


place = {}
def nodes(v):
    if isinstance(v, int): return [v]
    if isinstance(v, list) and len(v) == 3 and any(isinstance(x, float) for x in v):
        k = min(place, key=lambda i: math.dist(place[i], v)); assert math.dist(place[k], v) < .02, "no node at %s" % v
        return [k]
    if isinstance(v, list): return [i for x in v for i in nodes(x)]
    out = []
    for part in v.split(","):
        a, _, b = part.strip().partition("-"); out += range(int(a), int(b or a) + 1)
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("truck"); ap.add_argument("spec"); ap.add_argument("--meshes", required=True); ap.add_argument("--weights"); ap.add_argument("-o", "--out")
    a = ap.parse_args()
    text = open(a.truck, encoding="utf-8").read(); spec = json.load(open(a.spec, encoding="utf-8"))
    assert BEGIN not in text, "already has a crash structure: start from the plain file"
    lines = text.split("\n")

    minimass = float((re.findall(r"^(?:set_default_)?minimass\s+([\d.]+)", text, re.M) or [50])[-1])
    pos, weight, beams0, sec = {}, {}, [], None
    for ln in lines:
        s = ln.split(";")[0].strip()
        if re.fullmatch(r"[a-z_0-9]+", s): sec = s
        m = re.match(r"(\d+)\s*,\s*([-\d.]+)\s*,\s*([-\d.]+)\s*,\s*([-\d.]+)", s)
        if sec == "nodes" and m:
            pos[int(m[1])] = tuple(float(m[k]) for k in (2, 3, 4))
            w = re.search(r"l\s+([\d.]+)", s); weight[int(m[1])] = float(w[1]) if w else 0.
        m = re.match(r"(\d+)\s*,\s*(\d+)", s)
        if sec == "beams" and m: beams0.append((int(m[1]), int(m[2])))
    place.update(pos); known = None
    if a.weights:
        known = [l.split() for l in open(a.weights)]; hung = {int(l[0]): float(l[2]) for l in known if l[0].isdigit()}
        known = {l[0]: float(l[1]) for l in known if l}
        weight = {i: known[str(i)] for i in pos}
    P, W = dict(pos), spec["mass"] * G
    n0 = max(pos) + 1; assert n0 == len(pos), "node numbers must have no holes"
    names, kilos, contact, skins, tris, out = {}, {}, [], [], [], []
    have = {(min(b), max(b)) for b in beams0}

    def twin(i):
        x, y, z = pos[i]
        j = min(pos, key=lambda k: math.dist(pos[k], (x, y, -z)))
        assert math.dist(pos[j], (x, y, -z)) < .02, "node %d has no twin on the other side" % i
        return j
    def limit(i, j, y, new=False):
        for r in spec.get("limits", []):
            if "box" in r:
                lo, hi = r["box"]; ex = set(nodes(r.get("not", [])))
                hit = not {i, j} & ex and any(lo <= P[k][0] <= hi for k in (i, j))
            else: hit = {i, j} <= set(nodes(r["nodes"]))
            if hit: y = min(y, r.get("new", y) if new else r["limit"])
        return y
    now = {}
    def defaults(yld, k=700000, d=220, plastic=.8, brk=99999999):
        now.update(line=lambda y: "set_beam_defaults %d, %d, %d, %d, 0.02, tracks/beamblack, %.2f" % (k, d, y, brk, plastic), want=yld, set=yld)
        out.append(now["line"](yld))
    def beams(pairs, opt="i"):
        for i, j in pairs:
            key = (min(i, j), max(i, j))
            if i == j or key in have: continue
            y = limit(i, j, now["want"], True) if now.get("limits", True) else now["want"]
            if y != now["set"]: now["set"] = y; out.append(now["line"](y))
            have.add(key); out.append("%d, %d, %s" % (i, j, opt))
    dist = lambda i, j: math.dist(P[i], P[j])

    def turned(p, a, b, ang):
        """p turned round the line through a and b."""
        k = [y - x for x, y in zip(a, b)]; n = math.sqrt(sum(x * x for x in k)); k = [x / n for x in k]
        v = [x - y for x, y in zip(p, a)]; d = sum(x * y for x, y in zip(k, v)); c, s = math.cos(ang), math.sin(ang)
        cr = (k[1] * v[2] - k[2] * v[1], k[2] * v[0] - k[0] * v[2], k[0] * v[1] - k[1] * v[0])
        return tuple(o + x * c + y * s + z * d * (1 - c) for o, x, y, z in zip(a, v, cr, k))

    # --- sheets ---
    def sheet(sh, flip):
        def number(p, r, c):
            if p is None: return None
            if isinstance(p, int): return twin(p) if flip else p
            p = (p[0], p[1], -p[2] if flip else p[2])
            for i in names:                                # sheets that touch share their edge
                if math.dist(P[i], p) < .01: return i
            for i in pos:
                if math.dist(pos[i], p) < .01: return i
            i = n0 + len(names); P[i] = p; names[i] = "%s%s_%d%d" % (sh["name"], "" if not sh.get("mirror") else "R" if flip else "L", r, c)
            kilos[i] = sh.get("kg", spec.get("kg", 3.)); return i
        rows = [[number(p, r, c) for c, p in enumerate(row)] for r, row in enumerate(sh["rows"])]
        fresh = [i for row in rows for i in row if i in names]
        side = lambda key, default=None: sh.get("mirror_" + key, sh.get(key, default)) if flip else sh.get(key, default)
        back = nodes(side("back", []))
        if flip and "mirror_back" not in sh: back = [twin(i) for i in back]
        at = lambda r, c: rows[r][c] if 0 <= r < len(rows) and 0 <= c < len(rows[r]) else None
        near, far = [], []
        for r, row in enumerate(rows):
            for c, i in enumerate(row):
                if i is None: continue
                near += [(i, j) for j in (at(r, c + 1), at(r + 1, c), at(r + 1, c + 1), at(r + 1, c - 1) if c else None) if j is not None]
                far += [(i, j) for j in (at(r, c + 2), at(r + 2, c)) if j is not None]
                q = [i, at(r, c + 1), at(r + 1, c + 1), at(r + 1, c)]
                if None not in q and sh.get("solid", True):
                    for t in ((q[0], q[1], q[2]), (q[0], q[2], q[3])) if (r + c) % 2 else ((q[0], q[1], q[3]), (q[1], q[2], q[3])):
                        A, B, C = (P[k] for k in t); u, v = ([b - a_ for a_, b in zip(A, X)] for X in (B, C))
                        n = (u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0])
                        o = sh["out"]; o = (o[0], o[1], -o[2] if flip else o[2])
                        if sum(x * x for x in n) < 1e-8: continue
                        tris.append(t if sum(x * y for x, y in zip(n, o)) > 0 else (t[0], t[2], t[1]))
        out.append("; --- %s%s ---" % (sh["name"], " (other side)" if flip else "")); now["limits"] = sh.get("limits", True)
        swing, o = side("swing"), (sh["out"][0], sh["out"][1], -sh["out"][2] if flip else sh["out"][2]); clear = lambda i, j: True
        if swing:
            A, B = (P[twin(k) if flip and "mirror_swing" not in sh else k] for k in swing[:2]); full = math.radians(swing[2])
            opens = lambda ang: sum(sum((x - y) * z for x, y, z in zip(turned(P[i], A, B, ang), P[i], o)) for i in fresh)
            if opens(.3) < opens(-.3): full = -full
            clear = lambda i, j: min(math.dist(turned(P[i], A, B, full * k / 20), P[j]) for k in range(21)) > dist(i, j) - .004
        group = side("group")
        if group: out.append("detacher_group %d" % group)
        defaults(W * sh["skin"]); beams(near)
        defaults(W * sh["skin"] * .6, k=450000, d=160); beams(far)
        stiff = nodes(side("stiffener", []))
        if flip and "mirror_stiffener" not in sh: stiff = [twin(i) for i in stiff]
        if stiff:
            defaults(W * sh["skin"] * .45, k=800000, d=260)
            beams([(st, i) for st in stiff for i in fresh])
        if group: out.append("detacher_group 0")
        defaults(W * sh["push"], k=600000, d=200)
        for i in fresh:
            cand = sorted((j for j in back if j != i and dist(i, j) < sh.get("reach", 1.2) and clear(i, j)), key=lambda j: dist(i, j))
            legs = sh.get("legs", 4)
            to = cand[:legs]
            if abs(P[i][2]) < 1e-3 and len(cand) > legs and abs(dist(i, cand[legs - 1]) - dist(i, cand[legs])) < 1e-2:
                to = cand[:legs + 1]
            beams([(i, j) for j in to], "is, 60" if sh.get("free") else "i")
        if sh.get("brace"):                                # what stands across the cabin still holds when the legs have folded away
            defaults(W * sh["brace_push"], k=450000, d=160)
            far_side = [twin(i) for i in nodes(sh["brace"])] if flip else nodes(sh["brace"])
            for i in fresh: beams([(i, j) for j in sorted((j for j in far_side if clear(i, j)), key=lambda j: dist(i, j))[:3]], "is, 60" if sh.get("free") else "i")
        contact.extend(fresh)
        if sh.get("mesh"):
            d = nodes(side("drop", [])); skins.append((side("mesh"), fresh, d))
    for sh in spec["sheets"]:
        sheet(sh, False)
        if sh.get("mirror"): sheet(sh, True)

    # --- the lid: hood ---
    lid = spec.get("lid"); dead = set(); moved = {}
    if lid:
        g, apex = nodes(lid["nodes"]), nodes(lid["apex"])
        new = cage["grid"](cage["load_mesh"](os.path.join(a.meshes, lid["mesh"])))
        for i, p in zip(g, new): moved[i] = p
        for i, up in zip(apex, (.16, -.16)): moved[i] = (new[4][0], new[4][1] + up, 0.)     # braces on both sides: no snapping through
        P.update(moved); old = set(g) | set(apex)
        dead = {b for b in beams0 if set(b) & old}; have -= {(min(b), max(b)) for b in dead}
        out.append("; --- lid ---"); now["limits"] = True
        if lid.get("group"): out.append("detacher_group %d" % lid["group"])
        defaults(W * lid["skin"], k=900000, d=300, plastic=.7)
        beams((g[i], g[j]) for i in range(9) for j in range(i + 1, 9) if abs(i // 3 - j // 3) <= 1 and abs(i % 3 - j % 3) <= 1)
        beams((g[i], g[i + 2]) for i in (0, 3, 6))
        defaults(W * lid["skin"] * .45, k=800000, d=260, plastic=.7)
        beams([(p, i) for p in apex for i in g] + [tuple(apex)])
        defaults(W * lid.get("hold", 1.6), k=1450000, d=480, plastic=.4); beams((g[i], j) for i, to in lid["hinge"] for j in nodes(to))
        if lid.get("group"): out.append("detacher_group 0")
        defaults(16000, k=1050000, d=360, plastic=.05); beams([(j, g[i]) for i, to in lid["rest"] for j in nodes(to)], "is, 60")
        defaults(W * 1.5, k=700000, d=300, plastic=.2); beams([(j, g[i]) for i, to in lid["under"] for j in nodes(to)], "is, 60")
        skins.append((lid["skins"], g, apex))

    # --- old collision triangles right behind the new sheets would push them away ---
    def covers(t):
        A, B, C = (pos[k] for k in t); u, v = ([y - x for x, y in zip(A, X)] for X in (B, C)); dot = lambda a_, b_: sum(x * y for x, y in zip(a_, b_))
        uu, uv, vv = dot(u, u), dot(u, v), dot(v, v); det = uu * vv - uv * uv
        if det < 1e-9: return False
        for i in names:
            w = [y - x for x, y in zip(A, P[i])]; wu, wv = dot(w, u), dot(w, v); s_, t_ = (vv * wu - uv * wv) / det, (uu * wv - uv * wu) / det
            if min(s_, t_, 1 - s_ - t_) > -.05 and math.dist(P[i], [a_ + s_ * x + t_ * y for a_, x, y in zip(A, u, v)]) < .06: return True
        return False

    # --- the mass stays: heavy nodes near the new ones give it up ---
    donors = {i: weight[i] for i in nodes(spec["donors"])}; light = dict(donors)
    for i, kg in kilos.items():
        share = {j: (light[j] - donors[j] * .5) * math.exp(-dist(i, j) / .5) for j in donors}; total = sum(share.values())
        for j in donors: light[j] -= kg * share[j] / total
    assert all(light[j] >= donors[j] * .45 for j in donors), "the donors are too light for so many nodes"

    dry = None
    if known:
        # The dry mass spreads over all beams by length. Water carries every node by a share of it, so it is cut as the nodes get more;
        # what a node loses by that comes back as its own load.
        run = {i: 0. for i in P}; rate = known["per_metre"]
        for ln in out:
            m = re.match(r"(\d+), (\d+), ", ln)
            if m:
                for i in (int(m[1]), int(m[2])): run[i] += dist(int(m[1]), int(m[2])) / 2
        m = re.search(r"^globals\s+([\d.]+)", text, re.M); old = float(m[1]); length = old / rate + sum(run.values())
        dry = old * spec.get("dry", n0 / (n0 + len(names))); rate2 = dry / length
        for i in pos: light[i] = light.get(i, weight[i]) - (hung[i] + run[i]) * rate2
        for i in kilos: kilos[i] -= run[i] * rate2
        over = 0.
        for d, least in ((light, 0.), (kilos, .1)):            # some have more beams than they may weigh: the donors make up for it
            for i in d: over += max(0., least - d[i]); d[i] = max(least, d[i])
        room = sum(light[i] for i in donors); assert over < room * .7, "the donors are too light: %.0f of %.0f kg" % (over, room)
        for i in donors: light[i] *= 1 - over / room

    # --- rewrite ---
    res, sec, current, applied, put, gone_tris = [], None, None, None, False, 0
    for n, ln in enumerate(lines):
        s = ln.split(";")[0].strip(); first = re.match(r"(\d+)\s*,", s)
        if re.fullmatch(r"[a-z_0-9]+", s):
            if sec == "nodes":
                res += [BEGIN, "set_default_minimass %g" % min(kilos.values()), "nodes"] + ["%d, %.4f, %.4f, %.4f, l %.2f ; %s" % (i, *P[i], kilos[i], names[i]) for i in names] + ["set_default_minimass %g" % minimass, END, ""]
            if sec == "beams" and not put:
                put = True; res += [BEGIN, "beams"] + out + [END, ""]
            if sec == "contacters": res += [BEGIN, "contacters"] + [str(i) for i in contact] + ["", "submesh", "cab"] + ["%d, %d, %d, u" % t for t in tris] + [END, ""]
            sec = s; res.append(ln); applied = None; continue
        cab = re.fullmatch(r"(\d+),\s*(\d+),\s*(\d+),\s*[cu]", s) if sec == "cab" else None
        if cab and covers([int(x) for x in cab.groups()]): gone_tris += 1; continue
        if s.startswith("set_beam_defaults ") : current = [x.strip() for x in s.split(None, 1)[1].split(",")]; applied = float(current[2])
        if sec == "nodes" and first:
            i = int(first[1])
            if i in moved: ln = re.sub(r"^\s*\d+\s*,\s*[-\d.]+\s*,\s*[-\d.]+\s*,\s*[-\d.]+", lambda _: "%d, %.4f, %.4f, %.4f" % (i, *moved[i]), ln)
            if known:
                head, bar, note = ln.partition(";"); q = [x.strip() for x in head.split(",")]; opt = re.sub(r"[\d.\s]", "", q[4] if len(q) > 4 else "").replace("n", "").replace("l", "")
                ln = ", ".join(q[:4] + [opt + "l %.2f" % light[i]]) + (" " + bar + note if bar else "")
            elif i in light: ln = re.sub(r"(l\s+)[\d.]+", lambda m: m[1] + "%.2f" % light[i], ln, count=1)
        elif sec == "globals" and s and dry: ln = ln.replace(s.split(",")[0], "%.2f" % dry, 1)
        elif sec == "beams" and first:
            i, j = map(int, re.findall(r"\d+", s)[:2])
            if (i, j) in dead: continue
            want = limit(i, j, float(current[2]))
            if want != applied: res.append("set_beam_defaults " + ", ".join(current[:2] + ["%d" % want] + current[3:])); applied = want
        elif sec == "commands2" and first:
            p = [x.strip() for x in s.split(",")]; i, j = int(p[0]), int(p[1])
            if {i, j} & set(moved):
                p[5] = "%.4f" % (float(p[5]) * math.dist(pos[i], pos[j]) / dist(i, j)); ln = ", ".join(p)
        elif sec == "flexbodies" and s.startswith("forset"):
            mesh = next(x for x in reversed(res) if x.strip()).split(",")[-1].strip(); have_ = [i + len(names) if i >= n0 else i for i in nodes(s[6:].strip())]
            for rx, add, gone in skins:
                if re.search(rx, mesh): have_ = [i for i in have_ if i not in gone] + [i for i in add if i not in have_]
            for rx, add in spec.get("forsets", []):
                if re.search(rx, mesh): have_ += [i for i in nodes(add) if i not in have_]
            ln = "forset " + ", ".join(map(str, have_))
            if lid and "lining" in lid and re.search(lid["lining"][0], mesh):
                k = max(i for i, x in enumerate(res) if x.strip()); f = res[k].split(","); f[5] = " %.6f" % (float(f[5]) - lid["lining"][1]); res[k] = ",".join(f)
        elif sec in ("flexbodies", "props") and first:         # the nodes of the wheels come after all others: they have moved
            q = ln.split(","); q[:3] = [str(int(x) + len(names) if int(x) >= n0 else int(x)) for x in q[:3]]; ln = ", ".join(q[:3]) + "," + ",".join(q[3:])
        res.append(ln)
    t = re.sub(r"\n;rixof_smooth_body[^\n]*", "", "\n".join(res)); head, rest = t.split("\n", 1)
    open(a.out or a.truck, "w", encoding="utf-8").write(head + "\n;rixof_smooth_body\n" + rest)
    print("%s: %d nodes, %d triangles for %d old ones, %d kg" % (a.out or a.truck, len(names), len(tris), gone_tris, known["total"] if known else sum(weight.values())))


main()
