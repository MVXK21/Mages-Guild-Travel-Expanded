"""Find which cell each Guild Guide NPC is placed in (last plugin placing it wins).
Usage: python -I locate_guides.py <openmw.cfg> <out.json>"""
import sys, os, struct, json
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tes3 import iter_records, iter_subs, zstr, read_openmw_cfg, build_file_index

cfg, out = sys.argv[1], sys.argv[2]
dirs, content = read_openmw_cfg(cfg)
idx = build_file_index(dirs)

# pass 1: guide ids (winning record has class Guild Guide)
cls_of = {}
for name in content:
    path = idx.get(name.lower())
    if not path:
        continue
    data = open(path, "rb").read()
    for rtype, flags, body in iter_records(data):
        if rtype != "NPC_":
            continue
        nid = cls = None
        for sn, sd in iter_subs(body):
            if sn == "NAME": nid = zstr(sd)
            elif sn == "CNAM": cls = zstr(sd)
        if nid:
            cls_of[nid.lower()] = cls or ""
guides = {k for k, c in cls_of.items() if c.lower() == "guild guide"}

# pass 2: placements
places = {}
for name in content:
    path = idx.get(name.lower())
    if not path:
        continue
    data = open(path, "rb").read()
    if b"CELL" not in data:
        continue
    for rtype, flags, body in iter_records(data):
        if rtype != "CELL":
            continue
        cell = None; interior = False; ref = None
        for sn, sd in iter_subs(body):
            if sn == "NAME" and cell is None:
                cell = zstr(sd)
            elif sn == "DATA" and ref is None and len(sd) >= 12:
                fl, gx, gy = struct.unpack("<Iii", sd[:12])
                interior = bool(fl & 1)
                if not interior:
                    cell = f"{cell or ''} ({gx},{gy})"
            elif sn == "FRMR":
                ref = {"deleted": False}
            elif ref is not None and sn == "NAME":
                ref["id"] = zstr(sd).lower()
            elif ref is not None and sn == "DELE":
                ref["deleted"] = True
            elif ref is not None and sn == "DATA" and len(sd) >= 24 and "id" in ref:
                if ref["id"] in guides:
                    places.setdefault(ref["id"], []).append(
                        {"plugin": name, "cell": cell, "interior": interior,
                         "pos": struct.unpack("<6f", sd[:24]), "deleted": ref["deleted"]})
json.dump({"guides": sorted(guides), "places": places}, open(out, "w"), indent=1)
for g in sorted(guides):
    ps = places.get(g, [])
    print(g, "->", [(p["cell"], p["plugin"], "DEL" if p["deleted"] else "") for p in ps])
