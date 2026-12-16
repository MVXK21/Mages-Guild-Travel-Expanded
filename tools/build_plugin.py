"""Generate the load-order-specific parts of Mages Guild Travel Expanded.

Scans the load order for every Mages Guild hall (arrival points taken from existing guild
guide destinations, or the hall's entrance door) and tags each with a province. Writes:
  <mod>/scripts/MagesGuildTravelExpanded/halls.lua   hall table used by the Lua scripts
  <mod>/MagesGuildTravelExpanded.omwaddon            "destination" dialogue for every guide

Usage: python -I build_plugin.py <openmw.cfg> <mod folder> [--report report.txt]
Re-run whenever the modlist changes in a way that adds, removes or moves guild halls or guides.
"""
import sys, os, struct, re
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tes3 import iter_records, iter_subs, zstr, sub, record, read_openmw_cfg, build_file_index, ENC

HALL_RE = re.compile(r"guild of mages|mage'?s'? guild|mages guild", re.I)

# Menu grouping: which master a hall "belongs" to. Halls are listed group by group.
GROUP_ORDER = ["Vvardenfell", "Mainland Morrowind", "Cyrodiil", "Skyrim", "Other"]
GROUP_BY_PLUGIN = {
    "morrowind.esm": "Vvardenfell", "tribunal.esm": "Vvardenfell", "bloodmoon.esm": "Vvardenfell",
    "tr_mainland.esm": "Mainland Morrowind", "cyr_main.esm": "Cyrodiil", "sky_main.esm": "Skyrim",
}
# Rule: a guide only offers travel to halls in the same province.
PROVINCE = {"Vvardenfell": "Morrowind", "Mainland Morrowind": "Morrowind",
            "Cyrodiil": "Cyrodiil", "Skyrim": "Skyrim", "Other": "Unknown"}
# Halls on mod-added landmasses that can't be placed automatically.
MANUAL_GROUP = {
    "windhelm, mage's guild": "Skyrim",           # New Windhelm - city of kings
    "craterhold, guild of mages": "Vvardenfell",  # Into the Abyss (its guide linked to Ald'ruhn)
}

# Dialogue: guides' answer to the "destination" topic while the mod is enabled.
DESTINATION_TEXT = "I can teleport you to any of the Mages Guild halls in {province}."
ENABLED_GLOBAL = "MGTE_Enabled"   # kept in sync with the in-game setting by global.lua


def main():
    cfg, mod_dir = sys.argv[1], sys.argv[2]
    out = os.path.join(mod_dir, "scripts", "MagesGuildTravelExpanded", "halls.lua")
    plugin_out = os.path.join(mod_dir, "MagesGuildTravelExpanded.omwaddon")
    report_path = sys.argv[sys.argv.index("--report") + 1] if "--report" in sys.argv else None
    dirs, content = read_openmw_cfg(cfg)
    idx = build_file_index(dirs)
    plugins = [(n, idx[n.lower()]) for n in content if n.lower() in idx]

    npcs = {}          # id_lower -> dict(plugin, flags, body, cls, dests)
    places = {}        # id_lower -> (plugin, cell)
    cell_owner = {}    # interior cell name lower -> first plugin defining it
    door_arrivals = {}  # cell lower -> (pos6, plugin, from_interior)
    door_grid = {}      # hall cell lower -> (gx, gy) of an exterior door leading into it
    ext_owner = {}      # (gx, gy) -> first plugin defining that exterior cell
    dest_script = {}    # actor lower -> result script of their last "destination" line

    for name, path in plugins:
        data = open(path, "rb").read()
        topic = None
        for rtype, flags, body in iter_records(data):
            if rtype == "DIAL":
                topic = None
                for sn, sd in iter_subs(body):
                    if sn == "NAME":
                        topic = zstr(sd).lower()
            elif rtype == "INFO" and topic == "destination":
                actor = bnam = None
                for sn, sd in iter_subs(body):
                    if sn == "ONAM": actor = zstr(sd).lower()
                    elif sn == "BNAM": bnam = zstr(sd)
                if actor:
                    dest_script[actor] = bnam or ""
            elif rtype == "NPC_":
                nid = cls = None; dests = []; cur = None
                for sn, sd in iter_subs(body):
                    if sn == "NAME": nid = zstr(sd)
                    elif sn == "CNAM": cls = zstr(sd)
                    elif sn == "DODT":
                        cur = [struct.unpack("<6f", sd[:24]), ""]; dests.append(cur)
                    elif sn == "DNAM" and cur is not None: cur[1] = zstr(sd)
                if nid:
                    npcs[nid.lower()] = dict(plugin=name, flags=flags, body=body, id=nid,
                                             cls=cls or "", dests=dests)
            elif rtype == "CELL":
                cell = None; interior = False; ref = None; grid = None
                for sn, sd in iter_subs(body):
                    if sn == "NAME" and cell is None:
                        cell = zstr(sd)
                    elif sn == "DATA" and ref is None and len(sd) >= 12:
                        fl, gx, gy = struct.unpack("<Iii", sd[:12])
                        interior = bool(fl & 1)
                        if interior and cell and cell.lower() not in cell_owner:
                            cell_owner[cell.lower()] = name
                        if not interior:
                            grid = (gx, gy)
                            ext_owner.setdefault(grid, name)
                    elif sn == "FRMR":
                        ref = {}
                    elif ref is not None:
                        if sn == "NAME": ref["id"] = zstr(sd).lower()
                        elif sn == "DELE": ref["del"] = True
                        elif sn == "DODT": ref["dodt"] = struct.unpack("<6f", sd[:24])
                        elif sn == "DNAM" and "dodt" in ref:
                            tgt = zstr(sd).lower()
                            if HALL_RE.search(tgt) and not ref.get("del"):
                                if grid is not None:
                                    door_grid.setdefault(tgt, grid)
                                prev = door_arrivals.get(tgt)
                                # prefer doors from exteriors (main entrance)
                                if prev is None or (not interior and prev[2]):
                                    door_arrivals[tgt] = (ref["dodt"], name, interior)
                        elif sn == "DATA" and "id" in ref and interior and cell:
                            places.setdefault(ref["id"], [])
                            if not ref.get("del"):
                                places[ref["id"]] = [(name, cell)]

    # Guides: class Guild Guide, already offer travel, placed in a hall interior.
    guides = []
    for k, n in npcs.items():
        if n["cls"].lower() != "guild guide" or not n["dests"]:
            continue
        pl = places.get(k)
        if not pl or not HALL_RE.search(pl[0][1]):
            continue
        guides.append((k, pl[0][1]))

    # Hall arrival points: prefer destinations already used by guides (canonical,
    # taken from the earliest-loading record that mentions them), else entrance door.
    halls = {}  # lower -> dict(name, pos, source)
    order = {n.lower(): i for i, (n, _) in enumerate(plugins)}
    candidates = sorted(npcs.values(), key=lambda n: order.get(n["plugin"].lower(), 0))
    for n in candidates:
        if n["cls"].lower() != "guild guide":
            continue
        for pos, cell in n["dests"]:
            if cell and HALL_RE.search(cell) and cell.lower() not in halls:
                halls[cell.lower()] = dict(name=cell, pos=pos, source="guide " + n["id"])
    for _, cell in guides:
        if cell.lower() not in halls:
            d = door_arrivals.get(cell.lower())
            if d:
                halls[cell.lower()] = dict(name=cell, pos=d[0], source="entrance door (" + d[1] + ")")

    def group(cell):
        g = MANUAL_GROUP.get(cell.lower()) or GROUP_BY_PLUGIN.get(cell_owner.get(cell.lower(), "").lower())
        if g is None:
            # Mod-added hall: judge by which landmass its front door stands on.
            grid = door_grid.get(cell.lower())
            g = GROUP_BY_PLUGIN.get(ext_owner.get(grid, "").lower(), "Other") if grid else "Other"
        return g

    def province(cell):
        return PROVINCE[group(cell)]

    hall_list = sorted(halls.values(), key=lambda h: (GROUP_ORDER.index(group(h["name"])), h["name"].lower()))

    def lua_str(s):
        return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'

    out_lines = [
        "-- GENERATED by tools/build_plugin.py from your load order. Do not edit by hand;",
        "-- re-run the builder after changing mods that add or move Mages Guild halls.",
        "-- Guides only offer halls with the same province as the hall they stand in.",
        "return {",
    ]
    for h in hall_list:
        x, y, z, rx, ry, rz = h["pos"]
        out_lines.append(
            f"    {{ name = {lua_str(h['name'])}, province = {lua_str(province(h['name']))}, "
            f"x = {x:.3f}, y = {y:.3f}, z = {z:.3f}, rotZ = {rz:.6f} }},")
    out_lines.append("}")
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(out_lines) + "\n")

    write_dialogue_plugin(plugin_out, [(npcs[k]["id"], province(home), dest_script.get(k, ""))
                                        for k, home in sorted(guides)])

    lines = []
    for k, home in sorted(guides):
        n = npcs[k]
        count = sum(1 for h in hall_list
                    if h["name"].lower() != home.lower() and province(h["name"]) == province(home))
        lines.append(f"[{province(home)}] {n['id']}  ({home})  -> {count} destinations")

    rep = ["HALLS (menu order):"]
    rep += [f"  [{province(h['name'])} / {group(h['name'])}] {h['name']}  <- {h['source']}" for h in hall_list]
    rep += ["", "GUIDES FOUND (any Guild Guide standing in one of these halls is handled at runtime):"]
    rep += ["  " + l for l in lines]
    text = "\n".join(rep)
    print(text)
    if report_path:
        open(report_path, "w", encoding="utf-8").write(text + "\n")


def write_dialogue_plugin(path, guides):
    """guides: list of (actor id, province, original result script).

    One INFO per guide in the "destination" topic, inserted at the top of the topic
    (empty PNAM) so it wins over the guide's original answer, and only active while the
    ENABLED_GLOBAL global is 1. The guide's original result script is kept so nothing a
    mod hangs off that line (e.g. addtopic) is lost.
    """
    recs = [record("GLOB", sub("NAME", ENABLED_GLOBAL.encode() + b"\0")
                   + sub("FNAM", b"s") + sub("FLTV", struct.pack("<f", 1.0)))]
    recs.append(record("DIAL", sub("NAME", b"destination\0") + sub("DATA", b"\0")))
    ids = [f"MGTE_destination_{i:02d}" for i in range(len(guides))]
    for i, (actor, prov, script) in enumerate(guides):
        body = sub("INAM", ids[i].encode() + b"\0")
        body += sub("PNAM", (ids[i - 1] if i else "").encode() + b"\0")
        body += sub("NNAM", (ids[i + 1] if i + 1 < len(ids) else "").encode() + b"\0")
        # topic type 0, disposition 0, rank/sex/pc rank unset (-1)
        body += sub("DATA", bytes.fromhex("0000000000000000ffffff00"))
        body += sub("ONAM", actor.encode(ENC) + b"\0")
        body += sub("NAME", DESTINATION_TEXT.format(province=prov).encode(ENC))
        # condition: global MGTE_Enabled == 1
        body += sub("SCVR", ("02sX0" + ENABLED_GLOBAL).encode())
        body += sub("INTV", struct.pack("<i", 1))
        if script:
            body += sub("BNAM", script.encode(ENC))
        recs.append(record("INFO", body))

    author = b"Mages Guild Travel Expanded".ljust(32, b"\0")
    desc = b"Guild guide 'destination' dialogue for Mages Guild Travel Expanded.".ljust(256, b"\0")
    hdr = sub("HEDR", struct.pack("<fI", 1.3, 0) + author + desc + struct.pack("<I", len(recs)))
    with open(path, "wb") as f:
        f.write(record("TES3", hdr))
        for r in recs:
            f.write(r)


if __name__ == "__main__":
    main()
