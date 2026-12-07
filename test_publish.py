#!/usr/bin/env python3
"""Thin test of what reaches the public repo: the report only behind a password, no names of people.

Engines: D:\\project\\guardrails\\encrypted_page_guard.py, known_names_guard.py, secret_scan.py.
Here: publish_report.py, names_guard.py and .githooks.
Run: python -I test_publish.py     (offline, writes only to a temp folder, ~10 s; StatiCrypt hashes
the password 600 000 times on every encrypt and decrypt)

Real data in fixtures/publish/ (local only: names and hours, fixtures/ is not in git):
  Motion_report_2026-11.html  - the November 2026 report as built 07.12.2026 16:24
  history_before_staticrypt_2026-12-07.bundle - the repo history that was public on 07.12.2026
Names of people: fixtures/motion/motion_2026-11.json and the local month data (names_guard.local_names).
The password of the test pages and the names are never printed.
"""
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
GUARDRAILS = os.path.join(os.path.dirname(HERE), "guardrails")
sys.path.insert(0, GUARDRAILS)
sys.path.insert(0, HERE)
import encrypted_page_guard as g  # noqa: E402
import known_names_guard as k  # noqa: E402
import names_guard as ng  # noqa: E402
import publish_report as p  # noqa: E402

FIX = os.path.join(HERE, "fixtures", "publish")
PLAIN_FIX = os.path.join(FIX, "Motion_report_2026-11.html")
BUNDLE_FIX = os.path.join(FIX, "history_before_staticrypt_2026-12-07.bundle")
ENV = dict(os.environ, GUARDRAILS_DIR=GUARDRAILS.replace("\\", "/"))
fails = []


def ok(cond, label):
    print(("  OK   " if cond else "  FAIL ") + label)
    if not cond:
        fails.append(label)


def run(cmd, cwd, stdin=None):
    r = subprocess.run(cmd, cwd=cwd, env=ENV, capture_output=True, input=stdin)
    return r.returncode, (r.stdout + r.stderr).decode("utf-8", "replace")


def git(cwd, *args):
    return run(["git"] + list(args), cwd)


def publish(root, *args):
    return run([sys.executable, "-I", os.path.join(HERE, "publish_report.py"), "--root", root]
               + list(args), HERE)


def read(path):
    with open(path, "rb") as f:
        return f.read()


def write(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(data)


for f in (PLAIN_FIX, BUNDLE_FIX):
    if not os.path.isfile(f):
        raise SystemExit("fixture missing: %s (local only, see the docstring)" % f)
plain = read(PLAIN_FIX)
tmp = tempfile.mkdtemp(prefix="test_publish_")
try:
    # ---------------------------------------------------------------- publisher, temp repo
    work = os.path.join(tmp, "work")
    os.makedirs(work)
    git(work, "init", "-q", "-b", "main")
    git(work, "config", "user.name", "test")
    git(work, "config", "user.email", "test@example.invalid")
    shutil.copytree(os.path.join(HERE, ".githooks"), os.path.join(work, ".githooks"))
    shutil.copyfile(os.path.join(HERE, ".gitignore"), os.path.join(work, ".gitignore"))
    shutil.copyfile(os.path.join(HERE, "names_guard.py"), os.path.join(work, "names_guard.py"))
    os.makedirs(os.path.join(work, "fixtures", "motion"))          # the names source (ignored by git)
    shutil.copyfile(os.path.join(HERE, "fixtures", "motion", "motion_2026-11.json"),
                    os.path.join(work, "fixtures", "motion", "motion_2026-11.json"))
    write(os.path.join(work, "Motion_report_2026-11.html"), plain)
    docs_page = os.path.join(work, "docs", "Motion_report_2026-11.html")

    print("publish_report.py MUST BLOCK")
    c, out = publish(work, "11.2026")
    ok(c == 1 and "hooks are off" in out, "hooks off (core.hooksPath not set)")
    git(work, "config", "core.hooksPath", ".githooks")
    c, out = publish(work, "11.2026")
    ok(c == 1 and "report_password.txt not found" in out, "no password file")
    write(os.path.join(work, "report_password.txt"), b"short-pass")
    c, out = publish(work, "11.2026")
    ok(c == 1 and "shorter than 16" in out, "a 10-character password")
    c, out = publish(work, "--new-password")
    ok(c == 1 and "already exists" in out, "--new-password over an existing password file")
    c, out = publish(work, "2026-11")
    ok(c == 1 and "mm.yyyy" in out, "month 2026-11 instead of 11.2026")
    ok(not os.path.exists(docs_page), "nothing written to docs/ by the refused runs")
    c, out = publish(work, "--new-password", "--replace")
    pw = p.read_password(work)
    ok(c == 0 and len(pw) == p.PASSWORD_LEN and pw not in out,
       "--new-password --replace: 24 characters, not printed")
    write(os.path.join(work, "Motion_report_2026-10.html"), plain.replace(p.DONE_MARK, b"data-x=\""))
    c, out = publish(work, "10.2026")
    ok(c == 1 and "not a finished report" in out
       and not os.path.exists(os.path.join(work, "docs", "Motion_report_2026-10.html")),
       "an unfinished page (no data-total-minutes)")
    os.remove(os.path.join(work, "Motion_report_2026-10.html"))

    print("publish_report.py MUST PASS")
    c, out = publish(work, "11.2026")
    ok(c == 0 and os.path.isfile(docs_page), "the real November report -> docs/")
    enc = read(docs_page) if os.path.isfile(docs_page) else b""
    ok(g.is_encrypted(enc), "docs/ page is a StatiCrypt page")
    ok(p.decrypt(docs_page, pw, os.path.join(tmp, "dec_ok")) == plain,
       "the password alone opens it, byte for byte the report")
    ok(p.decrypt(docs_page, "a-wrong-password-123456", os.path.join(tmp, "dec_bad")) is None,
       "a wrong password does not open it")
    ok(pw.encode() not in enc and b"report_password" not in enc, "the password is not on the page")

    write(os.path.join(work, "Motion_report_2026-09.html"), enc)
    c, out = publish(work, "09.2026")
    ok(c == 1 and "already an encrypted page" in out,
       "MUST BLOCK: an encrypted page given as the report (it would be encrypted twice)")
    os.remove(os.path.join(work, "Motion_report_2026-09.html"))

    # ---------------------------------------------------------------- engine on the real pages
    print("encrypted_page_guard MUST BLOCK")
    ok(not g.is_encrypted(plain), "the plain November report is not encrypted")
    probs, n = g.check_page(plain, plain)
    ok(len(probs) == 2 and n > 400, "the plain report given as the encrypted page (%d fragments)" % n)
    frag = max(g.fragments(plain), key=len)
    probs, _ = g.check_page(plain, enc + b"<p>" + frag + b"</p>")
    ok(any("text fragment" in x for x in probs), "the encrypted page with one line of the report on it")
    fake = plain + b'<!-- "staticryptEncryptedMsgUniqueVariableName":"' + b"ab" * 64 + b'" -->'
    ok(not g.is_encrypted(fake), "the plain report that quotes a StatiCrypt payload")
    print("encrypted_page_guard MUST PASS")
    probs, n = g.check_page(plain, enc, p.labels("2026-11").values())
    ok(probs == [] and n > 400, "the real encrypted page: 0 of %d fragments on it" % n)
    probs, _ = g.check_page(plain, enc + frag, [frag.decode("utf-8")])
    ok(probs == [], "a report fragment that is the caller's own form label")

    # ---------------------------------------------------------------- hooks, temp repo + remote
    print("hooks MUST BLOCK / PASS")
    c, out = git(work, "add", "-A")
    c, out = git(work, "commit", "-q", "-m", "clean")
    files = git(work, "ls-files")[1].split()
    ok(c == 0 and "docs/Motion_report_2026-11.html" in files
       and "Motion_report_2026-11.html" not in files and "report_password.txt" not in files
       and ".staticrypt.json" in files,
       "PASS: git add -A + commit: encrypted page and salt in, plain report and password out")
    clean = git(work, "rev-parse", "HEAD")[1].strip()
    git(work, "add", "-f", "Motion_report_2026-11.html")
    c, out = git(work, "commit", "-q", "-m", "plain")
    ok(c != 0 and git(work, "rev-parse", "HEAD")[1].strip() == clean,
       "BLOCK: commit of the plain report added with -f")
    git(work, "reset", "-q")
    git(work, "add", "-f", "report_password.txt")
    c, out = git(work, "commit", "-q", "-m", "pw")
    ok(c != 0 and "password-file" in out and pw not in out,
       "BLOCK: commit of report_password.txt added with -f (secret_scan), password not printed")
    git(work, "reset", "-q")
    git(work, "add", "-f", "Motion_report_2026-11.html")
    c, _ = git(work, "commit", "-q", "--no-verify", "-m", "plain, hooks skipped")
    git(work, "rm", "-q", "--cached", "Motion_report_2026-11.html")
    c, out = git(work, "commit", "-q", "-m", "drop plain")
    ok(c == 0, "PASS: commit that deletes a plain page")
    remote = os.path.join(tmp, "remote.git")
    git(tmp, "init", "-q", "--bare", remote)
    git(work, "remote", "add", "origin", remote)
    c, out = git(work, "push", "-q", "origin", "main")
    ok(c != 0 and "BLOCKED" in out and git(remote, "show-ref")[1].strip() == "",
       "BLOCK: push of main - a commit made with --no-verify carries the plain report")
    c, out = git(work, "push", "-q", "origin", clean + ":refs/heads/clean")
    ok(c == 0, "PASS: push of the clean commit")

    # ---------------------------------------------------------------- names of people
    print("names MUST BLOCK / PASS")
    names = ng.local_names(HERE)
    rx = k.patterns(names)
    ok(len(names) >= 20, "names of people found in local data: %d" % len(names))
    old = os.path.join(tmp, "old")
    git(tmp, "clone", "-q", BUNDLE_FIX, old)
    old_test = git(old, "show", "HEAD:test_motion_rules.ps1")[1]
    git(work, "checkout", "-q", "-b", "names", clean)
    write(os.path.join(work, "test_motion_rules.ps1"), old_test.encode("utf-8"))
    git(work, "add", "test_motion_rules.ps1")
    c, out = git(work, "commit", "-q", "-m", "old test")
    ok(c != 0 and "name(s) of real people" in out and not any(n in out for n in names),
       "BLOCK: the public test_motion_rules.ps1 of 07.12.2026 (names with minutes), no name printed")
    shutil.copyfile(os.path.join(HERE, "test_motion_rules.ps1"), os.path.join(work, "test_motion_rules.ps1"))
    git(work, "add", "test_motion_rules.ps1")
    c, out = git(work, "commit", "-q", "-m", "test with gids")
    ok(c == 0, "PASS: the same test with user gids instead of names")
    someone = sorted(names)[0]
    write(os.path.join(work, "notes.md"), b"checked\n")
    git(work, "add", "notes.md")
    c, out = git(work, "commit", "-q", "-m", "checked with " + someone.lower())
    c, out = git(work, "push", "-q", "origin", "names")
    ok(c != 0 and "commit message" in out and someone not in out,
       "BLOCK: push of a commit whose message names a person (lower case)")
    surname = [n for n in names if len(n.split()[-1]) >= 4][0].split()[-1]
    ok(len(rx.findall("logged by " + surname)) == 1, "BLOCK: a surname alone")
    first = [n for n in names if len(n.split()[0]) >= 4][0].split()[0]
    ok(rx.findall(first + "'s 64 h drop out") == [], "PASS: a first name alone")
    ok(rx.findall("Vlad and Niki, Black Snow, Arrow Traffic") == [], "PASS: game names of the report")
    ok(k.count_hits(enc, rx) == 0, "PASS: the encrypted page (checked by the other guard)")
    empty = os.path.join(tmp, "empty")
    os.makedirs(empty)
    git(empty, "init", "-q")
    c, out = run([sys.executable, "-I", os.path.join(HERE, "names_guard.py"), "--root", empty, "staged"], HERE)
    ok(c == 1 and "nothing to check" in out, "BLOCK: no names in local data (fresh clone, no month built)")

    # ---------------------------------------------------------------- real public history
    print("history MUST BLOCK / PASS")
    bad, ncommits, _ = g.check_history(old, ["--all"])
    paths = {path for _, path in bad}
    ok("Motion_report_2026-11.html" in paths and any(x.startswith("ART_report_") for x in paths),
       "BLOCK: the history public on 07.12.2026 (%d commits): Motion report + ART reports" % ncommits)
    bad, ncommits, _ = g.check_history(HERE, ["--all"])
    ok(bad == [], "PASS: this repo now, every branch (%d commits): no plain page" % ncommits)
    found, _ = k.check_history(old, ["--all"], rx)
    places = {x[1] for x in found}
    ok({"test_motion_rules.ps1", "motion_rules.ps1"} <= places
       and ".claude/skills/weekly_Motion_report/SKILL.md" in places,
       "BLOCK: names in the history public on 07.12.2026 (%d places)" % len(found))
    found, ncommits = k.check_history(HERE, ["--all"], rx)
    ok(found == [], "PASS: this repo now, every branch (%d commits): no names" % ncommits)
finally:
    shutil.rmtree(tmp, ignore_errors=True)

print()
if fails:
    print("FAILED %d check(s)" % len(fails))
    sys.exit(1)
print("all checks passed")
