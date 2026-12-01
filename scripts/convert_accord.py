#!/usr/bin/env python3
"""Convert Gabester's 1988 Honda Accord (accord23) Ogre v1.30 .mesh and .dds assets
into Godot-ready .png textures and compact .rormesh binary meshes for Android."""

import glob
import os
import shutil
import struct
import subprocess
import sys

SRC_DIR = "/home/komari/projects/rixof/accord23"
DST_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "godot_project", "assets", "vehicles", "accord"))
MESH_DST = os.path.join(DST_DIR, "meshes")
TEX_DST = os.path.join(DST_DIR, "textures")

NEEDED_MESHES = [
    "accord.mesh",
    "accordinterior.mesh",
    "accordgauges.mesh",
    "accordwindshield.mesh",
    "accorddoor.mesh",
    "accorddoorinterior.mesh",
    "accorddoorglass.mesh",
    "accordmirror.mesh",
    "accordhood.mesh",
    "accordFbumper.mesh",
    "accordRbumper.mesh",
    "accordtailgate.mesh",
    "accordtailgateglass.mesh",
    "accordwheel.mesh",
    "accordsteer.mesh",
    "accordarm.mesh",
    "dashboard-accord.mesh",
]

NEEDED_TEXTURES = [
    "accord.dds",
    "accord_dmg.dds",
    "accord_s.dds",
    "accordglass.dds",
    "accordglass_dmg.dds",
    "accordglass_s.dds",
    "accordinterior.dds",
    "accordwheel.dds",
    "accordwheel_s.dds",
    "accordwheelband.dds",
]


def parse_ogre_mesh(path):
    data = open(path, "rb").read()
    pos = 0
    cid = struct.unpack_from("<H", data, pos)[0]
    pos += 2
    assert cid == 0x1000, f"Bad header in {path}"
    nl = data.find(b"\n", pos)
    pos = nl + 1

    mcid, _mlen = struct.unpack_from("<HI", data, pos)
    pos += 6
    assert mcid == 0x3000, f"Expected M_MESH in {path}"
    pos += 1  # skeletallyAnimated

    def parse_geometry(p, end):
        vc = struct.unpack_from("<I", data, p)[0]
        p += 4
        elems = []
        vbufs = {}
        while p + 6 <= end:
            c, l = struct.unpack_from("<HI", data, p)
            if l < 6:
                break
            if c == 0x5100:  # VERTEX_DECLARATION
                q = p + 6
                while q + 6 <= p + l:
                    ec, el = struct.unpack_from("<HI", data, q)
                    if el < 6:
                        break
                    if ec == 0x5110:
                        src, vtype, sem, off, idx = struct.unpack_from("<HHHHH", data, q + 6)
                        elems.append((src, vtype, sem, off, idx))
                    q += el
            elif c == 0x5200:  # VERTEX_BUFFER
                bind, vsize = struct.unpack_from("<HH", data, p + 6)
                q = p + 10
                dc, _dl = struct.unpack_from("<HI", data, q)
                assert dc == 0x5210, f"Expected 0x5210 got {hex(dc)}"
                vbufs[bind] = (vsize, data[q + 6 : q + 6 + vc * vsize])
            p += l

        pos_elem = next((e for e in elems if e[2] == 1), None)
        norm_elem = next((e for e in elems if e[2] == 4), None)
        uv_elem = next((e for e in elems if e[2] == 7 and e[4] == 0), None)
        if uv_elem is None:
            uv_elem = next((e for e in elems if e[2] == 7), None)

        assert pos_elem is not None, f"No VES_POSITION in {path}"

        positions = []
        normals = []
        uvs = []

        psrc, _pt, _ps, poff, _pi = pos_elem
        pstride, pbuf = vbufs[psrc]
        for i in range(vc):
            positions.append(struct.unpack_from("<fff", pbuf, i * pstride + poff))

        if norm_elem is not None and norm_elem[0] in vbufs:
            nsrc, _nt, _ns, noff, _ni = norm_elem
            nstride, nbuf = vbufs[nsrc]
            for i in range(vc):
                normals.append(struct.unpack_from("<fff", nbuf, i * nstride + noff))
        else:
            normals = [(0.0, 1.0, 0.0)] * vc

        if uv_elem is not None and uv_elem[0] in vbufs:
            usrc, utype, _us, uoff, _ui = uv_elem
            ustride, ubuf = vbufs[usrc]
            for i in range(vc):
                if utype == 1:  # VET_FLOAT2
                    uvs.append(struct.unpack_from("<ff", ubuf, i * ustride + uoff))
                elif utype == 2:  # VET_FLOAT3
                    u, v, _w = struct.unpack_from("<fff", ubuf, i * ustride + uoff)
                    uvs.append((u, v))
                else:
                    uvs.append((0.0, 0.0))
        else:
            uvs = [(0.0, 0.0)] * vc

        return positions, normals, uvs

    shared_geom = None
    submeshes = []
    while pos + 6 <= len(data):
        c, l = struct.unpack_from("<HI", data, pos)
        if l < 6:
            break
        end = min(len(data), pos + l)
        if c == 0x5000:
            shared_geom = parse_geometry(pos + 6, end)
        elif c == 0x4000:
            m_end = data.find(b"\n", pos + 6)
            mat = data[pos + 6 : m_end].decode("ascii", errors="replace").strip()
            q = m_end + 1
            use_shared = data[q]
            q += 1
            idx_count = struct.unpack_from("<I", data, q)[0]
            q += 4
            idx32 = data[q]
            q += 1
            ibytes = idx_count * (4 if idx32 else 2)
            indices = struct.unpack_from("<" + ("I" if idx32 else "H") * idx_count, data, q)
            q += ibytes
            geom = None
            while q + 6 <= end:
                sc, sl = struct.unpack_from("<HI", data, q)
                if sl < 6:
                    break
                if sc == 0x5000:
                    geom = parse_geometry(q + 6, min(end, q + sl))
                q += sl
            submeshes.append((mat, bool(use_shared), indices, geom))
        pos += l

    # Merge submeshes (all accord meshes have 1 submesh, handle multi-submesh gracefully)
    out_pos, out_norm, out_uv, out_idx = [], [], [], []
    mat_name = submeshes[0][0] if submeshes else ""
    for mat, use_shared, indices, geom in submeshes:
        g = shared_geom if use_shared else geom
        assert g is not None, f"Missing geometry for submesh {mat} in {path}"
        base = len(out_pos)
        out_pos.extend(g[0])
        out_norm.extend(g[1])
        out_uv.extend(g[2])
        out_idx.extend([base + idx for idx in indices])

    return mat_name, out_pos, out_norm, out_uv, out_idx


def write_rormesh(out_path, mat_name, positions, normals, uvs, indices):
    mat_bytes = mat_name.encode("utf-8")
    with open(out_path, "wb") as f:
        # Header: magic 'RORM', version=1, mat_len, mat_bytes, vcount, icount
        f.write(b"RORM")
        f.write(struct.pack("<II", 1, len(mat_bytes)))
        f.write(mat_bytes)
        f.write(struct.pack("<II", len(positions), len(indices)))
        for p, n, uv in zip(positions, normals, uvs):
            f.write(struct.pack("<ffffffff", p[0], p[1], p[2], n[0], n[1], n[2], uv[0], uv[1]))
        if indices:
            f.write(struct.pack("<" + "I" * len(indices), *indices))


def main():
    os.makedirs(MESH_DST, exist_ok=True)
    os.makedirs(TEX_DST, exist_ok=True)

    shutil.copy2(os.path.join(SRC_DIR, "accord.truck"), os.path.join(DST_DIR, "accord.truck"))
    shutil.copy2(os.path.join(SRC_DIR, "readme.txt"), os.path.join(DST_DIR, "readme.txt"))

    for mesh_name in NEEDED_MESHES:
        src = os.path.join(SRC_DIR, mesh_name)
        mat_name, pos, norm, uv, idx = parse_ogre_mesh(src)
        out_name = os.path.splitext(mesh_name)[0] + ".rormesh"
        out_path = os.path.join(MESH_DST, out_name)
        write_rormesh(out_path, mat_name, pos, norm, uv, idx)
        # Compute bounding box for sanity
        xs = [p[0] for p in pos]
        ys = [p[1] for p in pos]
        zs = [p[2] for p in pos]
        print(
            f"[MESH] {mesh_name:26s} -> {out_name:28s} mat={mat_name:16s} "
            f"v={len(pos):4d} t={len(idx)//3:4d} "
            f"bbox=({min(xs):.2f}..{max(xs):.2f}, {min(ys):.2f}..{max(ys):.2f}, {min(zs):.2f}..{max(zs):.2f})"
        )

    for tex_name in NEEDED_TEXTURES:
        src = os.path.join(SRC_DIR, tex_name)
        out_name = os.path.splitext(tex_name)[0] + ".png"
        out_path = os.path.join(TEX_DST, out_name)
        # Resize 1024x1024 -> keep 1024x1024 crisp for body/interior; convert DDS -> PNG
        subprocess.run(["convert", src, out_path], check=True)
        sz = os.path.getsize(out_path)
        print(f"[TEX]  {tex_name:26s} -> {out_name:26s} ({sz/1024:.1f} KB)")


if __name__ == "__main__":
    main()
