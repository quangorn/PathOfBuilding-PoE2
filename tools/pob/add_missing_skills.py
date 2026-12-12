"""Merge skill templates for gems that the data export has not produced yet.

`src/Export/Skills/SkillGems.txt` lists every playable gem with its granted
effect ids; `SkillGemsExport.txt` (same script, `skillGemList`) contains a
minimal `#skill/#set/#flags/#mods/#skillEnd` block for every granted effect.
`src/Export/Scripts/skills.lua` only exports skills that have a block in the
hand-maintained `act_*.txt` / `sup_*.txt` / `other.txt` templates, so a gem
missing from those templates has no entry in `src/Data/Skills/*` or
`src/Data/Gems.lua` at all (the Skills tab cannot offer it).

This script appends the minimal blocks for every gem whose name is absent
from `src/Data/Gems.lua`, routing each block to the template file that
`skills.lua` reads for its gem colour / support flag:

    Active Strength      -> act_str.txt
    Active Dexterity     -> act_dex.txt
    Active Intelligence  -> act_int.txt
    Active Other         -> other.txt
    Support Strength     -> sup_str.txt
    Support Dexterity    -> sup_dex.txt
    Support Intelligence -> sup_int.txt
    Support Other        -> other.txt
    Potentially Disabled * -> active/support decided by the block itself
                              (a support block has no `#flags` line)

Existing templates are never touched: an id already present anywhere in
`src/Export/Skills/*.txt` is skipped, so the script is idempotent.

Usage:
    python tools/pob/add_missing_skills.py [--dry-run]
"""

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
SKILLS = ROOT / "src" / "Export" / "Skills"
GEMS_LUA = ROOT / "src" / "Data" / "Gems.lua"

# Template file per gem kind, keyed by (colour, is_support).
TEMPLATE = {
    ("Strength", False): "act_str.txt",
    ("Dexterity", False): "act_dex.txt",
    ("Intelligence", False): "act_int.txt",
    ("Other", False): "other.txt",
    ("Strength", True): "sup_str.txt",
    ("Dexterity", True): "sup_dex.txt",
    ("Intelligence", True): "sup_int.txt",
    ("Other", True): "other.txt",
}

SECTION_RE = re.compile(r"^-+\s*(.+?)\s*-+$")


def parse_gem_list(text):
    """section -> [(display name, [granted effect ids])] from SkillGems.txt."""
    sections = {}
    section = None
    for line in text.splitlines():
        line = line.rstrip("\r")
        match = SECTION_RE.match(line.strip())
        if match:
            section = match.group(1)
            continue
        if section is None or not line.strip() or line.lstrip().startswith("--"):
            continue
        # name<tab>----<tab>id[<tab>id...]
        fields = [f.strip() for f in re.split(r"\t+", line.strip()) if f.strip()]
        if len(fields) < 2 or fields[1] != "----":
            continue
        ids = [f for f in fields[2:] if re.fullmatch(r"[A-Za-z0-9_]+", f)]
        if ids:
            sections.setdefault(section, []).append((fields[0], ids))
    return sections


def parse_export_blocks(text):
    """granted effect id -> block text from SkillGemsExport.txt."""
    blocks = {}
    for block in re.split(r"(?=^#skill )", text, flags=re.M):
        match = re.match(r"#skill ([A-Za-z0-9_]+)", block)
        if not match:
            continue
        block = block.rstrip("\r\n")
        blocks[match.group(1)] = block
    return blocks


def main():
    dry_run = "--dry-run" in sys.argv
    gem_list = parse_gem_list((SKILLS / "SkillGems.txt").read_text(encoding="utf-8", errors="replace"))
    export_blocks = parse_export_blocks((SKILLS / "SkillGemsExport.txt").read_text(encoding="utf-8", errors="replace"))
    gems_lua = GEMS_LUA.read_text(encoding="utf-8", errors="replace")

    # Granted effect ids that already have a block in any template.
    existing = set()
    for path in SKILLS.glob("*.txt"):
        if path.name in ("SkillGems.txt", "SkillGemsExport.txt"):
            continue
        for match in re.finditer(r"^#skill ([A-Za-z0-9_]+)", path.read_text(encoding="utf-8", errors="replace"), re.M):
            existing.add(match.group(1))

    additions = {}  # template file -> [block text]
    missing_gems = 0
    missing_blocks = 0
    for section, gems in gem_list.items():
        kind = "Support" if section.startswith("Support") else (
            "Potentially Disabled" if section.startswith("Potentially") else "Active")
        colour = section.split()[-1]
        for name, ids in gems:
            if f'name = "{name}"' in gems_lua:
                continue
            missing_gems += 1
            for ge in ids:
                block = export_blocks.get(ge)
                if not block or ge in existing:
                    continue
                # A support block has no `#flags` line; decide before the
                # `#flags` line is rewritten below.
                is_support = "#flags" not in block.splitlines()
                # The snippet's empty `#flags` would leave the set without
                # baseFlags, so an attack skill would compute no weapon damage.
                # `#autoFlags` derives them from the granted skill types.
                block = re.sub(r"^#flags$", "#autoFlags", block, flags=re.M)
                template = TEMPLATE[(colour, is_support)]
                additions.setdefault(template, []).append(block)
                existing.add(ge)
                missing_blocks += 1
            if not any(ge in export_blocks for ge in ids):
                print(f"no export block for gem {name!r} ({', '.join(ids)})")

    print(f"missing gems: {missing_gems}, blocks to add: {missing_blocks}")
    for template, blocks in sorted(additions.items()):
        print(f"  {template}: +{len(blocks)}")
    if dry_run:
        return
    for template, blocks in additions.items():
        path = SKILLS / template
        text = path.read_text(encoding="utf-8", errors="surrogateescape")
        # The templates end with `end`; insert before it, keeping CRLF.
        index = text.rstrip().rfind("\nend")
        if index < 0:
            raise SystemExit(f"{path}: no terminating `end` found")
        payload = "\n\n" + "\n\n".join(blocks) + "\n"
        text = text[:index] + payload + text[index:]
        path.write_text(text, encoding="utf-8", errors="surrogateescape", newline="")
        print(f"wrote {path.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
