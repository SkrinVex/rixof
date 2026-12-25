"""Enters the loops kurogane_*_engine_<rpm>.wav in the .soundscript and vehicle.json of their car: argument = assets/vehicles."""
import json, pathlib, re, sys

for car in sorted(pathlib.Path(sys.argv[1]).glob("kurogane_*")):
    loops = sorted((int(re.search(r"_engine_(\d+)\.wav$", p.name)[1]), p.name) for p in car.glob("sounds/*_engine_*.wav"))
    if not loops:
        continue
    engine = {"pitch_source": "engine_rpm", "pitch_factors": [0.0, 1.0], "gain_source": "injector_ratio", "gain_factors": [0.24, 0.45],
              "sounds": [{"ref_pitch": float(rpm), "file": name} for rpm, name in loops], "start_sound": None,
              "in_step": True}

    def enter(node):
        if isinstance(node, dict):
            sounds = node.get("sounds")
            if isinstance(sounds, dict) and "engine" in sounds:
                sounds["engine"] = engine
                if "engine_scripts" in sounds:
                    sounds["engine_scripts"] = [engine]
            for v in node.values():
                enter(v)
        elif isinstance(node, list):
            for v in node:
                enter(v)

    path = car / "vehicle.json"
    text = path.read_text(encoding="utf8")
    data = json.loads(text)
    enter(data)
    indent = len(re.search(r"\n( +)", text)[1])
    path.write_text(json.dumps(data, ensure_ascii=False, indent=indent) + ("\n" if text.endswith("\n") else ""), encoding="utf8")
    script = car / (car.name + ".soundscript")
    lines = ["\tpitch_factors 0.0 1.0", "\tgain_source injector_ratio", "\tgain_factors 0.24 0.45"] + ["\tsound %.1f %s" % l for l in loops]
    script.write_text(re.sub(r"(_Engine\n\{\n\ttrigger_source engine\n\tpitch_source engine_rpm\n)[^}]*", lambda m: m[1] + "\n".join(lines) + "\n", script.read_text(encoding="utf8")), encoding="utf8")
    print(car.name, [l[0] for l in loops])
