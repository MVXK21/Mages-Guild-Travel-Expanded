"""Scan the load order and list every NPC that offers travel, with class and destinations.
Usage: python -I scan_travel.py <openmw.cfg> <out.txt>"""
import sys, os, struct
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tes3 import iter_records, iter_subs, zstr, read_openmw_cfg, build_file_index

cfg, out = sys.argv[1], sys.argv[2]
dirs, content = read_openmw_cfg(cfg)
idx = build_file_index(dirs)
winners = {}  # npc id -> (plugin, class, [dest])
for name in content:
    path = idx.get(name.lower())
    if not path:
        continue
    with open(path, "rb") as f:
        data = f.read()
    for rtype, flags, body in iter_records(data):
        if rtype != "NPC_":
            continue
        nid, cls, dests, cur = None, "", [], None
        for sn, sd in iter_subs(body):
            if sn == "NAME": nid = zstr(sd)
            elif sn == "CNAM": cls = zstr(sd)
            elif sn == "DODT":
                cur = [struct.unpack("<6f", sd[:24]), ""]; dests.append(cur)
            elif sn == "DNAM" and cur is not None: cur[1] = zstr(sd)
        if nid:
            winners[nid.lower()] = (name, nid, cls, dests)
with open(out, "w", encoding="utf-8") as f:
    for k, (plug, nid, cls, dests) in sorted(winners.items()):
        if not dests:
            continue
        f.write(f"{nid}\t[{cls}]\t{plug}\n")
        for (p, cell) in dests:
            f.write(f"    {cell or '(exterior)'}  @ {p[0]:.0f},{p[1]:.0f},{p[2]:.0f}\n")
print("done", len(winners))
