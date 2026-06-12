#!/usr/bin/env python3
"""Minimal non-Steam-shortcut editor for GW Deck Modder.

Edits Steam's binary shortcuts.vdf (and config.vdf for the compat tool).
Steam MUST be closed when this runs; the caller handles that. Every file
touched is backed up first to <file>.gwdm-bak.

  add                --name N --exe P --startdir D [--launch-options S]
                     [--compat-tool T]            -> prints new appid
  repoint            --appid A --exe P --startdir D [--launch-options S]
  set-launch-options --appid A --options S
"""
import argparse
import os
import re
import shutil
import struct
import sys
import zlib

STEAM = os.environ.get("GWDM_STEAM_ROOT") or os.path.expanduser(
    "~/.local/share/Steam")


def die(msg):
    sys.exit(f"steam-shortcuts: {msg}")


def shortcuts_path():
    base = os.path.join(STEAM, "userdata")
    cands = [os.path.join(base, d, "config") for d in os.listdir(base)
             if d.isdigit() and d != "0"
             and os.path.isdir(os.path.join(base, d, "config"))]
    if not cands:
        die("no Steam userdata/<uid>/config found")
    # most recently used Steam account wins
    return os.path.join(max(cands, key=os.path.getmtime), "shortcuts.vdf")


# ---- binary VDF (types: 0x00 map, 0x01 string, 0x02 uint32, 0x08 map end)
def parse_map(buf, i):
    m = {}
    while True:
        t = buf[i]
        i += 1
        if t == 0x08:
            return m, i
        j = buf.index(0, i)
        key = buf[i:j].decode("utf-8", "replace")
        i = j + 1
        if t == 0x00:
            v, i = parse_map(buf, i)
        elif t == 0x01:
            j = buf.index(0, i)
            v = buf[i:j].decode("utf-8", "replace")
            i = j + 1
        elif t == 0x02:
            v = struct.unpack_from("<I", buf, i)[0]
            i += 4
        else:
            die(f"unknown VDF field type 0x{t:02x} at offset {i - 1}")
        m[key] = v


def dump_map(m):
    out = bytearray()
    for k, v in m.items():
        kb = k.encode() + b"\x00"
        if isinstance(v, dict):
            out += b"\x00" + kb + dump_map(v)
        elif isinstance(v, str):
            out += b"\x01" + kb + v.encode() + b"\x00"
        else:
            out += b"\x02" + kb + struct.pack("<I", v & 0xFFFFFFFF)
    return bytes(out) + b"\x08"


def load(path):
    if not os.path.exists(path) or os.path.getsize(path) == 0:
        return {"shortcuts": {}}
    with open(path, "rb") as f:
        buf = f.read()
    root, _ = parse_map(buf, 0)
    root.setdefault("shortcuts", {})
    return root


def save(path, root):
    if os.path.exists(path):
        shutil.copy2(path, path + ".gwdm-bak")
    with open(path, "wb") as f:
        f.write(dump_map(root))


def entries(root):
    return root["shortcuts"]


def find_entry(root, appid):
    for e in entries(root).values():
        if e.get("appid", 0) & 0xFFFFFFFF == appid:
            return e
    return None


# ---- compat tool (text VDF, config/config.vdf -> CompatToolMapping)
def set_compat_tool(appid, tool):
    p = os.path.join(STEAM, "config", "config.vdf")
    if not os.path.exists(p):
        print(f"WARN: {p} not found — force Proton manually in the "
              "shortcut's Properties > Compatibility", file=sys.stderr)
        return
    with open(p, encoding="utf-8") as f:
        s = f.read()
    m = re.search(r'"CompatToolMapping"\s*\{', s)
    if not m:
        print("WARN: no CompatToolMapping in config.vdf — force Proton "
              "manually in Properties > Compatibility", file=sys.stderr)
        return
    # already mapped? (only look inside the mapping's brace block)
    block_start = m.end()
    if re.search(rf'^\s*"{appid}"\s*$', s[block_start:block_start + 200000],
                 re.M):
        return
    ins = (f'\n\t\t\t\t\t"{appid}"\n\t\t\t\t\t{{\n'
           f'\t\t\t\t\t\t"name"\t\t"{tool}"\n'
           f'\t\t\t\t\t\t"config"\t\t""\n'
           f'\t\t\t\t\t\t"priority"\t\t"250"\n'
           f'\t\t\t\t\t}}')
    shutil.copy2(p, p + ".gwdm-bak")
    with open(p, "w", encoding="utf-8") as f:
        f.write(s[:block_start] + ins + s[block_start:])


def remove_compat_tool(appid):
    p = os.path.join(STEAM, "config", "config.vdf")
    if not os.path.exists(p):
        return
    with open(p, encoding="utf-8") as f:
        s = f.read()
    new = re.sub(rf'\n[ \t]*"{appid}"\s*\{{[^{{}}]*\}}', "", s)
    if new != s:
        shutil.copy2(p, p + ".gwdm-bak")
        with open(p, "w", encoding="utf-8") as f:
            f.write(new)


# ---- commands
def cmd_add(a):
    path = shortcuts_path()
    root = load(path)
    sc = entries(root)
    # a shortcut for this exe already exists (e.g. an interrupted earlier
    # run): reuse it instead of creating a duplicate, renaming if needed
    for e in sc.values():
        if e.get("Exe") == f'"{a.exe}"':
            appid = e["appid"] & 0xFFFFFFFF
            if e.get("AppName") != a.name:
                e["AppName"] = a.name
                save(path, root)
            if a.compat_tool:
                set_compat_tool(appid, a.compat_tool)
            print(appid)
            return
    appid = (zlib.crc32((a.exe + a.name).encode()) | 0x80000000) & 0xFFFFFFFF
    while find_entry(root, appid):  # collision: nudge, keep high bit
        appid = ((appid + 1) | 0x80000000) & 0xFFFFFFFF
    idx = str(max([int(k) for k in sc if k.isdigit()] + [-1]) + 1)
    sc[idx] = {
        "appid": appid,
        "AppName": a.name,
        "Exe": f'"{a.exe}"',
        "StartDir": f'"{a.startdir}"',
        "icon": "",
        "ShortcutPath": "",
        "LaunchOptions": a.launch_options or "",
        "IsHidden": 0,
        "AllowDesktopConfig": 1,
        "AllowOverlay": 1,
        "OpenVR": 0,
        "Devkit": 0,
        "DevkitGameID": "",
        "DevkitOverrideAppID": 0,
        "LastPlayTime": 0,
        "FlatpakAppID": "",
        "tags": {},
    }
    save(path, root)
    if a.compat_tool:
        set_compat_tool(appid, a.compat_tool)
    print(appid)


def cmd_repoint(a):
    path = shortcuts_path()
    root = load(path)
    e = find_entry(root, a.appid)
    if e is None:
        die(f"no shortcut with appid {a.appid} in {path}")
    e["Exe"] = f'"{a.exe}"'
    e["StartDir"] = f'"{a.startdir}"'
    if a.launch_options is not None:
        e["LaunchOptions"] = a.launch_options
    save(path, root)


def cmd_remove(a):
    path = shortcuts_path()
    root = load(path)
    sc = entries(root)
    keys = [k for k, e in sc.items()
            if e.get("appid", 0) & 0xFFFFFFFF == a.appid]
    if not keys:
        remove_compat_tool(a.appid)  # clean a stale mapping either way
        die(f"no shortcut with appid {a.appid} in {path}")
    for k in keys:
        del sc[k]
    root["shortcuts"] = {str(i): v for i, v in enumerate(sc.values())}
    save(path, root)
    remove_compat_tool(a.appid)


def cmd_set_opts(a):
    path = shortcuts_path()
    root = load(path)
    e = find_entry(root, a.appid)
    if e is None:
        die(f"no shortcut with appid {a.appid} in {path}")
    e["LaunchOptions"] = a.options
    save(path, root)


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("add")
    p.add_argument("--name", required=True)
    p.add_argument("--exe", required=True)
    p.add_argument("--startdir", required=True)
    p.add_argument("--launch-options")
    p.add_argument("--compat-tool")
    p.set_defaults(fn=cmd_add)

    p = sub.add_parser("repoint")
    p.add_argument("--appid", type=int, required=True)
    p.add_argument("--exe", required=True)
    p.add_argument("--startdir", required=True)
    p.add_argument("--launch-options")
    p.set_defaults(fn=cmd_repoint)

    p = sub.add_parser("remove")
    p.add_argument("--appid", type=int, required=True)
    p.set_defaults(fn=cmd_remove)

    p = sub.add_parser("set-launch-options")
    p.add_argument("--appid", type=int, required=True)
    p.add_argument("--options", required=True)
    p.set_defaults(fn=cmd_set_opts)

    a = ap.parse_args()
    a.fn(a)


if __name__ == "__main__":
    main()
