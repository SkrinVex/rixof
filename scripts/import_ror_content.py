#!/usr/bin/env python3
"""Universal Rigs of Rods content importer for Rigs of Rods Mobile (Godot 4 + GDExtension).

Supports zero-hardcode importing of:
  - Any RoR vehicle directory or .zip (.truck/.car + Ogre .mesh + .dds/.png/.jpg -> vehicle.json + .rormesh + .png)
  - Any RoR terrain directory or .zip (.terrn2 + .otc + .tobj + .odef + .material + .mesh + textures -> terrain.json + .rormesh + .png)
  - Rebuilding godot_project/assets/catalog_index.json from all discovered vehicle.json and terrain.json manifests.

Usage:
  python3 scripts/import_ror_content.py terrain <src_dir_or_zip> <dst_dir> [--id <id>]
  python3 scripts/import_ror_content.py vehicle <src_dir_or_zip> <dst_dir> [--truck <file.truck>] [--id <id>]
  python3 scripts/import_ror_content.py rebuild-index <godot_assets_dir>
"""

import argparse
import glob
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile


def find_case_insensitive(directory, filename):
    if not filename:
        return None
    direct = os.path.join(directory, filename)
    if os.path.isfile(direct):
        return direct
    target = filename.lower().strip()
    t_stem, t_ext = os.path.splitext(target)
    target_norm = t_stem.strip() + t_ext
    for root, _dirs, files in os.walk(directory):
        for f in files:
            fl = f.lower()
            if fl == target:
                return os.path.join(root, f)
            f_stem, f_ext = os.path.splitext(fl)
            if (f_stem.strip() + f_ext) == target_norm:
                return os.path.join(root, f)
    return None


def parse_ogre_mesh(path):
    """Parse Ogre binary .mesh (v1.30 / v1.40 / v1.41) sequentially (matching Ogre MeshSerializerImpl,
    even when legacy v1.40 exporters write slightly inaccurate M_SUBMESH chunk lengths) into submeshes list:
    [(mat_name, positions, normals, uvs0, uvs1, indices), ...]"""
    data = open(path, "rb").read()
    pos = 0
    cid = struct.unpack_from("<H", data, pos)[0]
    pos += 2
    if cid != 0x1000:
        raise ValueError(f"Invalid Ogre mesh header in {path}: {hex(cid)}")
    nl = data.find(b"\n", pos)
    pos = nl + 1

    mcid, _mlen = struct.unpack_from("<HI", data, pos)
    pos += 6
    if mcid != 0x3000:
        raise ValueError(f"Expected M_MESH (0x3000) in {path}, got {hex(mcid)}")
    pos += 1  # skeletallyAnimated

    def parse_geometry(p):
        vc = struct.unpack_from("<I", data, p)[0]
        p += 4
        elems = []
        vbufs = {}
        while p + 6 <= len(data):
            c, l = struct.unpack_from("<HI", data, p)
            if c == 0x5100:  # VERTEX_DECLARATION
                q = p + 6
                while q + 6 <= len(data):
                    ec, el = struct.unpack_from("<HI", data, q)
                    if ec == 0x5110:
                        src, vtype, sem, off, idx = struct.unpack_from("<HHHHH", data, q + 6)
                        elems.append((src, vtype, sem, off, idx))
                        q += 16
                    else:
                        break
                p = q
            elif c == 0x5200:  # VERTEX_BUFFER
                bind, vsize = struct.unpack_from("<HH", data, p + 6)
                q = p + 10
                dc, _dl = struct.unpack_from("<HI", data, q)
                if dc == 0x5210:
                    vbufs[bind] = (vsize, data[q + 6 : q + 6 + vc * vsize])
                    p = q + 6 + vc * vsize
                else:
                    p += max(l, 6)
            else:
                break

        pos_elem = next((e for e in elems if e[2] == 1), None)
        norm_elem = next((e for e in elems if e[2] == 4), None)
        uv0_elem = next((e for e in elems if e[2] == 7 and e[4] == 0), None)
        if uv0_elem is None:
            uv0_elem = next((e for e in elems if e[2] == 7), None)
        uv1_elem = next((e for e in elems if e[2] == 7 and e[4] == 1), None)

        if pos_elem is None or pos_elem[0] not in vbufs:
            raise ValueError(f"No VES_POSITION in {path}")

        positions = []
        normals = []
        uvs0 = []
        uvs1 = []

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

        def read_uvs(elem):
            out = []
            if elem is not None and elem[0] in vbufs:
                usrc, utype, _us, uoff, _ui = elem
                ustride, ubuf = vbufs[usrc]
                for i in range(vc):
                    if utype == 1:  # VET_FLOAT2
                        out.append(struct.unpack_from("<ff", ubuf, i * ustride + uoff))
                    elif utype == 2:  # VET_FLOAT3
                        u, v, _w = struct.unpack_from("<fff", ubuf, i * ustride + uoff)
                        out.append((u, v))
                    else:
                        out.append((0.0, 0.0))
            return out

        uvs0 = read_uvs(uv0_elem) or [(0.0, 0.0)] * vc
        uvs1 = read_uvs(uv1_elem)

        return (positions, normals, uvs0, uvs1), p

    shared_geom = None
    raw_submeshes = []
    while pos + 6 <= len(data):
        c, l = struct.unpack_from("<HI", data, pos)
        if c == 0x5000:
            shared_geom, pos = parse_geometry(pos + 6)
        elif c == 0x4000:
            m_end = data.find(b"\n", pos + 6)
            if m_end < 0:
                break
            mat = data[pos + 6 : m_end].decode("ascii", errors="replace").strip()
            q = m_end + 1
            use_shared = bool(data[q])
            q += 1
            idx_count = struct.unpack_from("<I", data, q)[0]
            q += 4
            idx32 = bool(data[q])
            q += 1
            ibytes = idx_count * (4 if idx32 else 2)
            indices = list(struct.unpack_from("<" + ("I" if idx32 else "H") * idx_count, data, q))
            q += ibytes
            geom = None
            while q + 6 <= len(data):
                sc, sl = struct.unpack_from("<HI", data, q)
                if sc == 0x5000:
                    geom, q = parse_geometry(q + 6)
                elif sc == 0x4010:  # M_SUBMESH_OPERATION
                    q += 8
                elif sc in (0x4100, 0x4200):  # M_SUBMESH_BONE_ASSIGNMENT / TEXTURE_ALIAS
                    q += max(sl, 6)
                else:
                    break
            raw_submeshes.append((mat, use_shared, indices, geom))
            pos = q
        elif c in (0x6000, 0x7000, 0x8000, 0x8100, 0x9000, 0xA000, 0xB000, 0xC000, 0xD000):
            if l >= 6 and pos + l <= len(data):
                pos += l
            else:
                break
        else:
            break

    out_submeshes = []
    for mat, use_shared, indices, geom in raw_submeshes:
        g = shared_geom if use_shared else geom
        if g is None or not indices:
            continue
        out_submeshes.append((mat, g[0], g[1], g[2], g[3], indices))
    return out_submeshes


def write_rormesh(out_path, submeshes, preserve_submeshes=False):
    """Write .rormesh v1 (single surface UV0), v2 (single surface UV0+UV1), or v3 (multi-surface distinct materials)."""
    if not submeshes:
        return

    distinct_mats = len(set(sm[0] for sm in submeshes))
    if preserve_submeshes and len(submeshes) > 1 and distinct_mats > 1:
        with open(out_path, "wb") as f:
            f.write(b"RORM")
            f.write(struct.pack("<II", 3, len(submeshes)))
            for mat_name, positions, normals, uvs0, _uvs1, indices in submeshes:
                mat_bytes = mat_name.encode("utf-8")
                f.write(struct.pack("<I", len(mat_bytes)))
                f.write(mat_bytes)
                f.write(struct.pack("<II", len(positions), len(indices)))
                for p, n, uv in zip(positions, normals, uvs0):
                    f.write(struct.pack("<ffffffff", p[0], p[1], p[2], n[0], n[1], n[2], uv[0], uv[1]))
                if indices:
                    f.write(struct.pack("<" + "I" * len(indices), *indices))
        return

    mat_name, positions, normals, uvs0, uvs1, indices = submeshes[0]
    has_uv1 = bool(uvs1) and len(uvs1) == len(positions)
    if len(submeshes) > 1:
        positions = list(positions)
        normals = list(normals)
        uvs0 = list(uvs0)
        uvs1 = list(uvs1) if has_uv1 else [(0.0, 0.0)] * len(positions)
        indices = list(indices)
        for _m, p, n, u0, u1, idx in submeshes[1:]:
            base = len(positions)
            positions.extend(p)
            normals.extend(n)
            uvs0.extend(u0)
            if u1 and len(u1) == len(p):
                has_uv1 = True
                uvs1.extend(u1)
            else:
                uvs1.extend([(0.0, 0.0)] * len(p))
            indices.extend([base + i for i in idx])

    version = 2 if has_uv1 else 1
    mat_bytes = mat_name.encode("utf-8")
    with open(out_path, "wb") as f:
        f.write(b"RORM")
        f.write(struct.pack("<II", version, len(mat_bytes)))
        f.write(mat_bytes)
        f.write(struct.pack("<II", len(positions), len(indices)))
        if version == 2:
            for p, n, uv0, uv1 in zip(positions, normals, uvs0, uvs1):
                f.write(struct.pack("<ffffffffff", p[0], p[1], p[2], n[0], n[1], n[2], uv0[0], uv0[1], uv1[0], uv1[1]))
        else:
            for p, n, uv in zip(positions, normals, uvs0):
                f.write(struct.pack("<ffffffff", p[0], p[1], p[2], n[0], n[1], n[2], uv[0], uv[1]))
        if indices:
            f.write(struct.pack("<" + "I" * len(indices), *indices))


def convert_texture(src_path, dst_png, max_dim=1024):
    os.makedirs(os.path.dirname(dst_png), exist_ok=True)
    cmd = ["convert", src_path]
    if max_dim and max_dim > 0:
        cmd += ["-resize", f"{max_dim}x{max_dim}>"]
    # Always normalize to sRGB so 1-channel grayscale JPG/PNG (e.g. pavimento.jpg) decodes identically on Desktop & Android GPUs!
    cmd += ["-colorspace", "sRGB", "-strip", dst_png]
    res = subprocess.run(cmd, capture_output=True)
    if res.returncode == 0:
        # Check for bogus all-zero DDS/TGA alpha channel OR 1-channel grayscale PNG:
        # - If image has an alpha channel whose max alpha is ~0 while RGB is non-zero (e.g. DXT1/DXT5 terrain_layer_r),
        #   strip alpha so shaders/materials never read black/transparent pixels!
        # - If image has no alpha channel (or alpha is uniform 1.0), export as clean 24-bit TrueColor PNG24.
        chk = subprocess.run(
            ["identify", "-format", "%[channels] %[fx:maxima] %[fx:minima.a] %[fx:maxima.a]", dst_png],
            capture_output=True, text=True
        )
        if chk.returncode == 0:
            toks = chk.stdout.strip().split()
            chans = toks[0].lower() if len(toks) >= 1 else ""
            has_a = ("a" in chans)
            try:
                max_rgb = float(toks[1]) if len(toks) >= 2 else 1.0
                min_a = float(toks[2]) if len(toks) >= 3 else 1.0
                max_a = float(toks[3]) if len(toks) >= 4 else 1.0
            except ValueError:
                max_rgb, min_a, max_a = 1.0, 1.0, 1.0
            bogus_zero_alpha = has_a and (max_a < 0.02) and (max_rgb > 0.04)
            opaque_alpha = has_a and (min_a > 0.99)
            is_gray_only = (not has_a) and ("gray" in chans)
            if bogus_zero_alpha or opaque_alpha or is_gray_only:
                subprocess.run(
                    ["convert", dst_png, "-alpha", "off", "-colorspace", "sRGB", "-type", "TrueColor", "PNG24:" + dst_png],
                    capture_output=True
                )
        return True
    try:
        from PIL import Image
        im = Image.open(src_path)
        if max_dim and max_dim > 0 and max(im.size) > max_dim:
            im.thumbnail((max_dim, max_dim), Image.LANCZOS)
        if im.mode == "L":
            im = im.convert("RGB")
        im.save(dst_png)
        return True
    except Exception:
        print(f"[WARN] Skipping unsupported texture format: {os.path.basename(src_path)}")
        return False


def find_sound_fuzzy(directory, filename):
    found = find_case_insensitive(directory, filename)
    if found:
        return found
    norm_target = re.sub(r"[_\-\s]+", "", filename.lower())
    for root, _dirs, files in os.walk(directory):
        for f in files:
            if re.sub(r"[_\-\s]+", "", f.lower()) == norm_target:
                return os.path.join(root, f)
    return None


def parse_soundscripts(src_dir):
    """Parse all *.soundscript files in src_dir into {name_lower: {...}}."""
    scripts = {}
    for path in sorted(glob.glob(os.path.join(src_dir, "**", "*.soundscript"), recursive=True)):
        lines = open(path, "r", errors="replace").read().splitlines()
        cur = None
        brace = 0
        for raw in lines:
            line = raw.strip()
            if not line or line.startswith("//") or line.startswith(";"):
                continue
            if "//" in line:
                line = line.split("//", 1)[0].strip()
            if not line:
                continue
            if cur is None:
                if line == "{":
                    continue
                name = line.split()[0].strip("{")
                cur = name.lower()
                scripts[cur] = {
                    "name": name,
                    "trigger_source": "",
                    "pitch_source": "",
                    "pitch_factors": [0.0, 1.0],
                    "gain_source": "",
                    "gain_factors": [0.2, 0.3],
                    "sounds": [],
                    "start_sound": None,
                }
                brace = line.count("{") - line.count("}")
                continue
            brace += line.count("{") - line.count("}")
            if line in ("{", "}"):
                if brace <= 0 and "}" in line:
                    cur = None
                continue
            toks = line.split()
            if len(toks) >= 2:
                k = toks[0].lower()
                if k == "trigger_source":
                    scripts[cur]["trigger_source"] = toks[1].lower()
                elif k == "pitch_source":
                    scripts[cur]["pitch_source"] = toks[1].lower()
                elif k == "gain_source":
                    scripts[cur]["gain_source"] = toks[1].lower()
                elif k == "pitch_factors" and len(toks) >= 3:
                    try:
                        scripts[cur]["pitch_factors"] = [float(toks[1]), float(toks[2])]
                    except ValueError:
                        pass
                elif k == "gain_factors" and len(toks) >= 3:
                    try:
                        scripts[cur]["gain_factors"] = [float(toks[1]), float(toks[2])]
                    except ValueError:
                        pass
                elif k == "sound" and len(toks) >= 3:
                    ref_p = 0.0 if toks[1].lower() == "unpitched" else float(toks[1])
                    scripts[cur]["sounds"].append({"ref_pitch": ref_p, "file": toks[2]})
                elif k == "start_sound" and len(toks) >= 3:
                    ref_p = 0.0 if toks[1].lower() == "unpitched" else float(toks[1])
                    scripts[cur]["start_sound"] = {"ref_pitch": ref_p, "file": toks[2]}
            if brace <= 0 and "}" in line:
                cur = None
    return scripts


def parse_ogre_materials(src_dir):
    """Parse all .material files in src_dir into {mat_name: {textures, anim_textures, diffuse, emissive, double_sided, alpha_cutout, alpha_blend, depth_write_off}}."""
    mats = {}
    for path in sorted(glob.glob(os.path.join(src_dir, "**", "*.material"), recursive=True)):
        text = open(path, "r", errors="replace").read()
        lines = text.splitlines()
        cur_mat = None
        brace_depth = 0
        pass_depth = -1
        pass_index = -1
        pass_additive = False
        tu_depth = -1
        tu_pending_tex = None
        tu_is_env = False
        tu_has_uv2 = False
        for raw in lines:
            line = raw.strip()
            if not line or line.startswith("//") or line.startswith("import "):
                continue
            if "//" in line:
                line = line.split("//", 1)[0].strip()
                if not line:
                    continue
            if cur_mat is None and line.startswith("material "):
                rest = line[len("material ") :].strip()
                if ":" in rest:
                    rest = rest.split(":", 1)[0].strip()
                if rest.endswith("{"):
                    rest = rest[:-1].strip()
                    brace_depth = 1
                else:
                    brace_depth = 0
                cur_mat = rest.strip('"')
                pass_depth = -1
                pass_index = -1
                pass_additive = False
                tu_depth = -1
                tu_pending_tex = None
                tu_is_env = False
                tu_has_uv2 = False
                if cur_mat not in mats:
                    mats[cur_mat] = {
                        "textures": [],
                        "anim_textures": [],
                        "diffuse": None,
                        "emissive": None,
                        "double_sided": False,
                        "alpha_cutout": False,
                        "alpha_blend": False,
                        "depth_write_off": False,
                    }
                continue
            if cur_mat is not None:
                prev_depth = brace_depth
                low = line.lower()
                if low == "pass" or low.startswith("pass ") or low.startswith("pass{"):
                    pass_index += 1
                    pass_depth = prev_depth + (1 if "{" in line else 0)
                    pass_additive = False
                elif low == "texture_unit" or low.startswith("texture_unit ") or low.startswith("texture_unit{"):
                    tu_depth = prev_depth + (1 if "{" in line else 0)
                    tu_pending_tex = None
                    tu_is_env = False
                    tu_has_uv2 = False

                brace_depth += line.count("{") - line.count("}")
                if pass_depth == prev_depth and "{" in line and (pass_index >= 0):
                    pass_depth = brace_depth
                if tu_depth == prev_depth and "{" in line and tu_depth >= 0:
                    tu_depth = brace_depth

                in_base_pass = (pass_index <= 0)
                if "scene_blend add" in low or "scene_blend colour_blend" in low:
                    pass_additive = True
                if "env_map" in low or low.startswith("cubic_texture "):
                    tu_is_env = True
                if low.startswith("tex_coord_set "):
                    toks = low.split()
                    if len(toks) >= 2 and toks[1] != "0":
                        tu_has_uv2 = True

                if low.startswith("set_texture_alias "):
                    toks = line.split()
                    if len(toks) >= 3:
                        alias_k = toks[1].lower()
                        tex = toks[2].strip('"')
                        if ("diffuse" in alias_k or "dif" in alias_k or alias_k == "albedo") and tex:
                            if tex not in mats[cur_mat]["textures"]:
                                mats[cur_mat]["textures"].insert(0, tex)
                elif low.startswith("anim_texture ") and in_base_pass and not pass_additive:
                    toks = line.split()
                    if len(toks) >= 3:
                        if len(toks) >= 4 and "." in toks[2]:
                            frames = [t.strip('"') for t in toks[1:-1] if "." in t]
                            if frames:
                                mats[cur_mat]["anim_textures"] = frames
                                if frames[0] not in mats[cur_mat]["textures"]:
                                    mats[cur_mat]["textures"].append(frames[0])
                        else:
                            base_tex = toks[1].strip('"')
                            stem, ext = os.path.splitext(base_tex)
                            t0 = f"{stem}_0{ext}"
                            t1 = f"{stem}_1{ext}"
                            mats[cur_mat]["anim_textures"] = [t0, t1]
                elif low.startswith("texture ") and in_base_pass and not pass_additive:
                    toks = line.split()
                    tex = toks[1].strip('"') if len(toks) >= 2 else ""
                    tlow = tex.lower()
                    if (
                        tex
                        and not tlow.startswith("none.")
                        and "normal" not in tlow
                        and "_nm." not in tlow
                        and "env." not in tlow
                        and "envmap" not in tlow
                        and "fresnel" not in tlow
                        and "reflection" not in tlow
                        and "cielo." not in tlow
                    ):
                        if tu_depth >= 0:
                            tu_pending_tex = tex
                        elif tex not in mats[cur_mat]["textures"]:
                            mats[cur_mat]["textures"].append(tex)
                elif low.startswith("diffuse ") and in_base_pass and not pass_additive:
                    toks = line.split()[1:]
                    try:
                        vals = [float(x) for x in toks[:4]]
                        if len(vals) == 3:
                            vals.append(1.0)
                        if len(vals) >= 4:
                            mats[cur_mat]["diffuse"] = vals[:4]
                    except ValueError:
                        pass
                elif low.startswith("emissive ") and in_base_pass:
                    toks = line.split()[1:]
                    try:
                        vals = [float(x) for x in toks[:3]]
                        if len(vals) >= 3:
                            mats[cur_mat]["emissive"] = vals[:3]
                    except ValueError:
                        pass
                elif ("cull_hardware none" in low or "cull_software none" in low) and in_base_pass:
                    mats[cur_mat]["double_sided"] = True
                elif "alpha_rejection" in low and in_base_pass and not pass_additive:
                    if "greater 0" not in low:
                        mats[cur_mat]["alpha_cutout"] = True
                elif "scene_blend alpha_blend" in low and in_base_pass and not pass_additive:
                    mats[cur_mat]["alpha_blend"] = True
                elif "depth_write off" in low and in_base_pass and not pass_additive:
                    mats[cur_mat]["depth_write_off"] = True

                # Commit texture_unit when closing its brace (skip env_map / sky-reflection units!)
                if tu_depth >= 0 and brace_depth < tu_depth:
                    if tu_pending_tex and not tu_is_env and in_base_pass and not pass_additive:
                        # Only append a second texture as AO if it's genuinely UV2 or AO/lightmap, never an env reflection!
                        if len(mats[cur_mat]["textures"]) == 0 or tu_has_uv2 or any(k in tu_pending_tex.lower() for k in ("ao", "shadow", "lightmap", "occl")):
                            if tu_pending_tex not in mats[cur_mat]["textures"]:
                                mats[cur_mat]["textures"].append(tu_pending_tex)
                    tu_depth = -1
                    tu_pending_tex = None
                    tu_is_env = False
                    tu_has_uv2 = False

                if pass_depth >= 0 and brace_depth < pass_depth:
                    pass_depth = -1
                    pass_additive = False

                if brace_depth <= 0 and "}" in line:
                    mlow = cur_mat.lower()
                    if mats[cur_mat]["alpha_cutout"] and mats[cur_mat]["alpha_blend"]:
                        if not any(k in mlow for k in ("glass", "window", "windshield", "invis", "trans", "shadow")):
                            mats[cur_mat]["alpha_blend"] = False
                    cur_mat = None
                    brace_depth = 0
                    pass_depth = -1
                    pass_index = -1
                    pass_additive = False
                    tu_depth = -1
                    tu_pending_tex = None
                    tu_is_env = False
                    tu_has_uv2 = False
    return mats


def parse_odef(odef_path):
    """Parse RoR .odef file into visual mesh, scale, standard flag, collision meshes, and spawn/shop event flag."""
    lines = [l.strip() for l in open(odef_path, "r", errors="replace").read().splitlines()]
    non_empty = [l for l in lines if l and not l.startswith("//") and not l.startswith(";")]
    if not non_empty:
        return None
    visual_mesh = non_empty[0]
    scale = [1.0, 1.0, 1.0]
    if len(non_empty) >= 2:
        parts = [p.strip() for p in re.split(r"[,\s]+", non_empty[1]) if p.strip()]
        if len(parts) >= 3:
            try:
                scale = [float(parts[0]), float(parts[1]), float(parts[2])]
            except ValueError:
                pass

    mode_standard = False
    is_ror_spawner = False
    col_meshes = []
    in_mesh = False
    cur_col_mesh = None
    cur_col_gm = "concrete"

    for line in non_empty[2:]:
        low = line.lower()
        if low == "standard":
            mode_standard = True
        elif low.startswith("event ") and ("spawnzone" in low or "shoptruck" in low or "shop" in low):
            is_ror_spawner = True
        elif low == "beginmesh":
            in_mesh = True
            cur_col_mesh = None
            cur_col_gm = "concrete"
        elif low == "endmesh":
            if in_mesh and cur_col_mesh:
                col_meshes.append({"mesh": cur_col_mesh, "ground_model": cur_col_gm})
            in_mesh = False
        elif in_mesh and low.startswith("mesh "):
            cur_col_mesh = line.split(None, 1)[1].strip()
        elif in_mesh and low.startswith("stdfriction "):
            cur_col_gm = line.split(None, 1)[1].strip().lower()

    return {
        "visual_mesh": visual_mesh,
        "scale": scale,
        "mode_standard": mode_standard,
        "is_ror_spawner": is_ror_spawner,
        "collision_meshes": col_meshes,
    }


def extract_if_zip(src):
    if os.path.isfile(src) and zipfile.is_zipfile(src):
        tmp = tempfile.mkdtemp(prefix="ror_import_")
        with zipfile.ZipFile(src, "r") as zf:
            zf.extractall(tmp)
        return tmp, True
    return src, False


def _guess_ground_model_from_tex(tex_name):
    low = tex_name.lower()
    if "sand" in low:
        return "sand"
    if "cracked" in low or "gravel" in low or "trail" in low:
        return "gravel"
    if "dirt" in low or "earth" in low or "soil" in low:
        return "dirt"
    if "grass" in low or "leaf" in low or "leaves" in low:
        return "grass"
    if "mud" in low:
        return "mud"
    if "asphalt" in low or "road" in low:
        return "asphalt"
    if "cobble" in low or "stone" in low or "rock" in low:
        return "rock"
    return "sand"


def import_terrain(src, dst_dir, custom_id=None, strip_ror_garages=True, strip_checkpoints_only=False):
    src_dir, is_tmp = extract_if_zip(src)
    try:
        terrn_files = glob.glob(os.path.join(src_dir, "**", "*.terrn2"), recursive=True)
        if not terrn_files:
            raise FileNotFoundError(f"No .terrn2 file found in {src}")
        terrn_path = terrn_files[0]
        terrn_root = os.path.dirname(terrn_path)

        # Parse .terrn2
        name = os.path.splitext(os.path.basename(terrn_path))[0]
        author = ""
        geom_cfg = ""
        traction_cfg = ""
        start_pos = [256.0, 5.0, 256.0]
        gravity = -9.81
        has_water = False
        water_line = 0.0
        tobj_files = []
        section = ""
        for raw in open(terrn_path, "r", errors="replace"):
            line = raw.strip()
            if not line or line.startswith("//") or line.startswith(";") or line.startswith("#"):
                continue
            if line.startswith("[") and line.endswith("]"):
                section = line[1:-1].strip().lower()
                continue
            if "=" in line:
                k, v = [s.strip() for s in line.split("=", 1)]
                kl = k.lower()
                if section == "general":
                    if kl == "name":
                        name = v
                    elif kl == "geometryconfig":
                        geom_cfg = v
                    elif kl == "tractionmap":
                        traction_cfg = v
                    elif kl == "startposition":
                        sp = [float(x) for x in re.split(r"[,\s]+", v) if x]
                        if len(sp) >= 3:
                            start_pos = sp[:3]
                    elif kl == "gravity":
                        gravity = float(v)
                    elif kl == "water":
                        has_water = v.strip().lower() in ("1", "true", "yes")
                    elif kl == "waterline":
                        try:
                            water_line = float(v)
                        except ValueError:
                            pass
                elif section == "authors" and kl == "terrain" and not author:
                    author = v
                elif section == "objects":
                    if k.lower().endswith(".tobj"):
                        tobj_files.append(k)

        # Parse .otc & page .otc (supports both PNG heightmaps and 16-bit .raw + multi-layer splat!)
        world_x, world_y, world_z = 512.0, 1.0, 512.0
        heightmap_file = ""
        raw_hm_size = 0
        raw_hm_bpp = 2
        page_file = ""
        if geom_cfg:
            otc_path = find_case_insensitive(terrn_root, geom_cfg)
            if otc_path:
                for raw in open(otc_path, "r", errors="replace"):
                    line = raw.strip()
                    if not line or line.startswith("#") or line.startswith("//") or "=" not in line:
                        continue
                    k, v = [s.strip() for s in line.split("=", 1)]
                    kl = k.lower()
                    if k == "WorldSizeX":
                        world_x = float(v)
                    elif k == "WorldSizeY":
                        world_y = float(v)
                    elif k == "WorldSizeZ":
                        world_z = float(v)
                    elif kl == "heightmapimage.0.0":
                        heightmap_file = v
                    elif kl == "heightmap.0.0.raw.size" or kl == "pagesize":
                        if raw_hm_size == 0:
                            raw_hm_size = int(v)
                    elif kl == "heightmap.0.0.raw.bpp":
                        raw_hm_bpp = int(v)
                    elif kl == "pagefileformat":
                        page_file = v.replace("{X}", "0").replace("{Z}", "0").replace("{x}", "0").replace("{z}", "0")

        # Parse page-0-0.otc for raw/png heightmap filename & terrain splat layers
        base_layer = None
        splat_layers = []
        if page_file:
            page_path = find_case_insensitive(terrn_root, page_file)
            if page_path:
                plines = [
                    l.strip() for l in open(page_path, "r", errors="replace").read().splitlines()
                    if l.strip() and not l.strip().startswith(";") and not l.strip().startswith("//")
                ]
                if plines:
                    if not heightmap_file and (plines[0].lower().endswith(".raw") or plines[0].lower().endswith(".png")):
                        heightmap_file = plines[0]
                    for sl in plines[2:]:
                        sparts = [p.strip() for p in sl.split(",")]
                        if len(sparts) >= 2:
                            try:
                                tile_m = float(sparts[0])
                            except ValueError:
                                tile_m = 8.0
                            if len(sparts) < 5:
                                if base_layer is None:
                                    base_layer = {"tile_m": tile_m, "diffuse": sparts[1]}
                            else:
                                splat_layers.append({
                                    "tile_m": tile_m,
                                    "diffuse": sparts[1],
                                    "blendmap": sparts[3],
                                    "channel": sparts[4].upper()[:1],
                                })

        # Parse .material files
        raw_mats = parse_ogre_materials(terrn_root)

        mesh_dst = os.path.join(dst_dir, "meshes")
        tex_dst = os.path.join(dst_dir, "textures")
        os.makedirs(mesh_dst, exist_ok=True)
        os.makedirs(tex_dst, exist_ok=True)

        # Export heightmap (16-bit .r16 for .raw OR high-res PNG heightmaps for 1mm smooth roads!)
        heightmap_rel = ""
        heightmap_r16_rel = ""
        heightmap_size = [0, 0]
        hm_grid_vals = None
        if heightmap_file:
            hm_src = find_case_insensitive(terrn_root, heightmap_file)
            if hm_src:
                if hm_src.lower().endswith(".raw") and raw_hm_bpp == 2:
                    raw_bytes = open(hm_src, "rb").read()
                    n_samples = len(raw_bytes) // 2
                    side = raw_hm_size if raw_hm_size * raw_hm_size == n_samples else int(round(n_samples ** 0.5))
                    if side > 513 and (side - 1) % 2 == 0:
                        vals = struct.unpack(f"<{side * side}H", raw_bytes)
                        new_side = (side - 1) // 2 + 1
                        out_vals = [vals[(iz * 2) * side + (ix * 2)] for iz in range(new_side) for ix in range(new_side)]
                        open(os.path.join(dst_dir, "heightmap.r16"), "wb").write(
                            struct.pack(f"<{new_side * new_side}H", *out_vals)
                        )
                        heightmap_r16_rel = "heightmap.r16"
                        heightmap_size = [new_side, new_side]
                        hm_grid_vals = (new_side, out_vals)
                        print(f"[HEIGHTMAP] {heightmap_file} ({side}x{side} 16-bit) -> heightmap.r16 ({new_side}x{new_side})")
                    else:
                        shutil.copyfile(hm_src, os.path.join(dst_dir, "heightmap.r16"))
                        heightmap_r16_rel = "heightmap.r16"
                        heightmap_size = [side, side]
                        hm_grid_vals = (side, struct.unpack(f"<{side * side}H", raw_bytes))
                        print(f"[HEIGHTMAP] {heightmap_file} -> heightmap.r16 ({side}x{side})")
                elif world_y > 2.0:
                    # Convert PNG heightmap (often 16-bit grayscale like Auriga 31-heightmap.png!) directly to compact 513x513 heightmap.r16!
                    new_side = 513
                    raw16 = subprocess.run(
                        ["convert", hm_src, "-colorspace", "Gray", "-resize", f"{new_side}x{new_side}!", "-depth", "16", "-endian", "LSB", "gray:-"],
                        capture_output=True, check=True
                    ).stdout
                    open(os.path.join(dst_dir, "heightmap.r16"), "wb").write(raw16)
                    heightmap_r16_rel = "heightmap.r16"
                    heightmap_size = [new_side, new_side]
                    hm_grid_vals = (new_side, struct.unpack(f"<{new_side * new_side}H", raw16))
                    print(f"[HEIGHTMAP] {heightmap_file} (PNG -> 16-bit r16) -> heightmap.r16 ({new_side}x{new_side})")
                else:
                    hm_dst = os.path.join(dst_dir, "heightmap.png")
                    convert_texture(hm_src, hm_dst, max_dim=0)
                    heightmap_rel = "heightmap.png"

        # Export terrain splatting textures + bake O(1) 256x256 groundmap.raw for real per-pixel RoR ground_models!
        terrain_splat_out = {}
        ground_map_rel = ""
        ground_map_size = [0, 0]
        ground_palette = []
        if splat_layers:
            # Separate optional shadow overlay layer from material layers
            shadow_layer = None
            mat_layers = []
            for sl in splat_layers:
                if "shadow" in sl["diffuse"].lower() or "shadow" in sl["blendmap"].lower():
                    shadow_layer = sl
                else:
                    mat_layers.append(sl)

            distinct_blends = list(dict.fromkeys(sl["blendmap"].lower() for sl in mat_layers))
            if len(distinct_blends) == 1 and base_layer is None:
                # Single RGB blendmap (e.g. Wild West)
                blend_src = find_case_insensitive(terrn_root, mat_layers[0]["blendmap"])
                if blend_src:
                    convert_texture(blend_src, os.path.join(tex_dst, "terrain_splat_mask.png"), max_dim=512)
                    terrain_splat_out["mask"] = "terrain_splat_mask.png"
                    terrain_splat_out["desert_tint"] = True
                    ch_to_gm = {"R": "sand", "G": "gravel", "B": "rock"}
                    for sl in mat_layers:
                        ch = sl["channel"]
                        dsrc = find_case_insensitive(terrn_root, sl["diffuse"])
                        if dsrc:
                            out_tex = f"terrain_layer_{ch.lower()}.png"
                            convert_texture(dsrc, os.path.join(tex_dst, out_tex), max_dim=512)
                            terrain_splat_out[f"layer_{ch.lower()}"] = out_tex
                            terrain_splat_out[f"tile_{ch.lower()}"] = sl["tile_m"]
                            ch_to_gm[ch] = _guess_ground_model_from_tex(sl["diffuse"])
                    for cand in glob.glob(os.path.join(terrn_root, "*Map.dds")) + glob.glob(os.path.join(terrn_root, "*map.png")):
                        convert_texture(cand, os.path.join(tex_dst, "terrain_macro.png"), max_dim=1024)
                        terrain_splat_out["macro"] = "terrain_macro.png"
                        break
                    gm_w, gm_h = 256, 256
                    ground_palette = [ch_to_gm["R"], ch_to_gm["G"], ch_to_gm["B"]]
                    rgb_raw = subprocess.run(
                        ["convert", blend_src, "-resize", f"{gm_w}x{gm_h}!", "-depth", "8", "rgb:-"],
                        capture_output=True, check=True
                    ).stdout
                    gm_bytes = bytearray(gm_w * gm_h)
                    for idx in range(gm_w * gm_h):
                        r, g, b = rgb_raw[idx * 3], rgb_raw[idx * 3 + 1], rgb_raw[idx * 3 + 2]
                        if b >= r and b >= g and b > 48:
                            gm_bytes[idx] = 2
                        elif g >= r and g >= b and g > 48:
                            gm_bytes[idx] = 1
                        else:
                            gm_bytes[idx] = 0
                    open(os.path.join(dst_dir, "groundmap.raw"), "wb").write(gm_bytes)
                    ground_map_rel = "groundmap.raw"
                    ground_map_size = [gm_w, gm_h]
                    print(f"[GROUNDMAP] Baked {gm_w}x{gm_h} surface map -> groundmap.raw palette={ground_palette}")
            else:
                # Multi-blendmap layered terrain (e.g. Auriga Proving Grounds: asphalt + grass + gravel/rock/sand + shadow!)
                # Pick R = asphalt (or last layer), G = grass (or 2nd-to-last), B = base/gravel layer!
                layer_r = next((sl for sl in reversed(mat_layers) if "asphalt" in sl["diffuse"].lower() or "road" in sl["diffuse"].lower()), mat_layers[-1])
                layer_g = next((sl for sl in reversed(mat_layers) if sl is not layer_r and ("grass" in sl["diffuse"].lower() or "dirt" in sl["diffuse"].lower())), mat_layers[0])
                layer_b = base_layer or next((sl for sl in mat_layers if sl is not layer_r and sl is not layer_g), mat_layers[0])

                msz = 512
                def read_channel_mask(layer_def):
                    bsrc = find_case_insensitive(terrn_root, layer_def.get("blendmap", ""))
                    if not bsrc:
                        return bytes([0] * (msz * msz))
                    ch_idx = {"R": 0, "G": 1, "B": 2}.get(layer_def.get("channel", "R"), 0)
                    raw_rgb = subprocess.run(
                        ["convert", bsrc, "-resize", f"{msz}x{msz}!", "-depth", "8", "rgb:-"],
                        capture_output=True, check=True
                    ).stdout
                    return bytes(raw_rgb[i * 3 + ch_idx] for i in range(msz * msz))

                mr = read_channel_mask(layer_r)
                mg = read_channel_mask(layer_g)
                comp_rgb = bytearray(msz * msz * 3)
                for i in range(msz * msz):
                    rv = mr[i]
                    gv = int(mg[i] * (255 - rv) / 255)
                    bv = max(0, 255 - rv - gv)
                    comp_rgb[i * 3] = rv
                    comp_rgb[i * 3 + 1] = gv
                    comp_rgb[i * 3 + 2] = bv
                subprocess.run(
                    ["convert", "-size", f"{msz}x{msz}", "-depth", "8", "rgb:-", os.path.join(tex_dst, "terrain_splat_mask.png")],
                    input=bytes(comp_rgb), check=True
                )
                terrain_splat_out["mask"] = "terrain_splat_mask.png"
                terrain_splat_out["desert_tint"] = False
                for ch_name, ldef in [("r", layer_r), ("g", layer_g), ("b", layer_b)]:
                    dsrc = find_case_insensitive(terrn_root, ldef["diffuse"])
                    if dsrc:
                        out_tex = f"terrain_layer_{ch_name}.png"
                        convert_texture(dsrc, os.path.join(tex_dst, out_tex), max_dim=512)
                        terrain_splat_out[f"layer_{ch_name}"] = out_tex
                        terrain_splat_out[f"tile_{ch_name}"] = ldef["tile_m"]
                if shadow_layer:
                    sh_src = find_case_insensitive(terrn_root, shadow_layer["blendmap"])
                    if sh_src:
                        # Invert RoR shadow mask (white=shadow) into standard multiplicative lightmap (white=lit, dark=shadow)
                        subprocess.run(
                            ["convert", sh_src, "-resize", "1024x1024>", "-negate", "-level", "0%,100%,1.0", "-evaluate", "multiply", "0.45", "-evaluate", "add", "55%", os.path.join(tex_dst, "terrain_macro.png")],
                            check=True
                        )
                        terrain_splat_out["macro"] = "terrain_macro.png"
        elif base_layer is not None:
            # Single base-layer terrain (e.g. NeoQueretaro flat 5000x5000m city over tiled grass.dds)
            dsrc = find_case_insensitive(terrn_root, base_layer["diffuse"])
            if dsrc:
                convert_texture(dsrc, os.path.join(tex_dst, "terrain_layer_r.png"), max_dim=512)
                subprocess.run(
                    ["convert", "-size", "4x4", "xc:#ff0000", os.path.join(tex_dst, "terrain_splat_mask.png")],
                    check=True
                )
                terrain_splat_out = {
                    "mask": "terrain_splat_mask.png",
                    "desert_tint": False,
                    "layer_r": "terrain_layer_r.png",
                    "tile_r": float(base_layer.get("tile_m", 8.0)),
                    "layer_g": "terrain_layer_r.png",
                    "tile_g": float(base_layer.get("tile_m", 8.0)),
                    "layer_b": "terrain_layer_r.png",
                    "tile_b": float(base_layer.get("tile_m", 8.0)),
                }

        # If terrain provides an explicit RoR TractionMap (e.g. 31-landuse.cfg + 31-traction.png), bake exact per-pixel groundmap.raw!
        if traction_cfg:
            lcfg_path = find_case_insensitive(terrn_root, traction_cfg)
            if lcfg_path:
                tmap_img = ""
                default_gm = "gravel"
                color_to_gm = {}
                for raw in open(lcfg_path, "r", errors="replace"):
                    line = raw.strip()
                    if not line or line.startswith("#") or line.startswith(";") or "=" not in line:
                        continue
                    k, v = [s.strip() for s in line.split("=", 1)]
                    kl = k.lower()
                    if kl == "texture":
                        tmap_img = v
                    elif kl == "defaultuse":
                        default_gm = v.lower()
                    elif kl.startswith("0x") and len(kl) >= 8:
                        hx = kl[-6:]
                        try:
                            rgb_t = (int(hx[0:2], 16), int(hx[2:4], 16), int(hx[4:6], 16))
                            color_to_gm[rgb_t] = v.lower()
                        except ValueError:
                            pass
                timg_src = find_case_insensitive(terrn_root, tmap_img) if tmap_img else None
                if timg_src and color_to_gm:
                    gm_w, gm_h = 256, 256
                    pal = [default_gm]
                    for gm_n in color_to_gm.values():
                        if gm_n not in pal:
                            pal.append(gm_n)
                    pal_idx = {n: i for i, n in enumerate(pal)}
                    rgb_raw = subprocess.run(
                        ["convert", timg_src, "-filter", "Point", "-resize", f"{gm_w}x{gm_h}!", "-depth", "8", "rgb:-"],
                        capture_output=True, check=True
                    ).stdout
                    gm_bytes = bytearray(gm_w * gm_h)
                    for idx in range(gm_w * gm_h):
                        c = (rgb_raw[idx * 3], rgb_raw[idx * 3 + 1], rgb_raw[idx * 3 + 2])
                        best_gm = color_to_gm.get(c, default_gm)
                        gm_bytes[idx] = pal_idx.get(best_gm, 0)
                    open(os.path.join(dst_dir, "groundmap.raw"), "wb").write(gm_bytes)
                    ground_map_rel = "groundmap.raw"
                    ground_map_size = [gm_w, gm_h]
                    ground_palette = pal
                    print(f"[GROUNDMAP] Baked {gm_w}x{gm_h} traction map from {tmap_img} -> palette={ground_palette}")

        # Convert preview image (*-mini.dds / *-mini.png / *.jpg)
        preview_rel = ""
        for pat in ["*-mini.png", "*-mini.dds", "*.jpg", "*.jpeg"]:
            matches = glob.glob(os.path.join(terrn_root, pat))
            if matches:
                convert_texture(matches[0], os.path.join(dst_dir, "preview.png"), max_dim=640)
                preview_rel = "preview.png"
                break

        # Parse .tobj files & convert all referenced .odef meshes + textures
        objects_out = []
        stripped_count = 0
        converted_meshes = {}
        converted_textures = {}
        materials_out = {}

        def register_terrain_mat(mat_name):
            if not mat_name or mat_name in materials_out:
                return
            m_info = raw_mats.get(mat_name, {})
            if not m_info:
                ml = mat_name.lower()
                for rk, rv in raw_mats.items():
                    if rk.lower() == ml:
                        m_info = rv
                        break
            tex_list = []
            for tname in m_info.get("textures", []):
                tkey = tname.lower()
                if tkey not in converted_textures:
                    tsrc = find_case_insensitive(terrn_root, tname)
                    if tsrc:
                        tstem = os.path.splitext(os.path.basename(tsrc))[0]
                        tout = tstem + ".png"
                        if convert_texture(tsrc, os.path.join(tex_dst, tout), max_dim=512):
                            converted_textures[tkey] = tout
                if tkey in converted_textures:
                    tex_list.append(converted_textures[tkey])
            if not tex_list and "/" in mat_name:
                for seg in reversed(mat_name.split("/")):
                    if "." in seg:
                        tsrc = find_case_insensitive(terrn_root, seg)
                        if tsrc:
                            tstem = os.path.splitext(os.path.basename(tsrc))[0]
                            tout = tstem + ".png"
                            if seg.lower() not in converted_textures:
                                if convert_texture(tsrc, os.path.join(tex_dst, tout), max_dim=512):
                                    converted_textures[seg.lower()] = tout
                            if seg.lower() in converted_textures:
                                tex_list.append(converted_textures[seg.lower()])
                                break
            ml_n = mat_name.lower()
            is_twoside = bool(m_info.get("double_sided", False)) or ("twoside" in ml_n)
            is_cutout = bool(m_info.get("alpha_cutout", False)) or (ml_n.startswith("alpha/"))
            is_blend = bool(m_info.get("alpha_blend", False))
            if is_cutout and is_blend and not any(k in ml_n for k in ("shadow", "water", "glass", "chain")):
                is_blend = False
            mat_entry = {
                "albedo": tex_list[0] if len(tex_list) >= 1 else "",
                "ao": tex_list[1] if len(tex_list) >= 2 else "",
                "double_sided": is_twoside,
                "alpha_cutout": is_cutout,
                "alpha_blend": is_blend,
                "depth_write_off": bool(m_info.get("depth_write_off", False)),
            }
            if m_info.get("diffuse") is not None:
                mat_entry["diffuse"] = m_info["diffuse"]
            elif not mat_entry["albedo"]:
                # Sensible realistic defaults for untextured SketchUp/Ogre materials missing a diffuse directive
                if "concreto" in ml_n or "concrete" in ml_n:
                    mat_entry["diffuse"] = [0.54, 0.54, 0.53, 1.0]
                elif "cromo" in ml_n or "chrome" in ml_n or "metal" in ml_n:
                    mat_entry["diffuse"] = [0.64, 0.66, 0.69, 1.0]
                elif "parabus" in ml_n:
                    mat_entry["diffuse"] = [0.38, 0.42, 0.46, 1.0]
                elif "blue" in ml_n or "azul" in ml_n:
                    mat_entry["diffuse"] = [0.30, 0.42, 0.58, 1.0]
                else:
                    mat_entry["diffuse"] = [0.52, 0.52, 0.52, 1.0]
            if m_info.get("emissive") is not None:
                mat_entry["emissive"] = m_info["emissive"]
            materials_out[mat_name] = mat_entry

        def ensure_mesh(mesh_name, preserve_submeshes=True):
            key = (mesh_name.lower(), bool(preserve_submeshes))
            if key in converted_meshes:
                return converted_meshes[key]
            mpath = find_case_insensitive(terrn_root, mesh_name)
            if not mpath:
                print(f"[WARN] Missing mesh: {mesh_name}")
                return None
            submeshes = parse_ogre_mesh(mpath)
            stem = os.path.splitext(os.path.basename(mpath))[0]
            # Use official _clod_50 low-poly LOD for ultra-high-instance street furniture (streetlights/bus stops)
            # ONLY when the _clod_50 preserves 100% of the submesh materials (never drops traffic-light poles!).
            low_s = stem.lower()
            if preserve_submeshes and any(k in low_s for k in ("luminaria", "parabus")):
                clod_path = find_case_insensitive(terrn_root, stem + "_clod_50.mesh")
                if clod_path:
                    c_subs = parse_ogre_mesh(clod_path)
                    orig_mats = {s[0].lower() for s in submeshes}
                    clod_mats = {s[0].lower() for s in c_subs}
                    if c_subs and clod_mats == orig_mats:
                        submeshes = c_subs
            out_file = stem + ".rormesh"
            write_rormesh(os.path.join(mesh_dst, out_file), submeshes, preserve_submeshes=preserve_submeshes)
            mat_name = submeshes[0][0] if submeshes else ""
            for sm in submeshes:
                register_terrain_mat(sm[0])
            res = {"file": out_file, "material": mat_name}
            converted_meshes[key] = res
            print(f"[TERRAIN MESH] {mesh_name:28s} -> {out_file:30s} mat={mat_name} subs={len(submeshes)}")
            return res

        ROR_GARAGE_KEYWORDS = ("hangar", "load-spawner", "spawner", "checkpoint", "shoproad")
        CHECKPOINT_KEYWORDS = ("checkpoint", "trigger", "chp-")
        for tobj_name in tobj_files:
            tobj_path = find_case_insensitive(terrn_root, tobj_name)
            if not tobj_path:
                continue
            for raw in open(tobj_path, "r", errors="replace"):
                line = raw.strip()
                if not line or line.startswith("//") or line.startswith(";"):
                    continue
                if line.lower().startswith("trees ") and hm_grid_vals is not None:
                    # Scatter optimized MultiMesh trees from density map (e.g. Auriga 31-vegetation.tobj)
                    tparts = [p.strip() for p in line[6:].split(",")]
                    if len(tparts) >= 8:
                        rest_toks = tparts[7].split()
                        t_mesh_name = rest_toks[0] if len(rest_toks) >= 1 else ""
                        t_dens_name = rest_toks[2] if len(rest_toks) >= 3 else ""
                        t_vis = ensure_mesh(t_mesh_name) if t_mesh_name else None
                        t_dens_src = find_case_insensitive(terrn_root, t_dens_name) if t_dens_name else None
                        if t_vis and t_dens_src:
                            grid_n = 40
                            dens_raw = subprocess.run(
                                ["convert", t_dens_src, "-resize", f"{grid_n}x{grid_n}!", "-depth", "8", "rgb:-"],
                                capture_output=True, check=True
                            ).stdout
                            hm_side, hm_vals = hm_grid_vals
                            t_cnt = 0
                            for gz in range(grid_n):
                                for gx in range(grid_n):
                                    bi = (gz * grid_n + gx) * 3
                                    dv = max(dens_raw[bi], dens_raw[bi + 1], dens_raw[bi + 2])
                                    if dv > 25 and t_cnt < 240:
                                        wx = (gx + 0.5) / grid_n * world_x
                                        wz = (gz + 0.5) / grid_n * world_z
                                        hx = min(hm_side - 1, max(0, int(wx / world_x * (hm_side - 1))))
                                        hz = min(hm_side - 1, max(0, int(wz / world_z * (hm_side - 1))))
                                        wy = (hm_vals[hz * hm_side + hx] / 65535.0) * world_y
                                        yaw = float(((gx * 73 + gz * 137) % 360))
                                        sc = 0.85 + float(((gx * 31 + gz * 17) % 70)) * 0.01
                                        objects_out.append({
                                            "name": "TreePaged_" + str(t_cnt),
                                            "pos": [round(wx, 2), round(wy - 0.15, 2), round(wz, 2)],
                                            "rot": [0.0, yaw, 0.0],
                                            "scale": [round(sc, 2), round(sc, 2), round(sc, 2)],
                                            "mode_standard": True,
                                            "visual_mesh": t_vis["file"],
                                            "material": t_vis["material"],
                                            "collision_meshes": [],
                                        })
                                        t_cnt += 1
                            print(f"[TREES] Placed {t_cnt} batched MultiMesh trees from {t_dens_name}")
                    continue
                parts = [p.strip() for p in line.split(",")]
                if len(parts) < 7:
                    continue
                try:
                    px, py, pz = float(parts[0]), float(parts[1]), float(parts[2])
                    rx, ry, rz = float(parts[3]), float(parts[4]), float(parts[5])
                except ValueError:
                    continue
                odef_name = parts[6].split()[0].strip()
                low_name = odef_name.lower()
                if strip_checkpoints_only:
                    if any(k in low_name for k in CHECKPOINT_KEYWORDS):
                        stripped_count += 1
                        continue
                elif strip_ror_garages and any(k in low_name for k in ROR_GARAGE_KEYWORDS):
                    stripped_count += 1
                    continue
                odef_path = find_case_insensitive(terrn_root, odef_name + ".odef")
                if not odef_path:
                    continue
                odef = parse_odef(odef_path)
                if not odef:
                    continue
                if strip_ror_garages and not strip_checkpoints_only and odef.get("is_ror_spawner", False):
                    stripped_count += 1
                    continue
                vis_info = None
                if odef["visual_mesh"].lower() != "none":
                    vis_info = ensure_mesh(odef["visual_mesh"])
                col_list = []
                for cm in odef["collision_meshes"]:
                    cinfo = ensure_mesh(cm["mesh"])
                    if cinfo:
                        gm = cm["ground_model"]
                        if "road" in low_name or "bridge" in low_name or "asphalt" in low_name or "parking" in low_name or "pave" in low_name:
                            gm = "asphalt"
                        elif "boulder" in low_name or "ledge" in low_name or "arch" in low_name or "mound" in low_name or "rock" in low_name:
                            gm = "rock"
                        col_list.append({"file": cinfo["file"], "ground_model": gm})
                objects_out.append({
                    "name": odef_name,
                    "pos": [px, py, pz],
                    "rot": [rx, ry, rz],
                    "scale": odef["scale"],
                    "mode_standard": odef["mode_standard"],
                    "visual_mesh": vis_info["file"] if vis_info else "",
                    "material": vis_info["material"] if vis_info else "",
                    "collision_meshes": col_list,
                })

        tid = custom_id or os.path.basename(os.path.normpath(dst_dir))
        manifest = {
            "id": tid,
            "name": name,
            "author": author or "Community",
            "description": f"{int(world_x)}x{int(world_z)}m terrain with {len(objects_out)} static objects",
            "type": "terrn2",
            "world_size": [world_x, world_y, world_z],
            "start_pos": start_pos,
            "gravity": gravity,
            "has_water": has_water,
            "water_line": water_line,
            "heightmap": heightmap_rel,
            "heightmap_r16": heightmap_r16_rel,
            "heightmap_size": heightmap_size,
            "ground_map": ground_map_rel,
            "ground_map_size": ground_map_size,
            "ground_palette": ground_palette,
            "terrain_splat": terrain_splat_out,
            "preview": preview_rel,
            "materials": materials_out,
            "objects": objects_out,
        }
        with open(os.path.join(dst_dir, "terrain.json"), "w", encoding="utf-8") as f:
            json.dump(manifest, f, indent=2)
        print(f"[OK] Imported terrain '{name}' -> {dst_dir}/terrain.json ({len(objects_out)} objects, {stripped_count} RoR garages/checkpoints stripped, {len(converted_textures)} textures)")
    finally:
        if is_tmp:
            shutil.rmtree(src_dir, ignore_errors=True)


def parse_truck_metadata(truck_path):
    """Extract metadata and referenced meshes/textures from any .truck/.car file."""
    lines = open(truck_path, "r", errors="replace").read().splitlines()
    title = os.path.splitext(os.path.basename(truck_path))[0]
    for l in lines:
        s = l.strip()
        if s and not s.startswith(";"):
            title = s
            break

    section = ""
    meshes = []
    textures = []
    wheel_band_materials = []
    dry_mass = 0.0
    load_mass = 0.0
    minimass = 50.0
    wheel_mass_sum = 0.0
    min_rpm = 800.0
    max_rpm = 5500.0
    idle_rpm = 800.0
    torque = 0.0
    diff_ratio = 3.5
    top_gear = 1.0
    gears = 0
    engine_type = "Gasoline"
    has_flex = False
    node_positions = {}
    node_count = 0
    node_explicit_mass = 0.0
    beam_count = 0
    wheel_radii = []
    all_wheel_pts = []
    propulsed_xs = []
    axle_driven_nodes = []
    cam_nodes = None
    command_pairs = set()
    sound_sources = []

    for raw in lines:
        line = raw.strip()
        if not line or line.startswith(";") or line.startswith("//"):
            continue
        if ";" in line:
            line = line.split(";", 1)[0].strip()
        if not line:
            continue
        tok = re.split(r"[,\s]+", line)[0].lower()
        if tok == "minimass":
            mtoks = re.split(r"[,\s]+", line)
            if len(mtoks) >= 2:
                try:
                    minimass = float(mtoks[1])
                except ValueError:
                    pass
            else:
                section = "minimass"
            continue
        if tok in {
            "globals", "engine", "engoption", "engturbo", "torquecurve", "brakes",
            "antilockbrakes", "anti_lock_brakes", "tractioncontrol", "traction_control",
            "disabledefaultsounds", "soundsources", "soundsources2",
            "managedmaterials", "flexbodies", "props",
            "meshwheels", "meshwheels2", "flexbodywheels", "wheels", "wheels2",
            "nodes", "nodes2", "beams", "shocks", "shocks2", "shocks3", "hydros", "axles",
            "cameras", "cinecam", "flares", "flares2", "flares3", "submesh", "cab", "texcoords",
            "commands", "commands2", "slidenodes", "ties", "hooks", "fusedrag", "ropables", "fixes", "contacters", "end",
        }:
            section = tok
            continue

        parts = [p.strip() for p in line.split(",")]
        if section == "minimass" and len(parts) >= 1:
            try:
                minimass = float(parts[0].split()[0])
            except ValueError:
                pass
        elif section == "globals" and len(parts) >= 2:
            try:
                dry_mass = float(parts[0])
                load_mass = float(parts[1])
            except ValueError:
                pass
        elif section == "engine" and len(parts) >= 7:
            try:
                min_rpm = float(parts[0])
                max_rpm = float(parts[1])
                torque = float(parts[2])
                diff_ratio = float(parts[3])
                gcnt = 0
                for g in parts[6:]:
                    gv = float(g)
                    if gv <= 0:
                        break
                    top_gear = gv
                    gcnt += 1
                gears = gcnt
            except ValueError:
                pass
        elif section == "engoption" and len(parts) >= 2:
            et = parts[1].strip().lower()
            if et.startswith("t"):
                engine_type = "Diesel"
            elif et.startswith("c"):
                engine_type = "Gasoline"
            if len(parts) >= 7:
                try:
                    v7 = float(parts[6])
                    v8 = float(parts[7]) if len(parts) >= 8 else 0.0
                    idle_rpm = max(v7, v8) if (v7 > 0 and v8 > 0) else v7
                except ValueError:
                    pass
        elif section in ("nodes", "nodes2") and len(parts) >= 4:
            try:
                node_positions[parts[0]] = (float(parts[1]), float(parts[2]), float(parts[3]))
                node_count += 1
                opts_tok = parts[4].strip() if len(parts) >= 5 else ""
                lw = 0.0
                if len(parts) >= 6:
                    try:
                        lw = float(parts[5].split()[0])
                    except ValueError:
                        pass
                elif opts_tok:
                    otoks = opts_tok.split()
                    if len(otoks) >= 2:
                        try:
                            lw = float(otoks[1])
                        except ValueError:
                            pass
                if lw > 0.0 and ("l" in opts_tok.lower()):
                    node_explicit_mass += lw
                else:
                    node_explicit_mass += max(10.0, minimass)
            except ValueError:
                pass
        elif section == "beams" and len(parts) >= 2:
            if not line.lower().startswith("set_"):
                beam_count += 1
        elif section == "cameras" and cam_nodes is None and len(parts) >= 2:
            cam_nodes = (parts[0], parts[1])
        elif section in ("commands", "commands2") and len(parts) >= 7:
            if not line.lower().startswith("set_"):
                try:
                    off = 4 if section == "commands2" else 3
                    ks = int(float(parts[off + 2]))
                    kl = int(float(parts[off + 3]))
                    if ks > 0 and kl > 0:
                        command_pairs.add((min(ks, kl), max(ks, kl)))
                except (ValueError, IndexError):
                    pass
        elif section in ("soundsources", "soundsources2") and len(parts) >= 2:
            ss_name = parts[1].strip()
            if ss_name and ss_name not in sound_sources:
                sound_sources.append(ss_name)
        elif section == "axles":
            for m in re.finditer(r"w[12]\(\s*(\S+)\s+(\S+)\s*\)", line):
                axle_driven_nodes.append((m.group(1), m.group(2)))
        elif section == "managedmaterials":
            toks = line.split()
            for t in toks[2:]:
                if t != "-" and "." in t and t not in textures:
                    textures.append(t)
        elif section == "flexbodies":
            if tok == "forset":
                continue
            fb_parts = parts
            if len(fb_parts) < 10:
                fb_parts = [p for p in re.split(r"[,\s]+", line) if p]
            if len(fb_parts) >= 10:
                m = fb_parts[9].split()[0]
                if m.lower().endswith(".mesh") and m not in meshes:
                    meshes.append(m)
                    has_flex = True
        elif section == "props":
            if tok == "add_animation":
                continue
            if len(parts) >= 10:
                for t in parts[9].split():
                    if t.lower().endswith(".mesh") and t not in meshes:
                        meshes.append(t)
        elif section in ("meshwheels", "meshwheels2"):
            if len(parts) >= 15:
                try:
                    wheel_radii.append(float(parts[0]))
                    wheel_mass_sum += float(parts[10])
                    if parts[4] in node_positions:
                        all_wheel_pts.append(node_positions[parts[4]])
                    prop_flag = int(float(parts[8]))
                    if prop_flag > 0 and parts[4] in node_positions:
                        propulsed_xs.append(node_positions[parts[4]])
                except ValueError:
                    pass
                mtoks = parts[14].split()
                if mtoks and mtoks[0].lower().endswith(".mesh") and mtoks[0] not in meshes:
                    meshes.append(mtoks[0])
                bmat = mtoks[1] if len(mtoks) >= 2 else (parts[15].strip() if len(parts) >= 16 else "")
                if bmat and bmat not in wheel_band_materials:
                    wheel_band_materials.append(bmat)
        elif section in ("wheels", "wheels2"):
            if len(parts) >= 9:
                try:
                    wheel_radii.append(float(parts[0]))
                    if len(parts) >= 10:
                        wheel_mass_sum += float(parts[9])
                    if parts[3] in node_positions:
                        all_wheel_pts.append(node_positions[parts[3]])
                    prop_flag = int(float(parts[7]))
                    if prop_flag > 0 and parts[3] in node_positions:
                        propulsed_xs.append(node_positions[parts[3]])
                except ValueError:
                    pass

    bbox_len = 4.5
    bbox_height = 1.6
    if node_positions:
        xs = [p[0] for p in node_positions.values()]
        ys = [p[1] for p in node_positions.values()]
        zs = [p[2] for p in node_positions.values()]
        bbox_len = max(max(xs) - min(xs), max(zs) - min(zs))
        bbox_height = max(ys) - min(ys)

    est_total_mass = dry_mass + load_mass
    if est_total_mass < 500.0 and (node_explicit_mass > 0.0 or wheel_mass_sum > 0.0):
        est_total_mass = max(est_total_mass, dry_mass + node_explicit_mass + wheel_mass_sum)

    # Determine drivetrain authentically using the midpoint of all wheels + camera forward vector!
    drivetrain = "2WD"
    driven_pts = list(propulsed_xs)
    if axle_driven_nodes:
        driven_pts = []
        for n1, n2 in axle_driven_nodes:
            if n1 in node_positions:
                driven_pts.append(node_positions[n1])
            elif n2 in node_positions:
                driven_pts.append(node_positions[n2])
    ref_pts = all_wheel_pts if len(all_wheel_pts) >= 2 else list(node_positions.values())
    if driven_pts and ref_pts:
        avg_x = sum(p[0] for p in ref_pts) / len(ref_pts)
        avg_z = sum(p[2] for p in ref_pts) / len(ref_pts)
        fwd_x, fwd_z = -1.0, 0.0
        if cam_nodes and cam_nodes[0] in node_positions and cam_nodes[1] in node_positions:
            p0 = node_positions[cam_nodes[0]]
            p1 = node_positions[cam_nodes[1]]
            dx, dz = p0[0] - p1[0], p0[2] - p1[2]
            ln = (dx * dx + dz * dz) ** 0.5
            if ln > 1e-4:
                fwd_x, fwd_z = dx / ln, dz / ln
        has_front = any(((p[0] - avg_x) * fwd_x + (p[2] - avg_z) * fwd_z) > 0.0 for p in driven_pts)
        has_rear = any(((p[0] - avg_x) * fwd_x + (p[2] - avg_z) * fwd_z) <= 0.0 for p in driven_pts)
        if has_front and has_rear:
            drivetrain = "AWD"
        elif has_front:
            drivetrain = "FWD"
        elif has_rear:
            drivetrain = "RWD"

    # Estimate theoretical top speed from drivetrain ratios & tire radius
    low_tpath = truck_path.lower()
    is_load = low_tpath.endswith(".load")
    is_trailer = low_tpath.endswith(".trailer") or (not is_load and torque <= 0.0 and gears == 0)
    if is_load:
        drivetrain = "PROP"
        engine_type = "Prop / Load"
        est_top_kmh = 0
        category = "prop"
    elif is_trailer:
        drivetrain = "TRAILER"
        engine_type = "Trailer"
        est_top_kmh = 0
        category = "trailer"
    else:
        avg_r = (sum(wheel_radii) / len(wheel_radii)) if wheel_radii else 0.30
        total_ratio = max(0.5, diff_ratio * top_gear)
        est_top_kmh = int(round(((max_rpm / 60.0) / total_ratio) * (2.0 * 3.14159265 * avg_r) * 3.6))
        est_top_kmh = max(60, min(est_top_kmh, 340))
        category = "vehicle"

    return {
        "name": title,
        "category": category,
        "dry_mass": dry_mass,
        "load_mass": load_mass,
        "est_total_mass": est_total_mass,
        "bbox_len": bbox_len,
        "bbox_height": bbox_height,
        "idle_rpm": idle_rpm,
        "min_rpm": min_rpm,
        "max_rpm": max_rpm,
        "torque": torque,
        "gears": gears,
        "engine_type": engine_type,
        "drivetrain": drivetrain,
        "est_top_speed_kmh": est_top_kmh,
        "node_count": node_count,
        "beam_count": beam_count,
        "command_count": len(command_pairs),
        "sound_sources": sound_sources,
        "wheel_band_materials": wheel_band_materials,
        "has_flexbodies": has_flex,
        "meshes": meshes,
        "textures": textures,
    }


def _common_family_name(titles):
    if not titles:
        return "RoR Vehicle"
    if len(titles) == 1:
        return titles[0]
    pref = os.path.commonprefix(titles).strip(" -_")
    if len(pref) >= 4:
        return pref
    words_list = [t.split() for t in titles]
    common = []
    for i in range(min(len(w) for w in words_list)):
        w0 = words_list[0][i]
        if all(w[i].lower() == w0.lower() for w in words_list[1:]):
            common.append(w0)
        else:
            break
    return " ".join(common) if common else titles[0]


def import_vehicle(src, dst_dir, truck_override=None, custom_id=None, custom_name=None, max_tex=1024):
    src_dir, is_tmp = extract_if_zip(src)
    try:
        if truck_override:
            tp = find_case_insensitive(src_dir, truck_override)
            trucks = [tp] if tp else []
        else:
            trucks = sorted(
                glob.glob(os.path.join(src_dir, "**", "*.truck"), recursive=True)
                + glob.glob(os.path.join(src_dir, "**", "*.car"), recursive=True)
                + glob.glob(os.path.join(src_dir, "**", "*.trailer"), recursive=True)
                + glob.glob(os.path.join(src_dir, "**", "*.load"), recursive=True)
            )
        if not trucks:
            raise FileNotFoundError(f"No .truck/.car/.trailer/.load file found in {src}")

        os.makedirs(dst_dir, exist_ok=True)
        mesh_dst = os.path.join(dst_dir, "meshes")
        tex_dst = os.path.join(dst_dir, "textures")
        snd_dst = os.path.join(dst_dir, "sounds")
        os.makedirs(mesh_dst, exist_ok=True)
        os.makedirs(tex_dst, exist_ok=True)

        # Parse any .material and .soundscript files shipped in the vehicle archive
        raw_mats = parse_ogre_materials(src_dir)
        raw_soundscripts = parse_soundscripts(src_dir)
        extra_materials_out = {}

        converted_meshes_set = set()
        converted_textures_set = set()
        copied_sounds_set = set()

        def ensure_sound(wname, root_dir):
            if not wname:
                return ""
            wsrc = find_sound_fuzzy(root_dir, wname) or find_sound_fuzzy(src_dir, wname)
            if not wsrc:
                print(f"[WARN] Vehicle sound not found: {wname}")
                return ""
            os.makedirs(snd_dst, exist_ok=True)
            out_name = os.path.basename(wsrc)
            if out_name.lower() not in copied_sounds_set:
                shutil.copyfile(wsrc, os.path.join(snd_dst, out_name))
                copied_sounds_set.add(out_name.lower())
            return out_name

        def ensure_tex(tname, root_dir):
            key = tname.lower()
            stem = os.path.splitext(os.path.basename(tname))[0]
            out_png = stem + ".png"
            if key not in converted_textures_set:
                tsrc = find_case_insensitive(root_dir, tname) or find_case_insensitive(src_dir, tname)
                if tsrc:
                    if convert_texture(tsrc, os.path.join(tex_dst, out_png), max_dim=max_tex):
                        converted_textures_set.add(key)
                    else:
                        return ""
                else:
                    print(f"[WARN] Vehicle texture not found: {tname}")
                    return ""
            return out_png

        configs_out = []
        first_preview_rel = ""

        for truck_path in trucks:
            truck_root = os.path.dirname(truck_path)
            truck_filename = os.path.basename(truck_path)
            stem = os.path.splitext(truck_filename)[0]
            meta = parse_truck_metadata(truck_path)
            shutil.copyfile(truck_path, os.path.join(dst_dir, truck_filename))

            def register_extra_mat(mat_n, root_d):
                if not mat_n or mat_n not in raw_mats or mat_n in extra_materials_out:
                    return
                minfo = raw_mats[mat_n]
                tlist = [ensure_tex(t, root_d) for t in minfo.get("textures", [])]
                tlist = [t for t in tlist if t]
                anim_list = [ensure_tex(t, root_d) for t in minfo.get("anim_textures", [])]
                anim_list = [t for t in anim_list if t]
                albedo = anim_list[0] if len(anim_list) >= 1 else (tlist[0] if len(tlist) >= 1 else "")
                albedo_on = anim_list[1] if len(anim_list) >= 2 else ""
                spec = tlist[1] if (not anim_list and len(tlist) >= 2) else ""
                em_entry = {
                    "albedo": albedo,
                    "specular": spec,
                    "double_sided": bool(minfo.get("double_sided", False)),
                }
                if albedo_on:
                    em_entry["albedo_on"] = albedo_on
                if minfo.get("diffuse"):
                    em_entry["diffuse"] = minfo["diffuse"]
                if minfo.get("emissive"):
                    em_entry["emissive"] = minfo["emissive"]
                if minfo.get("alpha_cutout"):
                    em_entry["alpha_cutout"] = True
                if minfo.get("alpha_blend") and not minfo.get("alpha_cutout"):
                    em_entry["alpha_blend"] = True
                if minfo.get("depth_write_off"):
                    em_entry["depth_write_off"] = True
                extra_materials_out[mat_n] = em_entry

            cfg_meshes = []
            for mname in meta["meshes"]:
                mkey = mname.lower()
                msrc = find_case_insensitive(truck_root, mname) or find_case_insensitive(src_dir, mname)
                if msrc:
                    if mkey not in converted_meshes_set:
                        submeshes = parse_ogre_mesh(msrc)
                        mstem = os.path.splitext(mname)[0]
                        write_rormesh(os.path.join(mesh_dst, mstem + ".rormesh"), submeshes, preserve_submeshes=True)
                        converted_meshes_set.add(mkey)
                        for sm in submeshes:
                            register_extra_mat(sm[0], truck_root)
                    cfg_meshes.append(mname)
                else:
                    print(f"[WARN] Vehicle mesh not found: {mname}")

            for bm in meta.get("wheel_band_materials", []):
                register_extra_mat(bm, truck_root)

            for tname in meta["textures"]:
                ensure_tex(tname, truck_root)

            # Resolve real RoR soundscripts referenced by this config's soundsources (supports multi-script engines!)
            cfg_sounds = {}
            engine_scripts = []
            for ss_ref in meta.get("sound_sources", []):
                ss = raw_soundscripts.get(ss_ref.lower())
                if not ss:
                    continue
                trig = ss.get("trigger_source", "")
                psrc = ss.get("pitch_source", "")
                layers = []
                for sitem in ss.get("sounds", []):
                    wf = ensure_sound(sitem["file"], truck_root)
                    if wf:
                        layers.append({
                            "ref_pitch": sitem["ref_pitch"],
                            "file": wf,
                            "is_silence": ("silence" in wf.lower()),
                        })
                start_s = None
                if ss.get("start_sound"):
                    wf = ensure_sound(ss["start_sound"]["file"], truck_root)
                    if wf:
                        start_s = {"ref_pitch": ss["start_sound"]["ref_pitch"], "file": wf}
                if not layers and not start_s:
                    continue
                role = trig
                if trig == "always_on":
                    role = "wind" if "air" in psrc else "rollin"
                elif trig == "screetch":
                    role = "skid"
                entry_obj = {
                    "name": ss.get("name", ss_ref),
                    "pitch_source": psrc,
                    "pitch_factors": ss.get("pitch_factors", [0.0, 1.0]),
                    "gain_source": ss.get("gain_source", ""),
                    "gain_factors": ss.get("gain_factors", [0.2, 0.3]),
                    "sounds": layers,
                    "start_sound": start_s,
                }
                if role == "engine":
                    engine_scripts.append(entry_obj)
                    if "engine" not in cfg_sounds:
                        cfg_sounds["engine"] = entry_obj
                else:
                    cfg_sounds[role] = entry_obj
            if engine_scripts:
                cfg_sounds["engine_scripts"] = engine_scripts

            # Per-config preview (*-mini.png / *-mini.dds / *-mini.jpg / *.mini.png)
            cfg_preview = ""
            for cand in [f"{stem}-mini.png", f"{stem}-mini.dds", f"{stem}-mini.jpg", f"{stem}.mini.png", f"{stem}.mini.jpg"]:
                psrc = find_case_insensitive(truck_root, cand) or find_case_insensitive(src_dir, cand)
                if psrc:
                    p_out = f"{stem}-mini.png"
                    convert_texture(psrc, os.path.join(dst_dir, p_out), max_dim=512)
                    cfg_preview = p_out
                    if not first_preview_rel:
                        shutil.copyfile(os.path.join(dst_dir, p_out), os.path.join(dst_dir, "preview.png"))
                        first_preview_rel = "preview.png"
                    break

            est_mass = int(round(meta["est_total_mass"]))
            bbox_len = float(meta.get("bbox_len", 4.5))
            bbox_h = float(meta.get("bbox_height", 1.6))
            cam_dist = round(max(4.2, bbox_len * 1.18 + 1.2), 2) if bbox_len > 3.5 else 4.2
            cam_height = round(max(1.25, bbox_h * 0.72), 2) if bbox_h > 1.5 else 1.25
            configs_out.append({
                "id": stem.lower(),
                "name": meta["name"],
                "category": meta.get("category", "vehicle"),
                "truck_file": truck_filename,
                "preview": cfg_preview,
                "has_flexbodies": meta["has_flexbodies"],
                "meshes": cfg_meshes,
                "engine_type": meta["engine_type"],
                "drivetrain": meta["drivetrain"],
                "torque_nm": round(meta["torque"], 1),
                "idle_rpm": int(round(meta["idle_rpm"])),
                "max_rpm": int(round(meta["max_rpm"])),
                "gears": meta["gears"],
                "est_top_speed_kmh": meta["est_top_speed_kmh"],
                "approx_mass_kg": est_mass,
                "node_count": meta["node_count"],
                "beam_count": meta["beam_count"],
                "command_count": meta["command_count"],
                "sounds": cfg_sounds,
                "cam_dist": cam_dist,
                "cam_height": cam_height,
                "default_overlay": 2,
            })

        # Fill missing per-config previews with the family preview so every config card looks crisp
        for cfg in configs_out:
            if not cfg["preview"] and first_preview_rel:
                cfg["preview"] = first_preview_rel

        vid = custom_id or os.path.basename(os.path.normpath(dst_dir))
        family_name = custom_name or _common_family_name([c["name"] for c in configs_out])
        primary = configs_out[0]
        cats = [c.get("category", "vehicle") for c in configs_out]
        fam_category = "prop" if cats.count("prop") >= len(cats) / 2 else ("trailer" if cats.count("trailer") >= len(cats) / 2 else "vehicle")

        manifest = {
            "id": vid,
            "name": family_name,
            "category": fam_category,
            "truck_file": primary["truck_file"],
            "preview": first_preview_rel,
            "has_flexbodies": primary["has_flexbodies"],
            "meshes": primary["meshes"],
            "engine_type": primary["engine_type"],
            "drivetrain": primary["drivetrain"],
            "torque_nm": primary["torque_nm"],
            "idle_rpm": primary["idle_rpm"],
            "max_rpm": primary["max_rpm"],
            "gears": primary["gears"],
            "est_top_speed_kmh": primary["est_top_speed_kmh"],
            "approx_mass_kg": primary["approx_mass_kg"],
            "node_count": primary["node_count"],
            "beam_count": primary["beam_count"],
            "command_count": primary["command_count"],
            "cam_dist": primary["cam_dist"],
            "cam_height": primary["cam_height"],
            "default_overlay": primary["default_overlay"],
            "extra_materials": extra_materials_out,
            "configs": configs_out,
        }
        with open(os.path.join(dst_dir, "vehicle.json"), "w", encoding="utf-8") as f:
            json.dump(manifest, f, indent=2)
        print(f"[OK] Imported vehicle '{family_name}' ({len(configs_out)} configs, {len(converted_meshes_set)} meshes, {len(converted_textures_set)} textures) -> {dst_dir}/vehicle.json")
    finally:
        if is_tmp:
            shutil.rmtree(src_dir, ignore_errors=True)


def rebuild_index(assets_dir):
    vehicles = []
    for vjson in sorted(glob.glob(os.path.join(assets_dir, "vehicles", "*", "vehicle.json"))):
        rel_dir = os.path.relpath(os.path.dirname(vjson), assets_dir).replace("\\", "/")
        data = json.load(open(vjson, "r", encoding="utf-8"))
        vehicles.append({
            "id": data.get("id", os.path.basename(rel_dir)),
            "dir": "res://assets/" + rel_dir,
            "manifest": "res://assets/" + rel_dir + "/vehicle.json",
        })

    terrains = []
    for tjson in sorted(glob.glob(os.path.join(assets_dir, "terrains", "*", "terrain.json"))):
        folder_name = os.path.basename(os.path.dirname(tjson))
        if folder_name.endswith(".old_bak") or folder_name.endswith(".bak"):
            continue
        rel_dir = os.path.relpath(os.path.dirname(tjson), assets_dir).replace("\\", "/")
        data = json.load(open(tjson, "r", encoding="utf-8"))
        terrains.append({
            "id": data.get("id", os.path.basename(rel_dir)),
            "dir": "res://assets/" + rel_dir,
            "manifest": "res://assets/" + rel_dir + "/terrain.json",
        })

    # Preferred default ordering: accord first for vehicles, nlabs_cm05 or proving_ground first for terrains
    vehicles.sort(key=lambda x: (0 if x["id"] == "accord" else 1, x["id"]))
    terrains.sort(key=lambda x: (0 if x["id"] == "nlabs_cm05" else (1 if x["id"] == "proving_ground" else 2), x["id"]))

    index = {"vehicles": vehicles, "terrains": terrains}
    out_path = os.path.join(assets_dir, "catalog_index.json")
    with open(out_path, "w", encoding="utf-8") as f:
        json.dump(index, f, indent=2)
    print(f"[INDEX] Wrote {out_path}: {len(vehicles)} vehicles, {len(terrains)} terrains")


def main():
    parser = argparse.ArgumentParser(description="Universal RoR Mobile content importer")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_t = sub.add_parser("terrain")
    p_t.add_argument("src")
    p_t.add_argument("dst")
    p_t.add_argument("--id", default=None)
    p_t.add_argument("--keep-all", action="store_true", help="Keep all terrain objects including RoR shops/garages/checkpoints")
    p_t.add_argument("--strip-checkpoints-only", action="store_true", help="Keep all buildings/garages/objects, strip ONLY colored checkpoint pillars")

    p_v = sub.add_parser("vehicle")
    p_v.add_argument("src")
    p_v.add_argument("dst")
    p_v.add_argument("--truck", default=None)
    p_v.add_argument("--id", default=None)
    p_v.add_argument("--name", default=None)
    p_v.add_argument("--max-tex", type=int, default=1024)

    p_i = sub.add_parser("rebuild-index")
    p_i.add_argument("assets_dir")

    args = parser.parse_args()
    if args.cmd == "terrain":
        import_terrain(args.src, args.dst, args.id, strip_ror_garages=not args.keep_all, strip_checkpoints_only=args.strip_checkpoints_only)
    elif args.cmd == "vehicle":
        import_vehicle(args.src, args.dst, args.truck, args.id, custom_name=args.name, max_tex=args.max_tex)
    elif args.cmd == "rebuild-index":
        rebuild_index(args.assets_dir)


if __name__ == "__main__":
    main()
