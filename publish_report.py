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

Steps and checks of the encryption - shared engine D:\\project\\guardrails\\staticrypt_publish.py
(complete page, not encrypted twice, pinned StatiCrypt, no text of the report on the page, decrypts
back byte for byte, re-read after the write). Here - what is Motion's own:
  - the report is finished: data-total-minutes on the page (run_motion_report.ps1 writes it last);
  - the git hooks of this repo are on (core.hooksPath = .githooks): they block a plain page, a
    credential or a person's name in a commit and a push, including a commit made by hand;
  - which file, which folder (docs/), the title of the form.
Blocks (test_publish.py, real November 2026 report): no password file, a 10-char password, hooks
off, an already encrypted page given as the report, an unfinished page (no data-total-minutes).
Passes: the real November report -> docs/Motion_report_2026-11.html, decrypts back to it.
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
GUARDRAILS = os.path.join(os.path.dirname(HERE), "guardrails")
if not os.path.isfile(os.path.join(GUARDRAILS, "staticrypt_publish.py")):
    raise SystemExit("Shared engine not found: %s\\staticrypt_publish.py "
                     "(the guardrails folder must sit next to the report folder)" % GUARDRAILS)
sys.path.insert(0, GUARDRAILS)
import encrypted_page_guard as guard  # noqa: E402
import staticrypt_publish as sp  # noqa: E402
from staticrypt_publish import Refused, PASSWORD_LEN  # noqa: E402,F401  (PASSWORD_LEN: the test)

PINNED_STATICRYPT = "3.5.4"
PASSWORD_FILE = "report_password.txt"
REPORT_RE = re.compile(r"^Motion_report_(\d{4})-(\d{2})\.html$")
DONE_MARK = b'data-total-minutes="'        # written by run_motion_report.ps1 on a finished report
COLORS = ("#667eea", "#764ba2")            # the report's header gradient


def labels(ym):
    y, m = ym.split("-")
    return sp.form_labels("Motion Design · отчёт за %s.%s" % (m, y))


def parse_month(text):
    m = re.fullmatch(r"(0[1-9]|1[0-2])\.(\d{4})", text)
    if not m:
        raise Refused("month must be mm.yyyy (11.2026), got %r" % text)
    return "%s-%s" % (m.group(2), m.group(1))


def read_password(root):
    return sp.read_password(os.path.join(root, PASSWORD_FILE),
                            "First time: python -I publish_report.py --new-password; another "
                            "machine: copy the file from whoever runs the skill")


def check_hooks(root):
    sp.check_hooks(root, "a plain report, a password or a person's name")


def staticrypt():
    return sp.staticrypt_cmd(HERE, PINNED_STATICRYPT)


def decrypt(enc_path, password, out_dir):
    return sp.decrypt(staticrypt(), enc_path, password, out_dir)


def encrypt_month(root, ym, password):
    name = "Motion_report_%s.html" % ym
    plain_path = os.path.join(root, name)
    if not os.path.isfile(plain_path):
        raise Refused("%s not found: build the month first (run_motion_report.ps1)" % name)
    with open(plain_path, "rb") as f:
        plain = f.read()
    if guard.is_encrypted(plain):
        raise Refused("%s is already an encrypted page, not the report: rebuild the month" % name)
    if DONE_MARK not in plain:
        raise Refused("%s has no data-total-minutes: not a finished report, nothing published" % name)
    size, n = sp.encrypt_page(staticrypt(), plain_path, os.path.join(root, "docs", name), password,
                              labels(ym), root, COLORS)
    print("docs/%s: encrypted (%d KB), decrypts back to the report, 0 of %d report "
          "fragments on the page" % (name, size // 1024, n))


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
    pw = sp.write_new_password(path)
    read_password(root)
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
