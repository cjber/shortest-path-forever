"""Check this addon's copy of ForeverCore's development tooling against cjber/forever-core main.

ForeverCore is the source of every file in VENDORED, this script included: core's tools/sync_consumers.py copies
them into each consumer and core's tools/check_consumers.py reads the same map. Run it from a consumer's root, whose
repository is inferred from its Git origin:

    python3 tools/check_core_shared.py             every file this repo vendors must match core main
    python3 tools/check_core_shared.py --base REF  only the vendored files that REF...HEAD changes

A new cjber addon can run the copy core syncs into it before core's map lists the repository: an unmapped repo is
accepted, and the full check compares the vendored paths present in its checkout.

A consumer whose addon lives below its repo root, beside a non-addon project, keeps every vendored file under the
folder CONSUMER_ROOT names for it.

Only development tooling is copied now: the runtime files are ForeverCore's alone, and an addon loads it with
`## OptionalDeps: ForeverCore`. The `--base` form runs on pull requests: a PR that edits a vendored copy by hand fails,
while a consumer that only lags behind core does not block unrelated work. The full form runs on a schedule and reports
the lag. The client-call lint must run from the consumer's tools/typecheck.sh; --base checks this
only when that gate or the lint script changes.
"""

import argparse
import functools
import hashlib
import http.client
import shlex
import subprocess
import sys
import time
import urllib.request
from pathlib import Path
from urllib.parse import urlparse

# A consumer with its addon below its repo root keeps each vendored file at `<folder>/<core path>`. Every other
# consumer mirrors core's paths from its repository root.
CONSUMER_ROOT = {}

# The project rules reach every published addon in the suite.
SUITE_CONSUMERS = (
    "adventure-guide-forever",
    "legacy-forever",
    "shortest-path-forever",
    "skillup-forever",
    "tweaks-forever",
    "field-guide-forever",
    "commissions-forever",
    "macro-assist-forever",
    "gathering-guide-forever",
    "ledger-forever",
    "tradewind-forever",
    "natter-forever",
    "hud-forever",
)
# The dead-code gate also goes to Macro Assist, which has no settings page, and not to Commissions, which has none.
DEADCODE_CONSUMERS = (
    "adventure-guide-forever",
    "legacy-forever",
    "shortest-path-forever",
    "skillup-forever",
    "tweaks-forever",
    "field-guide-forever",
    "macro-assist-forever",
    "gathering-guide-forever",
    "ledger-forever",
    "tradewind-forever",
    "natter-forever",
    "hud-forever",
)
# Consumer path: the repos that carry it. A consumer keeps each file at the same path as core, except where SOURCES
# names the core file it is copied from. The visual-proof workflow is a repository-root file and is only distributed to
# the published addons whose rulesets require it.
VENDORED = {
    "tools/check_core_shared.py": SUITE_CONSUMERS,
    "tools/check_client_load.py": SUITE_CONSUMERS,
    "tools/blizzard_fonts.txt": SUITE_CONSUMERS,
    "tools/check_slash_words.py": SUITE_CONSUMERS,
    "tools/client_slash_words.txt": SUITE_CONSUMERS,
    "tools/check_menu_scroll.py": SUITE_CONSUMERS,
    # The suite's client-call lint, which every addon runs from its own tools/typecheck.sh.
    "tools/lint_client_calls.py": SUITE_CONSUMERS,
    "tools/lint_wowlua.py": SUITE_CONSUMERS,
    "tools/check_font_glyphs.py": SUITE_CONSUMERS,
    # The suite's name: the shared addon is ForeverCore, one word, in every addon's text.
    "tools/check_core_name.py": SUITE_CONSUMERS,
    "tools/check_copy.py": SUITE_CONSUMERS,
    ".github/workflows/core-shared-drift.yml": SUITE_CONSUMERS,
    # The pin manifest, the Python tool project and its lock: every consumer's vendored scripts and CI read them.
    # They sit under tools/, the folder .pkgmeta already ignores, so a vendored development file never changes the
    # package selection or invalidates a recorded visual proof.
    "tools/toolchain.json": SUITE_CONSUMERS,
    "tools/pyproject.toml": SUITE_CONSUMERS,
    "tools/uv.lock": SUITE_CONSUMERS,
    # Dependabot's config, identical in every addon. Its patch and minor updates auto-merge through core's one
    # .github/workflows/dependabot-merge.yml, so no workflow is vendored for it.
    ".github/dependabot.yml": SUITE_CONSUMERS,
    # The required in-game visual check every published consumer's ruleset names. It stays a standalone workflow so a
    # sync-only or dependency PR emits `visual-proof` without that consumer's own `ci.yml` being rewritten.
    ".github/workflows/visual-proof.yml": SUITE_CONSUMERS,
    "tools/deadcode.py": DEADCODE_CONSUMERS,
    "tools/deadcode-allow.txt": DEADCODE_CONSUMERS,
    # The store page's button row (wow-forever-addon/store-page.md), identical on every page.
    "docs/discord-button.png": SUITE_CONSUMERS,
    "docs/github-sponsors-button.png": SUITE_CONSUMERS,
    "docs/kofi-button.png": SUITE_CONSUMERS,
    # GitHub's Sponsor button on every addon repo, pointing at the same GitHub Sponsors and Ko-fi accounts.
    ".github/FUNDING.yml": SUITE_CONSUMERS,
}
# Core keeps the consumers' workflow out of its own .github/workflows, where it would run against core itself.
SOURCES = {
    "tools/check_font_glyphs.py": "tools/consumer/check_font_glyphs.py",
    ".github/workflows/core-shared-drift.yml": "tools/core-shared-drift.yml",
    ".github/workflows/visual-proof.yml": "tools/visual-proof.yml",
    ".github/dependabot.yml": "tools/dependabot-consumer.yml",
    "tools/check_copy.py": ".agents/skills/wow-forever-addon/check_copy.py",
}
# The one out-of-date warning every consumer's Core/Require.lua calls. Consumers carry it as Core/ForeverRequire.lua;
# this repo keeps the source under tools/ so it is development tooling, not a runtime file ForeverCore loads itself.
VENDORED["Core/ForeverRequire.lua"] = SUITE_CONSUMERS
SOURCES["Core/ForeverRequire.lua"] = "tools/consumer/ForeverRequire.lua"

# Every repository this map governs, prefixed consumers included.
KNOWN_CONSUMERS = frozenset(repo for consumers in VENDORED.values() for repo in consumers)
CORE_REPO = "forever-core"


# The drift workflow's checks are enforced by vendoring the workflow itself.
# Only the consumer-owned typecheck.sh needs an invocation check.
REQUIRED_GATE_CHECKS = {
    "tools/lint_client_calls.py": "tools/typecheck.sh",
    "tools/lint_wowlua.py": "tools/typecheck.sh",
    "tools/check_font_glyphs.py": "tools/typecheck.sh",
}


def gate_commands(text):
    """Yield Python script arguments from non-comment shell lines."""
    for line in text.splitlines():
        try:
            tokens = shlex.split(line, comments=True)
        except ValueError:
            continue
        if tokens[:2] == ["uv", "run"]:
            tokens = tokens[2:]
            while tokens and tokens[0].startswith("-"):
                option = tokens.pop(0)
                if option in ("--project", "--group", "--directory", "--python", "--with") and tokens:
                    tokens.pop(0)
        if len(tokens) > 1 and tokens[0] in ("python", "python3"):
            yield tokens[1]


def check_gate_invocations(repo, text, touched=None, paths=None):
    """Check the consumer-owned gate when it or its required script changes."""
    if paths is None:
        paths = paths_for(repo)
    failures = []
    for script, gate in REQUIRED_GATE_CHECKS.items():
        if script not in paths:
            continue
        if touched is not None and not {consumer_path(repo, gate), consumer_path(repo, script)} & touched:
            continue
        if script not in set(gate_commands(text)):
            failures.append(f"{script}: {gate} never runs it; add `python3 {script}`")
    return failures


def source(path):
    """The path in forever-core that the consumer's `path` is copied from."""
    return SOURCES.get(path, path)


def consumer_path(repo, path):
    """Where `repo` keeps the vendored `path`, relative to that consumer repo's root."""
    folder = CONSUMER_ROOT.get(repo)
    return f"{folder}/{path}" if folder else path


def paths_for(repo):
    return [path for path, consumers in VENDORED.items() if repo in consumers]


def consumer_paths(root, repo):
    """The vendored paths this checkout carries: the map's list, or the copies present for an unmapped repo."""
    if repo in KNOWN_CONSUMERS:
        return paths_for(repo)
    return [path for path in VENDORED if (root / consumer_path(repo, path)).is_file()]


def repo_name(value):
    """Return a normalized owner-free GitHub repository name, or None for a malformed or core repo."""
    if not value or "/" in value or any(character.isspace() for character in value):
        return None
    repo = value.lower()
    return None if repo == CORE_REPO else repo


def repo_from_git():
    """Return the GitHub repo name, independent of the checkout directory or worktree name."""
    result = subprocess.run(["git", "remote", "get-url", "origin"], capture_output=True, text=True, check=False)
    if result.returncode:
        return None
    remote = result.stdout.strip()
    if remote.startswith("git@github.com:"):
        name = remote.removeprefix("git@github.com:")
    else:
        parsed = urlparse(remote)
        if parsed.hostname != "github.com":
            return None
        name = parsed.path.lstrip("/")
    name = name.strip("/")
    if name.lower().endswith(".git"):
        name = name[:-4]
    owner, separator, repo = name.partition("/")
    if not separator or owner.lower() != "cjber":
        return None
    return repo_name(repo)


def changed_since(base):
    """Every path that `base...HEAD` adds, changes, renames or deletes."""
    result = subprocess.run(
        ["git", "diff", "--name-only", "--no-renames", f"{base}...HEAD"],
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode:
        raise SystemExit(f"git diff {base}...HEAD failed: {result.stderr.strip()}")
    return set(result.stdout.split())


CORE_URL = "https://github.com/cjber/forever-core"


@functools.cache
def core_main_commit():
    """Main's current commit. The raw host caches a branch path for minutes, so files are read at this SHA.

    A failed lookup is cached as its error, so one network failure costs one `ls-remote`, not one per file.
    """
    try:
        result = subprocess.run(
            ["git", "ls-remote", CORE_URL, "refs/heads/main"],
            capture_output=True,
            text=True,
            timeout=60,
            check=False,
        )
    except subprocess.TimeoutExpired:
        return OSError(f"git ls-remote {CORE_URL} timed out")
    fields = result.stdout.split()
    if result.returncode or not fields:
        return OSError(f"git ls-remote {CORE_URL} failed: {result.stderr.strip()}")
    return fields[0]


# A short body raises HTTPException, which is not an OSError.
FETCH_ERRORS = (OSError, http.client.HTTPException)
# The raw host answers 429 or 503 when many consumers read core at once; both clear within seconds.
RETRY_DELAYS = (2, 8)


def core_main(path):
    commit = core_main_commit()
    if isinstance(commit, OSError):
        raise commit
    url = f"https://raw.githubusercontent.com/cjber/forever-core/{commit}/{source(path)}"
    for delay in (*RETRY_DELAYS, None):
        try:
            with urllib.request.urlopen(url, timeout=60) as response:
                return response.read()
        except FETCH_ERRORS as error:
            # An HTTP status other than throttling or a server fault will not change on a second try.
            status = getattr(error, "code", None)
            if delay is None or (status is not None and status != 429 and status < 500):
                raise
            time.sleep(delay)


def compare(root, repo, paths, fetch=core_main):
    """Return the copies that differ from core, and apart from them the ones core could not be read for."""
    failures, unread = [], []
    for path in paths:
        display = consumer_path(repo, path)
        try:
            expected = fetch(path)
        except FETCH_ERRORS as error:
            unread.append(f"{display}: {error}")
            continue
        target = root / display
        if not target.is_file():
            failures.append(f"{display}: missing here, core {hashlib.sha256(expected).hexdigest()[:12]}")
            continue
        actual = target.read_bytes()
        if actual != expected:
            failures.append(
                f"{display}: consumer {hashlib.sha256(actual).hexdigest()[:12]} "
                f"core {hashlib.sha256(expected).hexdigest()[:12]}"
            )
    return failures, unread


def main(argv=None, fetch=core_main):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--base", help="check only the vendored files that BASE...HEAD changes")
    parser.add_argument("--repo", help="this consumer's repo name (default: infer it from Git origin)")
    arguments = parser.parse_args(argv)

    root = Path.cwd()
    if arguments.repo is not None:
        repo = repo_name(arguments.repo)
        if repo is None:
            raise SystemExit(f"Unknown consumer repo: {arguments.repo}")
    else:
        repo = repo_from_git()
        if repo is None:
            raise SystemExit("Cannot identify a known cjber consumer from git remote; pass --repo explicitly.")
    available = consumer_paths(root, repo)
    if not arguments.base and repo not in KNOWN_CONSUMERS and not available:
        raise SystemExit(f"No vendored files found for consumer repo: {repo}")
    paths = available
    touched = None
    if arguments.base:
        touched = changed_since(arguments.base)
        # An unmapped consumer has no required-path list, so any touched vendored path is checked, including deletions.
        candidates = available if repo in KNOWN_CONSUMERS else VENDORED
        paths = [path for path in candidates if consumer_path(repo, path) in touched]
        if not paths and consumer_path(repo, "tools/typecheck.sh") not in touched:
            print(f"No vendored file changed since {arguments.base}.")
            return 0
    failures, unread = compare(root, repo, paths, fetch)
    gate = root / consumer_path(repo, "tools/typecheck.sh")
    failures += check_gate_invocations(repo, gate.read_text() if gate.is_file() else "", touched, available)
    if failures:
        print("Vendored files differ from forever-core main:\n  " + "\n  ".join(failures))
        print("Change the file in cjber/forever-core, then copy it here with its tools/sync_consumers.py.")
    if unread:
        print("Could not read forever-core main; rerun the check for these unchecked files:\n  " + "\n  ".join(unread))
    if failures:
        return 1
    if unread:
        return 2
    print(f"{len(paths)} vendored files match forever-core main.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
