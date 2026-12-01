#!/usr/bin/env python3
"""Turn a Path of Building build link into build XML.

Accepts any of:

  * a share code            e.g. `eJxdV...`
  * a pob:// protocol link  e.g. `pob://pobb.in/abcd1234`
  * a website URL           maxroll.gg, pobb.in, poe.ninja, poe2db.tw,
                            pastebin.com, pastebinp.com, rentry.co
  * raw XML (passed through unchanged)
  * a local .xml path

The code format is `base64url(zlib_deflate(xml))`, with `+`/`/` rewritten to
`-`/`_`.  PoB's own `Inflate()` is a stub outside the packaged runtime, so the
decompression happens here.

    python tools/pob/fetch.py <link> [-o build.xml] [--print]

Exit codes: 0 ok, 1 download/decode failure, 2 bad usage.
"""
from __future__ import annotations

import argparse
import base64
import gzip
import pathlib
import re
import sys
import urllib.error
import urllib.request
import zlib

# Mirrors buildSites.websiteList in src/Modules/BuildSiteTools.lua.
SITES: list[tuple[str, str, str]] = [
    # label, URL pattern, download URL template (%1 = id)
    ("Maxroll", r"^https?://maxroll\.gg/poe2/pob/(\S+?)/?$", "https://maxroll.gg/poe2/api/pob/%1"),
    ("POBBin", r"^https?://pobb\.in/(\S+?)/?$", "https://pobb.in/pob/%1"),
    ("PoeNinja", r"^https?://poe2?\.ninja/?p?o?e?2?/pob/(\S+?)/?$", "https://poe.ninja/poe2/pob/raw/%1"),
    ("PoE2DB", r"^https?://poe2db\.tw/pob/(\S+?)/?$", "https://poe2db.tw/pob/%1/raw"),
    ("Pastebin", r"^https?://pastebin\.com/(\w+)/?$", "https://pastebin.com/raw/%1"),
    ("PastebinP", r"^https?://pastebinp\.com/(\w+)/?$", "https://pastebinp.com/raw/%1"),
    ("Rentry", r"^https?://rentry\.co/(\w+)/?$", "https://rentry.co/%1/raw"),
]

USER_AGENT = "PathOfBuilding-agent/1.0 (+https://github.com/quangorn/PathOfBuilding-PoE2)"


def looks_like_xml(text: str) -> bool:
    return text.lstrip().startswith("<")


def decode_code(code: str) -> str:
    """Decode a share code into XML text."""
    code = code.strip()
    if looks_like_xml(code):
        return code

    padded = code + "=" * (-len(code) % 4)
    raw = base64.urlsafe_b64decode(padded.encode("ascii"))

    # zlib (PoB's default) and gzip (some sites) both appear in the wild.
    for wbits in (15, 47, -15):
        try:
            return zlib.decompress(raw, wbits).decode("utf-8")
        except zlib.error:
            continue
    try:
        return gzip.decompress(raw).decode("utf-8")
    except (OSError, zlib.error) as exc:
        raise ValueError("not a base64/zlib build code") from exc


def resolve(link: str) -> tuple[str, str]:
    """Return (kind, payload) where kind is 'xml', 'url' or 'code'."""
    link = link.strip()

    if looks_like_xml(link):
        return "xml", link

    local = pathlib.Path(link)
    # A share code is thousands of characters long and blows past the OS path
    # limit, so only short strings are considered as file names.
    if len(link) < 1024:
        try:
            if local.is_file():
                return "xml", local.read_text(encoding="utf-8", errors="replace")
        except OSError:
            pass

    if link.startswith("pob://"):
        link = "https://" + link[len("pob://"):]

    for label, pattern, template in SITES:
        m = re.match(pattern, link)
        if m:
            return "url", template.replace("%1", m.group(1))

    if re.fullmatch(r"[A-Za-z0-9_\-]{40,}", link):
        return "code", link

    raise ValueError(f"unrecognised build link: {link[:80]}")


def download(url: str) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=30) as resp:
        return resp.read().decode("utf-8", errors="replace")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("link", help="share code, pob:// link, website URL, XML or file path")
    ap.add_argument("-o", "--output", help="write XML here (default: stdout)")
    ap.add_argument("--print", dest="do_print", action="store_true", help="print the resolved source")
    args = ap.parse_args()

    try:
        kind, payload = resolve(args.link)
    except ValueError as exc:
        print(f"fetch: {exc}", file=sys.stderr)
        return 2

    if args.do_print:
        print(f"fetch: {kind} -> {payload[:120]}", file=sys.stderr)

    if kind == "xml":
        xml = payload
    else:
        if kind == "url":
            try:
                payload = download(payload)
            except (urllib.error.URLError, OSError) as exc:
                print(f"fetch: download failed: {exc}", file=sys.stderr)
                return 1
        try:
            xml = decode_code(payload)
        except ValueError as exc:
            print(f"fetch: {exc}", file=sys.stderr)
            return 1

    if args.output:
        pathlib.Path(args.output).write_text(xml, encoding="utf-8")
        print(f"fetch: wrote {len(xml)} bytes to {args.output}", file=sys.stderr)
    else:
        sys.stdout.write(xml)
    return 0


if __name__ == "__main__":
    sys.exit(main())