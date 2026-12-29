#!/usr/bin/env python3
"""Instrument panel with needles, warning lamps that light up, a gear display and a trip counter.

    python3 tools/vehicles/gauge_panel.py car.truck panel.json --mesh out.rormesh --texture out.png

Draws the face and the lamps into one 1024 x 1024 texture (ImageMagick), makes a flat mesh with one material and puts the
props and `;rixof_gauge_panel` into the .truck file, between its own marks: run it again after a change. The description:

    "name": material and mesh name          "ref": [ref, x, y]  the node triple of the car's meshes, "offset": of the meshes
    "outline": [[x, y, z], ...]             the edge of the panel, in the place of the car's meshes
    "normal": [x, y, z]                     towards the driver        "lift": m, how far the new face stands in front
    "dials": [{"source": tacho|speedo|fuel|temp, "at": [u, v], "r": m, "max": n, "step": n, "minor": n, "red": n,
               "divide": n, "title": text, "needle": mesh, "length": m}]          u - to the right, v - up, from the middle
    "lamps": {name: [u, v, size]}           names: see ICONS
    "gear": [u, v, height]                  "trip": [u, v, height]"""
import argparse, json, math, os, re, struct, subprocess, tempfile

BEGIN, END = ";gauge_panel begin", ";gauge_panel end"
GREEN, BLUE, AMBER, RED = "#2ee65c", "#3b8cff", "#ffab1a", "#ff3b2e"
FONT = 'font-family="DejaVu Sans" font-weight="bold" text-anchor="middle"'
GLYPHS = "0123456789.PRND-"


def text(s, size, y=None): return '<text x="0" y="%g" font-size="%g" %s stroke="none">%s</text>' % (size * .36 if y is None else y, size, FONT, s)


def beam(slant, n=5):
    return ('<path d="M4 -28 L16 -28 A28 28 0 0 1 16 28 L4 28 Z" fill="none"/>' +
            "".join('<path d="M-6 %g L-38 %g" fill="none"/>' % (y, y + slant) for y in [-24 + 48 * i / (n - 1) for i in range(n)]))


CIRCLE = '<circle cx="0" cy="0" r="27" fill="none"/><path d="M-32 -22 A38 38 0 0 0 -32 22 M32 -22 A38 38 0 0 1 32 22" fill="none"/>'
# Each icon is drawn in a square from -50 to 50, the way ISO 2575 shows it.
ICONS = {
    "left": (GREEN, '<path d="M-42 0 L-4 -34 L-4 -15 L40 -15 L40 15 L-4 15 L-4 34 Z" stroke="none"/>'),
    "right": (GREEN, '<path d="M42 0 L4 -34 L4 -15 L-40 -15 L-40 15 L4 15 L4 34 Z" stroke="none"/>'),
    "low": (GREEN, beam(12)),
    "high": (BLUE, beam(0)),
    "fog": (GREEN, beam(9, 4) + '<path d="M-24 -34 Q-14 -17 -24 0 Q-34 17 -24 36" fill="none"/>'),
    "parking": (RED, CIRCLE + text("P", 40)),
    "abs": (AMBER, CIRCLE + text("ABS", 20)),
    "tc": (AMBER, '<path d="M-22 -4 L-15 -26 L15 -26 L22 -4 Z M-28 -4 L28 -4 L28 12 L-28 12 Z" stroke-linejoin="round" fill="none"/>'
                  '<path d="M-16 20 C-34 28 2 32 -20 42 M20 20 C2 28 38 32 16 42" fill="none"/>'),
    "engine": (AMBER, '<path d="M-26 -16 L-12 -16 L-12 -26 L-20 -26 M-12 -26 L8 -26 M-4 -26 L-4 -16 M-12 -16 L12 -16 L22 -6 L30 -6 L30 -14 L40 -14 L40 22 L30 22 L30 12 L24 12 L14 26 L-14 26 L-26 14 Z M-26 0 L-38 0 M-38 -12 L-38 12" stroke-linejoin="round" fill="none"/>'),
    "oil": (RED, '<path d="M-30 -8 L14 -8 L40 -20 L16 18 L-22 18 Z M-30 -8 L-42 -16 M-8 -8 L-8 -18 M-16 -18 L0 -18" stroke-linejoin="round" fill="none"/><path d="M40 -8 Q33 4 40 6 Q47 4 40 -8 Z" stroke="none"/>'),
    "battery": (RED, '<path d="M-36 -18 L36 -18 L36 24 L-36 24 Z M-26 -18 L-26 -27 L-12 -27 L-12 -18 M12 -18 L12 -27 L26 -27 L26 -18 M-26 2 L-10 2 M10 2 L26 2 M18 -6 L18 10" fill="none"/>'),
    "temp": (RED, '<path d="M-5 -36 L5 -36 L5 8 L-5 8 Z" fill="none"/><circle cx="0" cy="14" r="10" stroke="none"/><path d="M5 -28 L16 -28 M5 -16 L16 -16 M5 -4 L16 -4 M-40 24 Q-32 16 -24 24 T-10 26 M10 26 Q16 16 24 24 T40 24 M-40 38 Q-30 30 -20 38 T0 38 T20 38 T40 38" fill="none"/>'),
    "fuel": (AMBER, '<path d="M-28 34 L-28 -32 L10 -32 L10 34 M-36 34 L18 34 M-20 -24 L2 -24 L2 -6 L-20 -6 Z M10 2 L20 2 L20 22 Q26 30 32 22 L32 -10 L20 -24" stroke-linejoin="round" fill="none"/>'),
    "door": (RED, '<path d="M-12 -34 L12 -34 L16 -14 L16 34 L-16 34 L-16 -14 Z M-16 -14 L16 -14 M-16 0 L-40 14 L-40 -4 M16 0 L40 14 L40 -4" stroke-linejoin="round" fill="none"/>'),
    "4wd": (GREEN, text("4WD", 34)),
    "4lo": (AMBER, text("4LO", 34)),
}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("truck", nargs="+"); ap.add_argument("spec"); ap.add_argument("--mesh", required=True); ap.add_argument("--texture", required=True)
    a = ap.parse_args(); spec = json.load(open(a.spec, encoding="utf-8"))
    unit = lambda v: [x / math.sqrt(sum(y * y for y in v)) for x in v]
    dot = lambda p, q: sum(x * y for x, y in zip(p, q))
    N = unit(spec["normal"]); U = unit([N[2], 0., -N[0]]); V = [N[1] * U[2] - N[2] * U[1], N[2] * U[0] - N[0] * U[2], N[0] * U[1] - N[1] * U[0]]
    pts = spec["outline"]; flat = [(dot(p, U), dot(p, V)) for p in pts]
    mid = [(min(c) + max(c)) / 2 for c in zip(*flat)]; level = sum(dot(p, N) for p in pts) / len(pts) + spec.get("lift", .004)
    edge = [(u - mid[0], v - mid[1]) for u, v in flat]
    W = max(max(abs(u) for u, _ in edge) * 2, max(abs(v) for _, v in edge) * 4) * 1.02; H = W / 2
    place = lambda u, v, up=0.: [U[i] * (u + mid[0]) + V[i] * (v + mid[1]) + N[i] * (level + up) for i in range(3)]
    print("panel %.0f x %.0f mm" % ((max(e[0] for e in edge) - min(e[0] for e in edge)) * 1e3, (max(e[1] for e in edge) - min(e[1] for e in edge)) * 1e3))

    # --- the picture ---
    k = 1024 / W; X = lambda u: 512 + u * k; Y = lambda v: 256 - v * k
    svg = ['<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024"><rect width="1024" height="1024" fill="#000"/><rect width="1024" height="512" fill="#0b0d10"/>']
    SWEEP = {"fuel": 124., "temp": 124.}
    for d in spec["dials"]:
        cx, cy, r = X(d["at"][0]), Y(d["at"][1]), d["r"] * k
        sweep = SWEEP.get(d["source"], 270.); small = d["source"] in SWEEP
        P = lambda part, rad: (cx + rad * math.sin(math.radians((part - .5) * sweep)), cy - rad * math.cos(math.radians((part - .5) * sweep)))
        def arc(p, q, rad, color, width):
            (x0, y0), (x1, y1) = P(p, rad), P(q, rad)
            svg.append('<path d="M%.2f %.2f A%.2f %.2f 0 %d 1 %.2f %.2f" fill="none" stroke="%s" stroke-width="%.2f"/>' % (x0, y0, rad, rad, (q - p) * sweep > 180, x1, y1, color, width))
        svg.append('<circle cx="%.2f" cy="%.2f" r="%.2f" fill="#050608" stroke="#8d949c" stroke-width="%.2f"/>' % (cx, cy, r, 2.4))
        svg.append('<circle cx="%.2f" cy="%.2f" r="%.2f" fill="none" stroke="#2a2f36" stroke-width="2"/>' % (cx, cy, r - 3))
        top = d["max"]; R = r * .9
        red = d.get("red", top)
        arc(0, 1, R, "#e9edf2", 1.6)
        if red < top: arc(red / top, 1, R - r * .045, RED, r * .07)
        if d.get("red_below"): arc(0, d["red_below"] / top, R - r * .045, RED, r * .07)
        n = round(top / d["minor"])
        for i in range(n + 1):
            x = i * d["minor"]; big = abs(x / d["step"] - round(x / d["step"])) < 1e-6
            (x0, y0), (x1, y1) = P(x / top, R), P(x / top, R - r * ((.17 if big else .09) * (1.4 if small else 1)))
            svg.append('<path d="M%.2f %.2f L%.2f %.2f" stroke="%s" stroke-width="%.2f"/>' % (x0, y0, x1, y1, RED if red < top and x >= red else "#ffffff", r * (.028 if big else .012) * (1.6 if small else 1)))
            if big and not small:
                tx, ty = P(x / top, R - r * .30); size = r * d.get("text", .17)
                svg.append('<g transform="translate(%.2f %.2f)" fill="#ffffff">%s</g>' % (tx, ty, text("%g" % (x / d.get("divide", 1)), size)))
        if small:
            for part, s in ((0, d["ends"][0]), (1, d["ends"][1])):
                tx, ty = P(part, r * .55); svg.append('<g transform="translate(%.2f %.2f)" fill="%s">%s</g>' % (tx, ty + r * .28, "#ffffff", text(s, r * .3)))
            svg.append('<g transform="translate(%.2f %.2f) scale(%.4f)" fill="#c9d0d8" stroke="#c9d0d8" stroke-width="6">%s</g>' % (cx, cy + r * .58, r * .0052, ICONS[d["source"]][1]))
        else: svg.append('<g transform="translate(%.2f %.2f)" fill="#aeb6bf">%s</g>' % (cx, cy - r * .30, text(d["title"], r * .10)))
    names = list(spec["lamps"])
    assert len(names) <= 16, "no more than 16 lamps"
    for i, name in enumerate(names):
        color, shape = ICONS[name]
        svg.append('<g transform="translate(%d %d) scale(1.12)" fill="%s" stroke="%s" stroke-width="5.5" stroke-linecap="round">%s</g>' % (64 + i % 8 * 128, 576 + i // 8 * 128, color, color, shape))
    for i, c in enumerate(GLYPHS): svg.append('<g transform="translate(%d 832)" fill="#ffb347">%s</g>' % (32 + i * 64, text(c, 70)))
    svg.append("</svg>")
    with tempfile.TemporaryDirectory() as tmp:
        f = os.path.join(tmp, "panel.svg"); open(f, "w", encoding="utf-8").write("\n".join(svg))
        subprocess.check_call(["convert", "-background", "black", "-density", "192", f, "-resize", "1024x1024!", "-alpha", "off", "-depth", "8", "-colorspace", "sRGB", "-type", "TrueColor", "PNG24:" + a.texture])

    # --- the mesh ---
    ofs = spec["offset"]                                   # the meshes of a car stand at the place of its nodes
    verts, idx = [], []
    def vert(u, v, tu, tv, up=0.): verts.append((*place(u, v, up), *N, tu, tv)); return len(verts) - 1
    c = vert(0, 0, .5, .25); ring = [vert(u, v, .5 + u / W, .25 - v / W) for u, v in edge]
    signs = [edge[i][0] * edge[(i + 1) % len(edge)][1] - edge[i][1] * edge[(i + 1) % len(edge)][0] for i in range(len(edge))]
    if any(s > 1e-8 for s in signs) and any(s < -1e-8 for s in signs):
        raise SystemExit("outline is not star-shaped around center (likely contains an interior vertex)")
    for i, p in enumerate(ring):
        q = ring[(i + 1) % len(ring)]
        idx += (c, p, q) if signs[i] > 0 else (c, q, p)
    def quad(u, v, w, h, t0, t1):
        b = [vert(u + x * w / 2, v + y * h / 2, t0[0] + (t1[0] - t0[0]) * (x + 1) / 2, t1[1] - (t1[1] - t0[1]) * (y + 1) / 2, .0008) for x, y in ((-1, -1), (1, -1), (1, 1), (-1, 1))]
        idx.extend((b[0], b[1], b[2], b[0], b[2], b[3]))
    for i, name in enumerate(names):
        u, v, s = spec["lamps"][name]; x, y = i % 8 / 8, .5 + i // 8 / 8
        quad(u, v, s, s, (x, y), (x + .125, y + .125))
    def cell(slot, u, v, h): quad(u, v, h * .5, h, (slot / 8, .875), ((slot + 1) / 8, 1.))
    if "gear" in spec: cell(0, *spec["gear"])
    if "trip" in spec:
        u, v, h = spec["trip"]
        for i in range(6): cell(1 + i, u + (i - 2.5) * h * .5, v, h)
    mat = spec["name"].encode()
    with open(a.mesh, "wb") as f:
        f.write(b"RORM" + struct.pack("<II", 1, len(mat)) + mat + struct.pack("<II", len(verts), len(idx)))
        for v in verts: f.write(struct.pack("<8f", *v))
        f.write(struct.pack("<%dI" % len(idx), *idx))

    # --- the .truck files ---
    for path in a.truck:
        t = open(path, encoding="utf-8").read()
        t = re.sub(r"\n%s.*?%s" % (re.escape(BEGIN), re.escape(END)), "", t, flags=re.S)
        t = re.sub(r"\n;rixof_gauge_panel[^\n]*|\n%s [^\n]*(?=\n)" % re.escape(spec["name"]), "", t)
        for d in spec["dials"]: t = re.sub(r"(\n;[^\n]*)?\n[^\n;]*%s[^\n]*\nadd_animation[^\n]*source: %s\b[^\n]*" % (re.escape(d["needle"]), d["source"]), "", t)
        pos = {int(m[1]): [float(m[i]) for i in (2, 3, 4)] for m in re.finditer(r"^(\d+)\s*,\s*([-\d.]+)\s*,\s*([-\d.]+)\s*,\s*([-\d.]+)\s*,\s*c?l", t, re.M)}
        r0, rx, ry = (pos[i] for i in spec["ref"])
        lx, ly = abs(rx[0] - r0[0]), abs(ry[2] - r0[2])
        at = lambda p: ((p[0] - r0[0]) / lx, (p[2] - r0[2]) / ly, p[1] - r0[1])
        numbers = [float(x) for x in re.search(r"\nengine\n(?:;[^\n]*\n)*([^\n]*)", t)[1].split(",")[:2]]
        speedo = re.search(r"^speedomax\s+([\d.]+)", t, re.M); speedo = float(speedo[1]) if speedo else 140.
        tilt = math.degrees(math.asin(N[1])); head = ", ".join(map(str, spec["ref"]))
        out = [BEGIN, "%s, %s, %s.mesh" % (head, ofs, spec["name"])]
        for d in spec["dials"]:
            sweep = SWEEP.get(d["source"], 270.)
            turn = {"tacho": sweep * numbers[1] / d["max"], "speedo": sweep * speedo * 1.2 / d["max"]}.get(d["source"], sweep)     # speedo: m/s * 3 / speedomax
            out += ["%s, %.6f, %.6f, %.6f, %.2f, 0.00, %.2f, %s" % (head, *at(place(*d["at"], .001)), sweep / 2, tilt, d["needle"]),
                    "add_animation %.1f, %.1f, 0.0, mode: x-rotation, source: %s" % (turn, -sweep, d["source"])]
        out.append(END)
        assert "\nprops\n" in t and "\nmanagedmaterials\n" in t
        t = t.replace("\nprops\n", "\nprops\n" + "\n".join(out) + "\n", 1)
        t = t.replace("\nmanagedmaterials\n", "\nmanagedmaterials\n%s mesh_standard %s -\n" % (spec["name"], os.path.basename(a.texture)), 1)
        one, rest = t.split("\n", 1)
        open(path, "w", encoding="utf-8").write(one + "\n;rixof_gauge_panel %s: %s\n" % (spec["name"], ", ".join(names)) + rest)
    print("%d vertices, %d triangles, %d lamps" % (len(verts), len(idx) // 3, len(names)))


main()
