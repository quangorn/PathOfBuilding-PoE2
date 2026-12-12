"""Build an install-overlay zip: every file whose content differs between the
released manifest (a tag) and our current manifest, laid out the way a PoB
installation expects it (root files flat, program/tree files under src/).

manifest.xml itself is not shipped — the installation keeps its own, otherwise
PoB would drop into dev mode (see the comment in main()).

    python tools/pob/install_delta.py --ref v0.25.0 \
        --out overlay.zip --manifest-out manifest.xml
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
    """Path inside an installation. An installed PoB has everything flat next to
    the executable (Launch.lua, Classes/, Data/, TreeData/, the DLLs) — the
    repository's src/ directory is not part of the layout, the updater writes
    every non-runtime file into the script directory."""
    return name


def repo_path(part: str, name: str) -> pathlib.Path:
    if part == "runtime":
        return ROOT / "runtime" / name
    if part in ("program", "tree"):
        return ROOT / "src" / name
    return ROOT / name


def sha1_of(path: pathlib.Path) -> str:
    """sha1 the way update_manifest.py computes it: line endings normalised to CRLF
    for anything that is not binary."""
    data = path.read_bytes()
    if b"\0" not in data:
        data = re.sub(rb"\r\n?|\n", b"\r\n", data)
    return hashlib.sha1(data).hexdigest()


def install_manifest_text(args) -> str:
    """Our manifest with the attributes an installed copy carries and the update
    sources pointed at the fork, so the update check compares against the fork
    (and finds nothing to download while the fork has not moved)."""
    tree = ET.parse(ROOT / "manifest.xml")
    root = tree.getroot()
    version = root.find("Version")
    version.set("platform", args.platform)
    version.set("branch", args.branch)
    for source in root.findall("Source"):
        url = source.get("url", "").replace(
            "PathOfBuildingCommunity/PathOfBuilding-PoE2", args.repo)
        source.set("url", url)
    ET.indent(tree, "\t")
    body = ET.tostring(root, encoding="unicode")
    return "<?xml version='1.0' encoding='UTF-8'?>\n" + body + "\n"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--ref", default="v0.25.0")
    parser.add_argument("--out", required=True)
    parser.add_argument(
        "--manifest-out", default=None,
        help="also write an installed-copy manifest.xml (platform/branch set, "
             "update sources pointed at --repo) to this path",
    )
    parser.add_argument("--branch", default="dev")
    parser.add_argument("--platform", default="win32")
    parser.add_argument(
        "--repo", default="quangorn/PathOfBuilding-PoE2",
        help="GitHub owner/name the install manifest pulls updates from",
    )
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
        # manifest.xml is deliberately not part of the overlay: it is written
        # separately (--manifest-out) so the install can keep/replace its own.
        for part, name, path in changed + added:
            archive.write(path, install_path(part, name))

    if args.manifest_out:
        manifest = pathlib.Path(args.manifest_out)
        manifest.parent.mkdir(parents=True, exist_ok=True)
        manifest.write_text(install_manifest_text(args), encoding="utf-8")
        print(f"manifest: {manifest} (branch {args.branch}, sources {args.repo})")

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
