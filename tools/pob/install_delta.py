"""Build an install-overlay zip: every file whose content differs between the
released manifest (a tag) and our current manifest, laid out the way a PoB
installation expects it (root files flat, program/tree files under src/).

manifest.xml itself is not shipped — the installation keeps its own, otherwise
PoB would drop into dev mode (see the comment in main()).

    python tools/pob/install_delta.py --ref v0.25.0 --out path/to/overlay.zip
"""

import argparse
import hashlib
import pathlib
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[2]


def manifest_at(ref: str) -> ET.Element:
    text = subprocess.run(
        ["git", "show", f"{ref}:manifest.xml"],
        cwd=ROOT, check=True, capture_output=True,
    ).stdout
    return ET.fromstring(text)


def files_of(root: ET.Element):
    """name -> (part, sha1) for every <File>."""
    out = {}
    for node in root.findall("File"):
        out[node.get("name")] = (node.get("part"), node.get("sha1"))
    return out


def install_path(part: str, name: str) -> str:
    if part in ("program", "tree"):
        return f"src/{name}"
    return name


def repo_path(part: str, name: str) -> pathlib.Path:
    if part == "runtime":
        return ROOT / "runtime" / name
    return ROOT / install_path(part, name)


def sha1_of(path: pathlib.Path) -> str:
    """sha1 the way update_manifest.py computes it: line endings normalised to CRLF
    for anything that is not binary."""
    data = path.read_bytes()
    if b"\0" not in data:
        data = re.sub(rb"\r\n?|\n", b"\r\n", data)
    return hashlib.sha1(data).hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--ref", default="v0.25.0")
    parser.add_argument("--out", required=True)
    args = parser.parse_args()

    current = files_of(ET.parse(ROOT / "manifest.xml").getroot())
    released = files_of(manifest_at(args.ref))

    changed, added, missing_local, stale = [], [], [], []
    for name, (part, sha1) in sorted(current.items()):
        old = released.get(name)
        if old and old[1] == sha1:
            continue
        path = repo_path(part, name)
        if not path.exists():
            missing_local.append(name)
            continue
        actual = sha1_of(path)
        if actual != sha1:
            stale.append(name)
            continue
        (changed if old else added).append((part, name, path))

    if missing_local:
        print(f"missing locally: {missing_local[:5]}", file=sys.stderr)
    if stale:
        print(f"hash mismatch (manifest stale, regenerate it): {stale[:5]}", file=sys.stderr)

    out = pathlib.Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as archive:
        # manifest.xml is deliberately NOT included: a repository manifest has no
        # branch/platform attributes, and dropping it into an installed copy
        # flips PoB into dev mode (no updates, user path moved to the install
        # dir).  The install keeps its own manifest.
        for part, name, path in changed + added:
            archive.write(path, install_path(part, name))

    total = len(changed) + len(added)
    print(f"{out} : {total} files ({len(added)} new, {len(changed)} changed) "
          f"vs {args.ref}, {out.stat().st_size / 1024 / 1024:.1f} MiB")
    for part in ("default", "program", "tree", "runtime"):
        names = [n for p, n, _ in changed + added if p == part]
        if names:
            print(f"  {part:8s} {len(names):4d}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
