#!/usr/bin/env python3
"""The place and route runs listed in flow/full/runs.txt.

  layouts.py list [GROUP...]    name and arguments of the runs
  layouts.py items [GROUP...]   the same as a JSON list, for `gh workflow run batch.yml -f kind=layout -f items=...`
  layouts.py run [GROUP...]     runs them here one after the other; finished runs are left alone
  layouts.py missing            the runs without a result in $RVP_WORK/full

A run takes 30 to 90 minutes on four cores, so all of them take days here and an hour or two on hosted
runners. Run through scripts/layouts.sh.
"""
import argparse
import json
import os
import pathlib
import shlex
import subprocess
import sys

REPO = pathlib.Path(__file__).resolve().parent.parent


def runs(groups=()):
    """[(group, name, arguments)] in the order of the file."""
    out = []
    for line in (REPO / "flow/full/runs.txt").read_text(encoding="utf-8").splitlines():
        if line.strip() and not line.startswith("#"):
            group, name, args = line.split(" ", 2)
            out.append((group, name, args))
    names = [n for _, n, _ in out]
    if len(set(names)) != len(names) or set(groups) - {g for g, _, _ in out}:
        raise SystemExit("layouts.py: a name twice in flow/full/runs.txt, or no such group")
    return [r for r in out if not groups or r[0] in groups]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("command", choices=["list", "items", "run", "missing"])
    ap.add_argument("groups", nargs="*")
    args = ap.parse_args()
    todo = runs(args.groups)
    if args.command == "items":
        print(json.dumps([f"{name} {rest}" for _, name, rest in todo]))
        return 0
    if args.command == "list":
        print("\n".join(" ".join(r) for r in todo))
        return 0
    done = pathlib.Path(os.environ["RVP_WORK"]) / "full"
    todo = [r for r in todo if not (done / r[1] / "summary.json").exists()]
    if args.command == "missing":
        print("\n".join(" ".join(r) for r in todo))
        return 1 if todo else 0
    for _, name, rest in todo:    # a layout that is not clean is a result; one without a summary is a failure
        subprocess.run(["bash", REPO / "scripts/harden.sh", "run", name, *shlex.split(rest)], stdin=subprocess.DEVNULL)
        if not (done / name / "summary.json").exists():
            print(f"layouts.py: {name} did not finish")
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
