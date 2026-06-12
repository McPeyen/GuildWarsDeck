#!/usr/bin/env python3
"""Best-effort downloader for a single public MEGA file link.

MEGA encrypts files client-side, so a plain download won't work: you fetch the
ciphertext from MEGA's CDN and decrypt it locally with the key embedded in the
share URL. This does exactly that using only the Python standard library plus
the system `openssl` binary for the AES-128-CTR step (no pip packages, so it
runs on a stock SteamOS python).

Usage:  mega_get.py "<mega-url>" "<output-path>"
Exit codes: 0 ok, 2 bad/unsupported URL, 3 network/API error, 4 no openssl,
            5 decrypt/verify error.
"""
import base64
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import urllib.request


def b64d(s: str) -> bytes:
    s += "=" * (-len(s) % 4)
    return base64.urlsafe_b64decode(s)


def parse_url(url: str):
    # New style: https://mega.nz/file/<id>#<key>
    m = re.search(r"mega\.nz/file/([0-9A-Za-z_-]+)#([0-9A-Za-z_-]+)", url)
    if m:
        return m.group(1), m.group(2)
    # Old style: https://mega.nz/#!<id>!<key>
    m = re.search(r"mega\.nz/#!([0-9A-Za-z_-]+)!([0-9A-Za-z_-]+)", url)
    if m:
        return m.group(1), m.group(2)
    return None, None


def api_get_link(file_id: str):
    body = json.dumps([{"a": "g", "g": 1, "p": file_id}]).encode()
    req = urllib.request.Request(
        "https://g.api.mega.co.nz/cs?id=0",
        data=body,
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=30) as r:
        resp = json.loads(r.read().decode())
    if isinstance(resp, int) or (resp and isinstance(resp[0], int)):
        raise RuntimeError(f"MEGA API error {resp}")
    item = resp[0]
    return item["g"], int(item["s"])


def main():
    if len(sys.argv) != 3:
        print("usage: mega_get.py <mega-url> <output-path>", file=sys.stderr)
        return 2
    url, dest = sys.argv[1], sys.argv[2]

    file_id, key_b64 = parse_url(url)
    if not file_id:
        print("Unrecognised MEGA file URL", file=sys.stderr)
        return 2
    if not shutil.which("openssl"):
        print("openssl not found", file=sys.stderr)
        return 4

    # 32-byte file key -> 8 big-endian words. AES key = first4 XOR last4;
    # the CTR nonce is words[4..5]; the counter starts at zero.
    raw = b64d(key_b64)
    if len(raw) != 32:
        print("Unexpected key length (not a file link?)", file=sys.stderr)
        return 2
    w = struct.unpack(">8I", raw)
    aes = struct.pack(">4I", w[0] ^ w[4], w[1] ^ w[5], w[2] ^ w[6], w[3] ^ w[7])
    nonce = struct.pack(">2I", w[4], w[5])
    key_hex = aes.hex()
    iv_hex = (nonce + b"\x00" * 8).hex()

    try:
        g, size = api_get_link(file_id)
    except Exception as e:  # network, API rejection, parse
        print(f"MEGA API/network error: {e}", file=sys.stderr)
        return 3

    tmpdir = tempfile.mkdtemp(prefix="megaget.")
    cipher = os.path.join(tmpdir, "cipher.bin")
    try:
        # Stream the ciphertext to disk so we never hold the whole file in RAM.
        with urllib.request.urlopen(g, timeout=120) as r, open(cipher, "wb") as f:
            shutil.copyfileobj(r, f, 1 << 20)
        got = os.path.getsize(cipher)
        if got != size:
            print(f"Short download: {got}/{size} bytes", file=sys.stderr)
            return 3
        tmp_out = dest + ".part"
        rc = subprocess.run(
            ["openssl", "enc", "-d", "-aes-128-ctr",
             "-K", key_hex, "-iv", iv_hex, "-in", cipher, "-out", tmp_out],
        ).returncode
        if rc != 0 or not os.path.exists(tmp_out):
            print("openssl decrypt failed", file=sys.stderr)
            return 5
        os.replace(tmp_out, dest)
    finally:
        shutil.rmtree(tmpdir, ignore_errors=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
