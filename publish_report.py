#!/usr/bin/env python3
"""publish_report.py - put the Motion report behind a password for GitHub Pages.

  python -I publish_report.py 11.2026                  Motion_report_2026-11.html -> docs/ (encrypted)
  python -I publish_report.py --all                    the same for every plain report in this folder
  python -I publish_report.py --new-password           create report_password.txt (refused if it exists)
  python -I publish_report.py --new-password --replace new password + re-encrypt every page in docs/
  (--root <folder> - work on another folder; the test uses it)

The plain report (Motion_report_YYYY-MM.html, names and hours) stays on this machine: .gitignore
keeps it out of git. GitHub Pages serves main:/docs, so docs/Motion_report_YYYY-MM.html keeps the
old link .../weekly_Motion_report/Motion_report_YYYY-MM.html, but opens a password form.
Nothing leaves the machine here: commit and push stay manual, by the word of whoever runs the skill.
The password is never printed: whoever runs the skill opens report_password.txt and passes it on.

Before a page is written to docs/ (all checks block, nothing is written on failure):
  - the plain report is a finished report (data-total-minutes on the page), not an encrypted page;
  - the password file has 16+ characters;
  - git hooks of this repo are on (core.hooksPath = .githooks): they block a plain page or a
    credential in a commit or a push, including a commit made by hand;
  - StatiCrypt is exactly PINNED_STATICRYPT (npm ci);
  - D:\\project\\guardrails\\encrypted_page_guard.py: the page is encrypted, no text of the report on it;
  - round trip: decrypting the page with the password gives the plain report byte for byte;
  - after the write: docs/ file re-read, same bytes as checked.
Blocks (test_publish.py, real November 2026 report): no password file, a 10-char password, hooks
off, an already encrypted page given as the report, an unfinished page (no data-total-minutes).
Passes: the real November report -> docs/Motion_report_2026-11.html, decrypts back to it.
"""
import hashlib
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
GUARDRAILS = os.path.join(os.path.dirname(HERE), "guardrails")
if not os.path.isfile(os.path.join(GUARDRAILS, "encrypted_page_guard.py")):
    raise SystemExit("Shared engine not found: %s\\encrypted_page_guard.py "
                     "(the guardrails folder must sit next to the report folder)" % GUARDRAILS)
sys.path.insert(0, GUARDRAILS)
import encrypted_page_guard as guard  # noqa: E402

PINNED_STATICRYPT = "3.5.4"
PASSWORD_FILE = "report_password.txt"
PASSWORD_MIN = 16
PASSWORD_LEN = 24
PASSWORD_ALPHABET = "abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"  # no 0/O, 1/l/I
REPORT_RE = re.compile(r"^Motion_report_(\d{4})-(\d{2})\.html$")
DONE_MARK = b'data-total-minutes="'        # written by run_motion_report.ps1 on a finished report
COLORS = ("#667eea", "#764ba2")            # the report's header gradient


def labels(ym):
    """Text of the password form. Public: no names, no numbers from the report."""
    y, m = ym.split("-")
    return {
        "title": "Motion Design \u00b7 \u043e\u0442\u0447\u0451\u0442 \u0437\u0430 %s.%s" % (m, y),
        "instructions": "\u041e\u0442\u0447\u0451\u0442 \u0437\u0430\u043a\u0440\u044b\u0442 "
                        "\u043f\u0430\u0440\u043e\u043b\u0435\u043c.",
        "button": "\u041e\u0442\u043a\u0440\u044b\u0442\u044c",
        "placeholder": "\u041f\u0430\u0440\u043e\u043b\u044c",
        "error": "\u041d\u0435\u0432\u0435\u0440\u043d\u044b\u0439 \u043f\u0430\u0440\u043e\u043b\u044c",
        "remember": "\u0417\u0430\u043f\u043e\u043c\u043d\u0438\u0442\u044c \u043d\u0430 "
                    "\u044d\u0442\u043e\u043c \u0443\u0441\u0442\u0440\u043e\u0439\u0441\u0442\u0432\u0435",
        "toggle-hide": "\u0421\u043a\u0440\u044b\u0442\u044c \u043f\u0430\u0440\u043e\u043b\u044c",
        "toggle-show": "\u041f\u043e\u043a\u0430\u0437\u0430\u0442\u044c "
                       "\u043f\u0430\u0440\u043e\u043b\u044c",
    }


class Refused(Exception):
    pass


def parse_month(text):
    m = re.fullmatch(r"(0[1-9]|1[0-2])\.(\d{4})", text)
    if not m:
        raise Refused("month must be mm.yyyy (11.2026), got %r" % text)
    return "%s-%s" % (m.group(2), m.group(1))


def read_password(root):
    path = os.path.join(root, PASSWORD_FILE)
    if not os.path.isfile(path):
        raise Refused("%s not found. First time: python -I publish_report.py --new-password; "
                      "another machine: copy the file from whoever runs the skill" % PASSWORD_FILE)
    with open(path, encoding="utf-8-sig") as f:
        pw = f.read().strip()
    if len(pw) < PASSWORD_MIN:
        raise Refused("%s: password shorter than %d characters - the page is public and can be "
                      "attacked offline; make a new one with --new-password --replace"
                      % (PASSWORD_FILE, PASSWORD_MIN))
    return pw


def check_hooks(root):
    r = subprocess.run(["git", "-C", root, "config", "--get", "core.hooksPath"],
                       capture_output=True, text=True)
    if r.stdout.strip() != ".githooks":
        raise Refused("git hooks are off in %s: run  git config core.hooksPath .githooks  "
                      "(they block a plain report or a password in a commit and a push)" % root)


def staticrypt():
    node = shutil.which("node")
    if not node:
        raise Refused("Node.js not found (needed for StatiCrypt): install Node.js LTS")
    pkg = os.path.join(HERE, "node_modules", "staticrypt")
    try:
        with open(os.path.join(pkg, "package.json"), encoding="utf-8") as f:
            version = json.load(f)["version"]
    except OSError:
        raise Refused("StatiCrypt not installed: run  npm ci  in %s" % HERE)
    if version != PINNED_STATICRYPT:
        raise Refused("StatiCrypt %s installed, %s pinned: run  npm ci  in %s"
                      % (version, PINNED_STATICRYPT, HERE))
    return [node, os.path.join(pkg, "cli", "index.js")]


def run_staticrypt(args, password, cwd):
    """cwd = the report folder: StatiCrypt 3.5.4 joins cwd with the -c path even when that path is
    absolute (D:/.../D:/.../.staticrypt.json, ENOENT, 07.12.2026), so -c stays relative."""
    env = dict(os.environ, STATICRYPT_PASSWORD=password)
    r = subprocess.run(staticrypt() + args, env=env, capture_output=True, cwd=cwd)
    return r.returncode, (r.stdout + r.stderr).decode("utf-8", "replace")


SALT_RE = re.compile(rb'"staticryptSaltUniqueVariableName"\s*:\s*"([0-9a-f]{32})"')


def decrypt(enc_path, password, out_dir):
    """Plain bytes of a StatiCrypt page, or None if the password does not open it.
    Only the password and the page itself, like a browser: the salt is taken from the page.
    (StatiCrypt --decrypt hashes the password with the salt of its config file, and with
    -c false - with a random one; a page then never decrypts, 07.12.2026.)"""
    with open(enc_path, "rb") as f:
        m = SALT_RE.search(f.read())
    if not m:
        return None
    os.makedirs(out_dir, exist_ok=True)
    run_staticrypt([enc_path, "--decrypt", "-d", out_dir, "-c", "false",
                    "-s", m.group(1).decode()], password, out_dir)
    out = os.path.join(out_dir, os.path.basename(enc_path))
    if not os.path.isfile(out):
        return None
    with open(out, "rb") as f:
        return f.read()


def encrypt_month(root, ym, password):
    name = "Motion_report_%s.html" % ym
    plain_path = os.path.join(root, name)
    if not os.path.isfile(plain_path):
        raise Refused("%s not found: build the month first (run_motion_report.ps1)" % name)
    with open(plain_path, "rb") as f:
        plain = f.read()
    if guard.is_encrypted(plain):
        raise Refused("%s is already an encrypted page, not the report: rebuild the month"
                      % name)
    if DONE_MARK not in plain:
        raise Refused("%s has no data-total-minutes: not a finished report, nothing published"
                      % name)
    lab = labels(ym)
    tmp = tempfile.mkdtemp(prefix="motion_publish_")
    try:
        src = os.path.join(tmp, "in", name)
        os.makedirs(os.path.dirname(src))
        shutil.copyfile(plain_path, src)
        args = [src, "-d", os.path.join(tmp, "enc"), "-c", ".staticrypt.json",
                "--template-color-primary", COLORS[0], "--template-color-secondary", COLORS[1]]
        for key, value in lab.items():
            args += ["--template-" + key, value]
        code, out = run_staticrypt(args, password, root)
        enc_path = os.path.join(tmp, "enc", name)
        if code != 0 or not os.path.isfile(enc_path):
            raise Refused("StatiCrypt failed (exit %d): %s" % (code, out.strip()[-300:]))
        with open(enc_path, "rb") as f:
            enc = f.read()
        problems, n = guard.check_page(plain, enc, lab.values())
        if problems:
            raise Refused("%s: %s" % (name, "; ".join(problems)))
        if decrypt(enc_path, password, os.path.join(tmp, "dec")) != plain:
            raise Refused("%s: the encrypted page does not decrypt back to the report" % name)
        docs = os.path.join(root, "docs")
        os.makedirs(docs, exist_ok=True)
        target = os.path.join(docs, name)
        part = target + ".part"
        with open(part, "wb") as f:
            f.write(enc)
        os.replace(part, target)
        with open(target, "rb") as f:
            back = f.read()
        if hashlib.sha256(back).digest() != hashlib.sha256(enc).digest() or \
                not guard.is_encrypted(back):
            raise Refused("docs/%s: re-read after the write differs from the checked page" % name)
        print("docs/%s: encrypted (%d KB), decrypts back to the report, 0 of %d report "
              "fragments on the page" % (name, len(enc) // 1024, n))
    finally:
        shutil.rmtree(tmp, ignore_errors=True)      # the temp copy holds the plain report


def months_in(folder):
    if not os.path.isdir(folder):
        return []
    return sorted("%s-%s" % m.groups() for m in map(REPORT_RE.match, os.listdir(folder)) if m)


def new_password(root, replace):
    path = os.path.join(root, PASSWORD_FILE)
    if os.path.exists(path) and not replace:
        raise Refused("%s already exists - the pages in docs/ use it. To change the password: "
                      "--new-password --replace (re-encrypts every page)" % PASSWORD_FILE)
    published = months_in(os.path.join(root, "docs"))
    missing = [ym for ym in published if ym not in months_in(root)]
    if replace and missing:
        raise Refused("no plain report here for %s: the new password could not re-encrypt them. "
                      "Restore the plain files first (decrypt with the old password), then repeat"
                      % ", ".join(missing))
    pw = "".join(secrets.choice(PASSWORD_ALPHABET) for _ in range(PASSWORD_LEN))
    part = path + ".part"
    with open(part, "w", encoding="utf-8", newline="") as f:
        f.write(pw)
    os.replace(part, path)
    if read_password(root) != pw:
        raise Refused("%s: re-read after the write differs" % PASSWORD_FILE)
    print("%s: new password, %d characters (not shown: open the file)" % (PASSWORD_FILE, len(pw)))
    if replace:
        check_hooks(root)
        for ym in published:
            encrypt_month(root, ym, pw)
        print("re-encrypted %d page(s) with the new password: %s"
              % (len(published), ", ".join(published) or "none"))


def main(argv):
    root = HERE
    if "--root" in argv:
        i = argv.index("--root")
        root = os.path.abspath(argv[i + 1])
        argv = argv[:i] + argv[i + 2:]
    try:
        if "--new-password" in argv:
            new_password(root, "--replace" in argv)
            return 0
        if argv == ["--all"]:
            todo = months_in(root)
            if not todo:
                raise Refused("no Motion_report_YYYY-MM.html in %s" % root)
        elif len(argv) == 1:
            todo = [parse_month(argv[0])]
        else:
            raise SystemExit(__doc__)
        check_hooks(root)
        pw = read_password(root)
        for ym in todo:
            encrypt_month(root, ym, pw)
        return 0
    except Refused as e:
        print("REFUSED: %s" % e)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
