"""Publish only a commit that passed the repository's complete CI workflow on main and its in-game checks.

Every release, manual or automatic, ships one commit and needs two things for it: the full CI push run on main for that
exact commit, and evidence that its build passed its pre-release checks with no Lua errors. The evidence is either the
committed `.visual-proof.json`, when it verifies against the commit's files and carries passing in-game checks, or the
`headless-smoke` commit status. The proof is bound to file contents, so the proof of a pull request also covers its
merge commit and a release preparation's version bump. A commit whose contents no proof covers waits for the smoke,
and a failed smoke prints what it found, so a release never ships a build that was not checked.

No release goes out while the stores are held. The one switch is `store-hold.json` on ForeverCore's main, read live, so
flipping it needs no sync: only `"held": false` releases, and a file that cannot be read holds.

A version publishes once. The tag names one build, so a release whose GitHub release already carries a package, or
whose version CurseForge already lists, is refused: a re-tagged or re-run version would put a second, different build
under a number players already installed, and their clients never replace it (cjber/skillup-forever#901). Ship the
change as the next version instead.

A published mod's first public release is 1.0.0 and nothing ships below 1.x: a tag whose major version is 0 is refused,
beta tags included.

A manual release may add `--skip-visual-proof` when the only job that failed is `visual-proof`, the recorded
visual proof a maintainer waives on purpose. Every other job must still pass, and the in-game evidence is never skipped.

Any two CurseForge uploads are at least 2 hours apart across the whole account, every game together (the cjber/mods
`## Store safety` rule), so a release is refused while any of the account's projects has a newer file. The projects are
the ones the Core API's search lists for the owner of ForeverCore's project, in every game, so a new one needs no edit.

The CurseForge file listing is read through the Core API with `CURSEFORGE_CORE_API_KEY`; a missing key when a project is
named, or a listing that cannot be read, fails closed.
"""

import argparse
import json
import os
import re
import subprocess
import sys
import urllib.request
from collections.abc import Callable, Iterable
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from pathlib import Path

from . import visual_proof

CI_WORKFLOW = ".github/workflows/ci.yml"
# The commit status that records a commit's pre-release checks; a release needs it green on its exact commit.
SMOKE_CONTEXT = "headless-smoke"
# The one job `--skip-visual-proof` accepts as a failure; it is the recorded visual proof, which a maintainer may
# choose to waive for a release whose change no capture covers yet.
VISUAL_PROOF_JOB = "visual-proof"
# A job with one of these conclusions did not fail its run; any other conclusion, including a missing one, did.
NOT_FAILED = frozenset({"success", "skipped", "neutral"})
HOLD_REPOSITORY = "cjber/forever-core"
HOLD_FILE = "store-hold.json"

# Reads one workflow run's jobs, so `verified` stays a pure decision over data the caller fetched.
JobsFor = Callable[[dict], list[dict]]


def store_hold() -> str | None:
    """Why no release may go out now, or None when ForeverCore's main says the stores are released."""
    path = f"repos/{HOLD_REPOSITORY}/contents/{HOLD_FILE}?ref=main"
    try:
        record = json.loads(
            subprocess.check_output(["gh", "api", "-H", "Accept: application/vnd.github.raw+json", path], text=True)
        )
        if record["held"] is False:
            return None
        return f"store releases are held: {record['reason']}"
    except (OSError, subprocess.CalledProcessError, ValueError, KeyError, TypeError) as error:
        return f"store releases are held: cannot read {HOLD_FILE} on {HOLD_REPOSITORY} main ({error})"


def failed_jobs(jobs: list[dict]) -> list[str]:
    """The names of the jobs that did not pass."""
    return [job.get("name") or "" for job in jobs if job.get("conclusion") not in NOT_FAILED]


def verified(
    runs: list[dict],
    commit: str,
    jobs_for: JobsFor | None = None,
    skip_visual_proof: bool = False,
) -> bool:
    """Whether a full CI push run on main for this exact commit passed.

    `jobs_for` reads one run's jobs and is consulted only when `skip_visual_proof` lets a run that failed solely in
    `visual-proof` pass: at least one job must have failed, and every failed job must be that one. A failure no job
    explains is not a visual-proof failure, so it never passes.
    """
    for run in runs:
        if not (
            run.get("head_sha") == commit
            and run.get("head_branch") == "main"
            and run.get("path") == CI_WORKFLOW
            and run.get("event") == "push"
            and run.get("status") == "completed"
        ):
            continue
        conclusion = run.get("conclusion")
        if conclusion == "success":
            return True
        if skip_visual_proof and conclusion == "failure" and jobs_for is not None:
            failed = failed_jobs(jobs_for(run))
            if failed and all(name == VISUAL_PROOF_JOB for name in failed):
                return True
    return False


def headless_smoke(statuses: list[dict]) -> dict | None:
    """The newest `headless-smoke` status on the commit, or None; the statuses API lists the newest first."""
    return next((status for status in statuses if status.get("context") == SMOKE_CONTEXT), None)


def smoke_refusal(status: dict | None, repository: str, commit: str) -> str | None:
    """Why this commit may not be released yet, or None when its newest release smoke passed."""
    state = (status or {}).get("state")
    if state == "success":
        return None
    if state in (None, "pending"):
        return f"waiting for {SMOKE_CONTEXT} on {commit}"
    return f"{SMOKE_CONTEXT} on {commit} is {state}: {(status or {}).get('description') or 'no description'}"


def proof_refusal(root: Path) -> str | None:
    """Why the checkout's committed proof does not stand in for the headless smoke, or None when it does."""
    problems = visual_proof.proof_problems(root, root / visual_proof.PROOF, release=True)
    return "; ".join(problems) if problems else None


def statuses(repository: str, commit: str) -> list[dict]:
    """Every commit status on the commit, newest first."""
    pages = json.loads(
        subprocess.check_output(
            ["gh", "api", "--paginate", "--slurp", f"repos/{repository}/commits/{commit}/statuses"],
            text=True,
        )
    )
    return [status for page in pages for status in page]


def jobs(repository: str, run_id: int) -> list[dict]:
    """Every job in one workflow run, so a failed run can name the jobs that failed."""
    pages = json.loads(
        subprocess.check_output(
            ["gh", "api", "--paginate", "--slurp", f"repos/{repository}/actions/runs/{run_id}/jobs?per_page=100"],
            text=True,
        )
    )
    return [job for page in pages for job in page["jobs"]]


def release_tag(environ: dict) -> str | None:
    """The tag this run publishes: the pushed tag, or `v` and the version a manual run was given."""
    if environ.get("GITHUB_REF", "").startswith("refs/tags/"):
        return environ.get("GITHUB_REF_NAME") or None
    event = environ.get("GITHUB_EVENT_PATH")
    if not event:
        return None
    version = (json.loads(Path(event).read_text(encoding="utf-8")).get("inputs") or {}).get("version")
    return f"v{version}" if version else None


def below_one(tag: str) -> str | None:
    """Why this tag may not publish: its major version is 0, or None for a 1.x or later release."""
    match = re.fullmatch(r"v(\d+)\.\d+\.\d+(?:-.+)?", tag)
    if match and int(match[1]) == 0:
        return f"{tag} is below 1.0.0; a published mod's first public release is 1.0.0 and nothing ships below 1.x"
    return None


def curseforge_projects(root: Path) -> list[str]:
    """The CurseForge project IDs the root TOC files name; none for an addon that ships only on GitHub."""
    projects = set()
    for toc in sorted(root.glob("*.toc")):
        for line in toc.read_text(encoding="utf-8-sig").splitlines():
            key, _, value = line.removeprefix("##").partition(":")
            if line.startswith("##") and key.strip() == "X-Curse-Project-ID" and value.strip():
                projects.add(value.strip())
    return sorted(projects)


BETA_LABEL = re.compile(r"beta\.\d+")


def names_version(file_name: str, tag: str) -> bool:
    """Whether a package name carries this tag: the packager names files `<Package>-<tag>[-<label>].zip`.

    A beta tag `v1.2.3-beta.1` is its own build: its file does not carry `v1.2.3`, so promoting the beta to the full
    release is not refused as already published."""
    parts = file_name.removesuffix(".zip").split("-")
    wanted = tag.split("-")
    for start in range(len(parts) - len(wanted) + 1):
        if parts[start : start + len(wanted)] != wanted:
            continue
        following = parts[start + len(wanted) :]
        if len(wanted) > 1 or not (following and BETA_LABEL.fullmatch(following[0])):
            return True
    return False


# CurseForge Core API reads; its `index` counts items, not pages.
CF_API = "https://api.curseforge.com/v1"
# Any two CurseForge uploads on the account are at least this far apart.
CF_SPACING = timedelta(hours=2)
# ForeverCore's project. Its one author is the account whose uploads CurseForge counts together.
ACCOUNT_PROJECT = 1796337


def curseforge_get(url: str, key: str) -> dict:
    """One Core API read: send the API key as `x-api-key`, ask for JSON, and decode the response."""
    # A trailing newline makes http.client reject the header, and its escaped key text defeats main's redaction.
    request = urllib.request.Request(url, headers={"x-api-key": key.strip(), "Accept": "application/json"})
    with urllib.request.urlopen(request, timeout=60) as response:
        return json.load(response)


# Reads one Core API URL's JSON, so the reads below stay testable over recorded pages.
Fetch = Callable[[str, str], dict]


def curseforge_pages(url: str, key: str, get: Fetch = curseforge_get) -> list[dict]:
    """Every item of one paginated Core API listing."""
    items, separator = [], "&" if "?" in url else "?"
    while True:
        page = get(f"{url}{separator}index={len(items)}&pageSize=50", key)
        items.extend(page["data"])
        total = page["pagination"]["totalCount"]
        if len(items) >= total:
            return items
        if not page["data"]:
            raise ValueError(f"{url} stopped at {len(items)} of {total} items")


def curseforge_files(project: str, key: str, get: Fetch = curseforge_get) -> list[dict]:
    """Every file item the project lists, across all pages."""
    return curseforge_pages(f"{CF_API}/mods/{project}/files", key, get)


def redacted(error: Exception, key: str) -> str:
    """`error` as text a public log may carry."""
    return str(error).replace(key, "***") or type(error).__name__


def account_projects(key: str) -> list[int]:
    """Every project the account owns, in every game. A search that cannot be trusted to be complete is a ValueError."""
    authors = curseforge_get(f"{CF_API}/mods/{ACCOUNT_PROJECT}", key)["data"]["authors"]
    if len(authors) != 1:
        raise ValueError(f"project {ACCOUNT_PROJECT} has {len(authors)} authors, so the account's owner is unknown")
    owner = authors[0]["id"]

    def owned(game: dict) -> list[dict]:
        return curseforge_pages(f"{CF_API}/mods/search?gameId={game['id']}&primaryAuthorId={owner}", key)

    with ThreadPoolExecutor(8) as pool:
        found = [mod for mods in pool.map(owned, curseforge_pages(f"{CF_API}/games", key)) for mod in mods]
    if any(owner not in [author["id"] for author in mod["authors"]] for mod in found):
        raise ValueError("the project search returned another author's project")
    projects = sorted({mod["id"] for mod in found})
    if ACCOUNT_PROJECT not in projects:
        raise ValueError(f"the project search does not list the account's own project {ACCOUNT_PROJECT}")
    return projects


def spacing_refusal(key: str, now: datetime | None = None, own: Iterable[str] = ()) -> str | None:
    """Why no upload may go now, because the account's newest CurseForge file is under 2 hours old, or None.

    `own` are the releasing repository's projects, read even when the search omits them. Any read that fails is a
    ValueError, so a caller never takes an unread project for a quiet one.
    """

    def listing(project: int) -> list[dict]:
        files = curseforge_files(str(project), key)
        if not files:
            # The API hides the files of an unapproved project, so only a new (1) or approved (4) one is quiet.
            status = curseforge_get(f"{CF_API}/mods/{project}", key)["data"]["status"]
            if status not in (1, 4):
                raise ValueError(f"project {project} has status {status} and lists no files")
        return files

    try:
        projects = sorted({*account_projects(key), *map(int, own)})
        with ThreadPoolExecutor(8) as pool:
            listings = pool.map(listing, projects)
            uploads = [
                # The fraction has any number of digits, which Python 3.10 cannot parse; the seconds are enough.
                (datetime.fromisoformat(item["fileDate"][:19] + "+00:00"), project)
                for project, files in zip(projects, listings, strict=True)
                for item in files
            ]
    except Exception as error:
        raise ValueError(f"cannot read the account's CurseForge uploads: {redacted(error, key)}") from None
    if not uploads:
        return None
    uploaded, project = max(uploads)
    if (now or datetime.now(timezone.utc)) - uploaded >= CF_SPACING:
        return None
    return (
        f"CurseForge project {project} has a file from {uploaded:%Y-%m-%d %H:%M} UTC; "
        "uploads are at least 2 hours apart across the account"
    )


def github_release_assets(repository: str, tag: str) -> list[str] | None:
    """The asset names on the GitHub release for this tag, or None when it has no release, drafts included."""
    pages = json.loads(
        subprocess.check_output(
            ["gh", "api", "--paginate", "--slurp", f"repos/{repository}/releases?per_page=100"],
            text=True,
        )
    )
    for release in (release for page in pages for release in page):
        if release.get("tag_name") == tag:
            return [asset["name"] for asset in release.get("assets", [])]
    return None


def published_refusal(
    tag: str,
    github_assets: list[str] | None,
    store_files: dict[str, list[str]],
) -> str | None:
    """Why this version may not publish, or None when no GitHub package and no CurseForge file carries it yet."""
    packages = [name for name in github_assets or [] if name.endswith(".zip")]
    if packages:
        return f"{tag} is already published on GitHub ({', '.join(packages)}); release the change as the next version"
    for project, names in store_files.items():
        listed = [name for name in names if names_version(name, tag)]
        if listed:
            return (
                f"{tag} is already on CurseForge project {project} ({', '.join(listed)}); "
                "release the change as the next version"
            )
    return None


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--skip-visual-proof",
        action="store_true",
        help=f"accept a completed full CI run on main that failed only in the {VISUAL_PROOF_JOB} job",
    )
    arguments = parser.parse_args(argv)
    repository, commit = os.environ.get("GITHUB_REPOSITORY"), os.environ.get("GITHUB_SHA")
    if not repository or not commit:
        parser.error("GITHUB_REPOSITORY and GITHUB_SHA must identify the release commit")
    hold = store_hold()
    if hold:
        sys.exit(f"Release blocked: {hold}")
    pages = json.loads(
        subprocess.check_output(
            [
                "gh",
                "api",
                "--paginate",
                "--slurp",
                f"repos/{repository}/actions/workflows/ci.yml/runs?head_sha={commit}&event=push&per_page=100",
            ],
            text=True,
        )
    )
    runs = [run for page in pages for run in page["workflow_runs"]]
    skipped = False
    if not verified(runs, commit):
        waived = arguments.skip_visual_proof and verified(
            runs,
            commit,
            jobs_for=lambda run: jobs(repository, run["id"]),
            skip_visual_proof=True,
        )
        if not waived:
            sys.exit("Release blocked: this exact commit needs a successful full CI run on main.")
        skipped = True
    proof = proof_refusal(Path.cwd())
    if proof:
        refusal = smoke_refusal(headless_smoke(statuses(repository, commit)), repository, commit)
        if refusal:
            sys.exit(f"Release blocked: {refusal}; the committed visual proof does not stand in for it: {proof}")
    tag = release_tag(dict(os.environ))
    if tag is None:
        sys.exit("Release blocked: neither a pushed tag nor a manual run's version names the release")
    floor = below_one(tag)
    if floor:
        sys.exit(f"Release blocked: {floor}")
    projects = curseforge_projects(Path.cwd())
    key = os.environ.get("CURSEFORGE_CORE_API_KEY", "")
    if projects and not key:
        sys.exit(
            "Release blocked: CURSEFORGE_CORE_API_KEY is not set; "
            "cannot check the CurseForge project listing for an already-published version"
        )
    store = {}
    for project in projects:
        try:
            store[project] = [item["fileName"] for item in curseforge_files(project, key)]
        except Exception as error:
            sys.exit(f"Release blocked: cannot read the CurseForge files for project {project}: {redacted(error, key)}")
    refusal = published_refusal(tag, github_release_assets(repository, tag), store)
    if refusal:
        sys.exit(f"Release blocked: {refusal}")
    if projects:
        try:
            refusal = spacing_refusal(key, own=projects)
        except ValueError as error:
            sys.exit(f"Release blocked: {error}")
        if refusal:
            sys.exit(f"Release blocked: {refusal}")
    if skipped:
        print(f"Release skips the failed {VISUAL_PROOF_JOB} job on {commit}: --skip-visual-proof was given")
    detail = f" (skipping {VISUAL_PROOF_JOB})" if skipped else ""
    evidence = f"{SMOKE_CONTEXT} passed" if proof else f"{visual_proof.PROOF} proves the build"
    print(
        f"Release verified: full CI passed on main{detail} and {evidence} at {commit}, and {tag} is not published yet"
    )
