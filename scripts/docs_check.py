#!/usr/bin/env python3
"""Every file that a document of this repository names has to exist: the targets of links, and paths in backquotes that
begin with a folder of the repository. A result that is quoted before it has been recorded shows up here.

  docs_check.py
"""
import pathlib
import re
import sys

REPO = pathlib.Path(__file__).resolve().parent.parent
FOLDERS = "cache|docs|flow|formal|fpga|results|rtl|scripts|sw|tb"


def missing(doc):
    text = doc.read_text(encoding="utf-8")
    links = [(u, doc.parent / u) for u in re.findall(r"\]\(([^)#\s]+)(?:#[^)]*)?\)", text) if not re.match(r"\w+:", u)]
    paths = [(u, REPO / u) for u in re.findall(rf"`((?:{FOLDERS})/[\w./-]+)`", text)]
    # A path can also be relative to results/, as in the tables of README.md.
    return sorted({u for u, p in links + paths if not p.exists() and not (REPO / "results" / u).exists()})


def main():
    docs = [REPO / "README.md", REPO / "PROGRESS.md", *sorted((REPO / "docs").rglob("*.md"))]
    bad = [(d, u) for d in docs for u in missing(d)]
    for d, u in bad:
        print(f"docs_check.py: {d.relative_to(REPO)} names {u}, which does not exist")
    print(f"docs_check: {len(docs)} documents, {len(bad)} names without a file")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
