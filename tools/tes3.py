"""Minimal TES3 (Morrowind / OpenMW) plugin reader/writer helpers."""
import struct
import os
import re

ENC = "cp1252"


def iter_records(data):
    """Yield (type, flags, body_bytes) for every record in a plugin."""
    off = 0
    n = len(data)
    while off + 16 <= n:
        rtype = data[off:off + 4].decode("ascii", "replace")
        size, _hdr1, flags = struct.unpack_from("<III", data, off + 4)
        body = data[off + 16:off + 16 + size]
        yield rtype, flags, body
        off += 16 + size


def iter_subs(body):
    off = 0
    n = len(body)
    while off + 8 <= n:
        name = body[off:off + 4].decode("ascii", "replace")
        (size,) = struct.unpack_from("<I", body, off + 4)
        yield name, body[off + 8:off + 8 + size]
        off += 8 + size


def zstr(b):
    return b.split(b"\0", 1)[0].decode(ENC, "replace")


def sub(name, payload):
    return name.encode("ascii") + struct.pack("<I", len(payload)) + payload


def record(rtype, body, flags=0):
    return rtype.encode("ascii") + struct.pack("<III", len(body), 0, flags) + body


def read_openmw_cfg(path):
    data_dirs, content = [], []
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.strip()
            if line.startswith("data="):
                v = line[5:]
                if v.startswith('"'):
                    v = v[1:v.rindex('"')].replace("&&", "&")
                data_dirs.append(v)
            elif line.startswith("content="):
                content.append(line[8:])
    return data_dirs, content


def build_file_index(data_dirs):
    """Map lowercase filename -> full path; later data dirs win."""
    idx = {}
    for d in data_dirs:
        try:
            for fn in os.listdir(d):
                if re.search(r"\.(esm|esp|omwaddon|omwgame)$", fn, re.I):
                    idx[fn.lower()] = os.path.join(d, fn)
        except OSError:
            pass
    return idx
