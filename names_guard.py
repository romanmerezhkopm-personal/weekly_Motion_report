#!/usr/bin/env python3
"""names_guard.py - no name of this report's people in a commit or a push (the repo is public).

Engine: D:\\project\\guardrails\\known_names_guard.py (what counts as a hit, where to look). Here: where
the names come from - local data only, none of it in git:
  known_people.json           the Motion Design team, excluded members included (every run writes it)
  motion_time_data_*.json     everyone who logged time on the project, team or not
  fixtures/motion/*.json      the frozen team and time entries of the tests
Fewer than MIN_NAMES names found = BLOCKED: nothing to check against (build a month first).

  python -I names_guard.py staged               git pre-commit
  python -I names_guard.py pre-push <remote>    git pre-push (reads the hook's stdin)
  python -I names_guard.py history <rev>...     e.g. --all
  (--root <folder> - another copy of the repo; GUARDRAILS_DIR - another engine folder; the test uses both)
"""
import glob
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
GUARDRAILS = os.environ.get("GUARDRAILS_DIR") or os.path.join(os.path.dirname(HERE), "guardrails")
if not os.path.isfile(os.path.join(GUARDRAILS, "known_names_guard.py")):
    raise SystemExit("BLOCKED: shared engine not found: %s/known_names_guard.py" % GUARDRAILS)
sys.path.insert(0, GUARDRAILS)
import encrypted_page_guard as epg  # noqa: E402
import known_names_guard as kng  # noqa: E402

MIN_NAMES = 5


def collect(o, out):
    """Person names in the data JSON: "team" {gid: name}, created_by.name of time entries, keys of
    by_logger / outside_by_logger. Only these fields: other strings there are games and tasks
    ("Arrow Traffic" taken as a name would block every mention of the game)."""
    if isinstance(o, list):
        for x in o:
            collect(x, out)
    elif isinstance(o, dict):
        cb = o.get("created_by")
        if isinstance(cb, dict) and isinstance(cb.get("name"), str):
            out.add(cb["name"])
        for key in ("by_logger", "outside_by_logger"):
            if isinstance(o.get(key), dict):
                out.update(o[key].keys())
        if isinstance(o.get("team"), dict):
            out.update(v for v in o["team"].values() if isinstance(v, str))
        for v in o.values():
            if isinstance(v, (dict, list)):
                collect(v, out)


def local_names(root):
    names = set()
    known = os.path.join(root, "known_people.json")       # a plain list of names, written by the run
    if os.path.isfile(known):
        with open(known, encoding="utf-8-sig") as fh:
            names.update(x for x in json.load(fh) if isinstance(x, str))
    files = (glob.glob(os.path.join(root, "motion_time_data_*.json"))
             + glob.glob(os.path.join(root, "fixtures", "motion", "*.json")))
    for f in files:
        if os.path.isfile(f):
            with open(f, encoding="utf-8-sig") as fh:
                collect(json.load(fh), names)
    return {n for n in names if len(n.split()) >= 2 and not n.startswith("(")}


def main(argv):
    root = HERE
    if "--root" in argv:
        i = argv.index("--root")
        root = os.path.abspath(argv[i + 1])
        argv = argv[:i] + argv[i + 2:]
    if not argv or argv[0] not in ("staged", "pre-push", "history"):
        raise SystemExit(__doc__)
    names = local_names(root)
    if len(names) < MIN_NAMES:
        print("BLOCKED: %d names of people in local data (known_people.json, motion_time_data_*.json) - "
              "nothing to check the commit against. Build a month first." % len(names))
        return 1
    rx = kng.patterns(names)
    if argv[0] == "staged":
        return kng.report(kng.check_staged(root, rx), "staged (%d names)" % len(names))
    if argv[0] == "pre-push":
        revs = epg.prepush_revs(sys.stdin.read(), argv[1])
        if not revs:
            print("known_names_guard pre-push: nothing to send")
            return 0
    else:
        revs = argv[1:]
    found, n = kng.check_history(root, revs, rx)
    return kng.report(found, "%s (%d commits, %d names)" % (argv[0], n, len(names)))


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
