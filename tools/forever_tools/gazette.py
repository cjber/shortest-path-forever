"""Prepare an addon's build for Addon Gazette, the in-game patch notes reader.

    python3 -m tools.forever_tools.gazette prepare OUT

An addon opts in with `## X-AddonGazette: 1` in its root TOC, Gazette's own marker, which also lists the addon in
Gazette before the addon loads. forever-core's `tools/sync_consumers.py` then puts this step, Gazette's pinned
`generate` action and its `verify-zip` around the build in the release workflow and the CI package job. The
provider Gazette generates hands its notes to Gazette when it is installed and otherwise only queues them, so players
without Gazette see no change.

This step runs on the disposable build checkout, after the embed and version steps and before Gazette's:

- OUT gets the changelog as players read it in game (`player_notes`).
- Every TOC the addon ships loads `GazetteProvider.lua` last. The provider exists only in the build, and the embed
  step has already rewritten the TOC, so it stays out of the embedded copy's deferred files and registers at load.
- A release build has its tag on HEAD, the version `toc_version` wrote and Gazette reads. Gazette numbers releases
  from an X.Y.Z version, so a beta tag skips Gazette: its notes ship with the full release.
- The CI package build is untagged and its TOC carries a `git describe` version, so its TOCs take the newest release
  in the notes instead and the dry package rehearses that release's provider.

It writes `run=true` or `run=false` to `$GITHUB_OUTPUT`, and the Gazette steps run only on `true`.
"""

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

from . import core_pin
from .changelog import HEADING, UNRELEASED, notes_version
from .toc import file_lines
from .toc_version import described, git

__all__ = ["FIELD", "PROVIDER", "enabled", "main", "opted_in", "player_notes", "prepare", "shipped_tocs"]

FIELD = "X-AddonGazette"
PROVIDER = "GazetteProvider.lua"
# The suite's author-facing subsection (WFA-12). Gazette shows notes to players, and it accepts only Keep a Changelog's
# own categories, so this one never reaches it.
AUTHORS = "For addon authors"
SUBSECTION = re.compile(r"^### (?P<name>.+?)\s*$", re.MULTILINE)
COMMENT = re.compile(r"<!--.*?-->", re.DOTALL)
VERSION_LINE = re.compile(r"^(?P<lead>## Version:[ \t]*)(?P<value>[^\r\n]*)", re.MULTILINE)


def opted_in(toc) -> bool:
    """Whether a root TOC (text or bytes) sets `## X-AddonGazette: 1`."""
    return core_pin.toc_fields(toc).get(FIELD.lower()) == "1"


def root_toc(root: Path) -> Path:
    """The root TOC the packager ships, resolved as every other checker resolves it."""
    policy = core_pin.policy_path(root)
    package = core_pin.policy_package(policy.read_text(encoding="utf-8", errors="replace") if policy else "")
    name = core_pin.root_toc_name(root, package)
    if name is None or not (root / name).is_file():
        raise ValueError(f"{root}: no root TOC {name or '(none found)'}")
    return root / name


def enabled(root: Path) -> bool:
    """Whether the checkout's root TOC opts in to Gazette."""
    return opted_in(root_toc(root).read_bytes())


def shipped_tocs(root: Path) -> list[Path]:
    """The root TOC and its flavor TOCs (`Addon_Vanilla.toc`, `Addon-Classic.toc`); each needs the provider."""
    stem = root_toc(root).stem.lower()
    return sorted(
        path
        for path in root.glob("*.toc")
        if path.stem.lower() == stem or path.stem.lower().startswith((f"{stem}_", f"{stem}-"))
    )


def _player_release(body: str) -> str:
    """One release's notes as players read them, or "" when it has none for players.

    The suite's format (`forever_tools.changelog`) maps onto Keep a Changelog: `### For addon authors` is dropped,
    and the notes above the first `###` join `### Changed` when the release also has categories, since Gazette takes
    either a plain list or categories per release. Notes with no categories stay as they are. HTML comments (the
    suite's sync and Discord markers) are not notes; Gazette skips them.
    """
    first = SUBSECTION.search(body)
    lead = body[: first.start() if first else len(body)].strip()
    marks = SUBSECTION.finditer(body)
    sections = []
    for mark in marks:
        following = SUBSECTION.search(body, mark.end())
        text = body[mark.end() : following.start() if following else len(body)].strip()
        if mark["name"] != AUTHORS and text:
            sections.append([mark["name"], text])
    if not sections:
        return lead if COMMENT.sub("", lead).strip() else ""
    if COMMENT.sub("", lead).strip():
        changed = next((section for section in sections if section[0] == "Changed"), None)
        if changed is None:
            sections.insert(0, ["Changed", lead])
        else:
            changed[1] = f"{lead}\n{changed[1]}"
        lead = ""
    return "\n\n".join([*([lead] if lead else []), *(f"### {name}\n\n{text}" for name, text in sections)])


def player_notes(text: str) -> str:
    """CHANGELOG.md as Gazette reads it: dated releases only, each with its player notes, none left empty."""
    headings = list(HEADING.finditer(text))
    unreleased = UNRELEASED.search(text)
    stop = min(match.start() for match in [*headings[:1], *([unreleased] if unreleased else [])]) if headings else 0
    parts = [text[:stop].strip()] if stop else []
    for index, heading in enumerate(headings):
        end = headings[index + 1].start() if index + 1 < len(headings) else len(text)
        notes = _player_release(text[heading.end() : end].strip())
        if notes:
            parts.append(f"{heading.group(0).strip()}\n\n{notes}")
    return "\n\n".join(part for part in parts if part) + "\n"


def _list_provider(toc: Path) -> bool:
    """Add the provider as the TOC's last load, keeping its line endings; False when it already lists it."""
    raw = toc.read_bytes().decode("utf-8")
    loads = [entry.path for entry in file_lines(raw)]
    if PROVIDER in loads:
        return False
    newline = "\r\n" if "\r\n" in raw else "\n"
    toc.write_bytes(((raw if raw.endswith(("\n", "\r")) or not raw else raw + newline) + PROVIDER + newline).encode())
    return True


def prepare(root: Path, out: Path) -> str | None:
    """Ready `root` for Gazette's generate step and write the player notes to `out`.

    Returns the release version Gazette will generate, or None when this build skips Gazette.
    """
    tocs = shipped_tocs(root)
    if not opted_in(root_toc(root).read_bytes()):
        raise ValueError(
            f"{root_toc(root).name} does not set ## {FIELD}: 1; run tools/sync_consumers.py to drop the steps"
        )
    notes = player_notes((root / "CHANGELOG.md").read_text(encoding="utf-8"))
    versions = [match["version"] for match in HEADING.finditer(notes)]
    if git(root, "tag", "--points-at", "HEAD"):
        tag = described(root)
        version = notes_version(tag)
        if version != tag:
            print(f"gazette: {tag} is a beta; its notes reach Gazette with the full release")
            return None
        if version not in versions:
            print(f"gazette: {version} has no notes for players; this build ships no provider")
            return None
    else:
        if not versions:
            print("gazette: CHANGELOG.md has no released notes for players yet; this build ships no provider")
            return None
        version = versions[0]
        for toc in tocs:
            raw = toc.read_bytes().decode("utf-8")
            toc.write_bytes(VERSION_LINE.sub(lambda match: match["lead"] + version, raw, count=1).encode())
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(notes, encoding="utf-8")
    listed = [toc.name for toc in tocs if _list_provider(toc)]
    print(f"gazette: {version}: notes in {out}, {PROVIDER} listed in {', '.join(listed) or 'every TOC already'}")
    return version


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    command = commands.add_parser("prepare", help="write the player notes and list the provider in the TOCs")
    command.add_argument("out", type=Path, help="where the player notes go, outside the checkout")
    command.add_argument("--root", type=Path, default=Path.cwd())
    args = parser.parse_args(argv)
    try:
        version = prepare(args.root, args.out)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"gazette: {error}", file=sys.stderr)
        return 1
    output = os.environ.get("GITHUB_OUTPUT")
    if output:
        with open(output, "a", encoding="utf-8") as stream:
            stream.write(f"run={'true' if version else 'false'}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
