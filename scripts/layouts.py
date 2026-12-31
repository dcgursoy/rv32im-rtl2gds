#!/usr/bin/env python3
"""The place and route runs listed in flow/full/runs.txt.

  layouts.py list [GROUP...]    name and arguments of the runs
  layouts.py items [GROUP...]   the same as a JSON list, for `gh workflow run batch.yml -f kind=layout -f items=...`
  layouts.py run [GROUP...]     runs them here one after the other; finished runs are left alone
  layouts.py missing            the runs without a result in $RVP_WORK/full
  layouts.py report             results/full/: the clusters side by side, their slowest paths, the depth of the logic
                                of each version (synthesis, half an hour), and one row for every run;
                                results/predictor/layouts_*.txt and groups_*.txt: the core with a target buffer against the same without
  layouts.py final              the reported run (group "final"): the layout if there is none yet, the netlist against the RTL by
                                proof and by simulation, the power of CoreMark, a picture; writes results/full/final/. About three hours
  layouts.py predictor          the same without a picture for the full run with a target buffer of 16 entries (group "signoff");
                                writes results/predictor/signoff/

A run takes 30 to 90 minutes on four cores, so all of them take days here and an hour or two on hosted
runners. Run through scripts/layouts.sh.
"""
import argparse
import json
import os
import pathlib
import re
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
    ap.add_argument("command", choices=["list", "items", "run", "missing", "report", "final", "predictor"])
    ap.add_argument("groups", nargs="*")
    args = ap.parse_args()
    todo = runs({"final": ["final"], "predictor": ["signoff"]}.get(args.command, args.groups))
    if args.command == "items":
        print(json.dumps([f"{name} {rest}" for _, name, rest in todo]))
        return 0
    if args.command == "list":
        print("\n".join(" ".join(r) for r in todo))
        return 0
    done = pathlib.Path(os.environ["RVP_WORK"]) / "full"
    if args.command == "report":
        harden = ["bash", REPO / "scripts/harden.sh"]
        for group in sorted({g for g, _, _ in todo if g.startswith("clusters")}):
            members = {}
            for g, name, _ in todo:
                if g == group:
                    members.setdefault(name.split("_")[1], []).append(name)
            clusters = [f"{rtl}={','.join(names)}" for rtl, names in members.items()]
            subprocess.run([*harden, "compare", *clusters], check=True)
            subprocess.run([sys.executable, REPO / "scripts/path_groups.py", *clusters, "--save",
                            REPO / f"results/full/groups_{group.removeprefix('clusters')}ns.txt"], check=True)
        for group, clock in (("predictor", "16ns"), ("decide", "14.5ns")):       # without a buffer first, the RTL from before last
            sizes = {}
            for g, name, _ in todo:
                if g == group:
                    sizes.setdefault(name.split("_")[1], []).append(name)
            if not sizes:
                continue
            members = {n.split("_")[0] for n in sizes["btb0"]}
            sizes["J"] = sizes.pop("J", []) + [name for g, name, _ in todo if group == "predictor" and g == "clusters16"      # last, with its member from the group itself
                                               and name.endswith("_J") and name.split("_")[0] in members]
            clusters = [f"{ {'J': 'earlier', 'btb0': 'none'}.get(n, n)}={','.join(sorted(names))}" for n, names in sizes.items() if names]
            subprocess.run([*harden, "compare", *clusters, "--save", REPO / f"results/predictor/layouts_{clock}.txt"], check=True)
            subprocess.run([sys.executable, REPO / "scripts/path_groups.py", *clusters, "--save", REPO / f"results/predictor/groups_{clock}.txt"], check=True)
        versions = {name.split("_")[1]: re.search(r"--rtl (\S+)", rest).group(1) for g, name, rest in todo if g.startswith("clusters")}
        for g, name, rest in todo:       # and the sizes of the target buffer
            if g == "decide" and name.startswith("d1_"):
                size = name.split("_")[1]
                versions["none" if size == "btb0" else size] = f"{re.search(r'--rtl (\S+)', rest)[1]}+{size.removeprefix('btb')}"
        subprocess.run([*harden, "depth", *(f"{rtl}={ref}" for rtl, ref in versions.items())], check=True)
        subprocess.run([*harden, "record", *(name for _, name, _ in todo)], check=True)
        return 0
    if args.command in ("final", "predictor"):
        (_, name, rest), = todo
        script = lambda s, *a: subprocess.run(["bash", REPO / f"scripts/{s}.sh", *map(str, a)], stdin=subprocess.DEVNULL).returncode
        if not (done / name / "summary.json").exists():
            script("harden", "run", name, *shlex.split(rest))
        if args.command == "predictor":
            to = REPO / "results/predictor/signoff"
            return (script("harden", "power", name) or script("harden", "save", name, "--to", to) or script("equiv", name, "--faults", 20, "--save", to)
                    or script("gls", name, "--coremark", "--save", to / "gates.txt"))
        # `save` empties results/full/final, so the picture and the wire fit come after it.
        picture = lambda: subprocess.run([sys.executable, REPO / "scripts/layout_image.py", name, REPO / "docs/img/layout.png",
                                          "--save", REPO / "results/full/final/blocks.txt"]).returncode
        wires = lambda: subprocess.run([sys.executable, REPO / "scripts/wire_rc.py", done / name / "runs/run",
                                        "--save", REPO / "results/full/final/wire_rc.txt"]).returncode
        return (script("harden", "power", name) or script("harden", "save", name) or picture() or wires() or script("equiv", name, "--faults", 20, "--save")
                or script("gls", name, "--coremark", "--save", REPO / "results/full/final/gates.txt"))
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
