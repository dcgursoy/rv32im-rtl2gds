"""Names the RTL a result belongs to.

rtl_tree() is the git tree id of rtl/ as it is on disk at the moment of the call, committed or
not; tree() is the same for another folder or file. A result file that carries it belongs to exactly
those sources: for the commit that has them, `git rev-parse --short=12 COMMIT:rtl` prints the same
id. Call it before a run reads the sources, not after.
"""
import os
import pathlib
import shutil
import subprocess
import tempfile

REPO = pathlib.Path(os.environ["RVP_REPO"])


def tree(path):
    def git(*args, env=None):
        return subprocess.run(["git", "-C", str(REPO), *args], capture_output=True, text=True, check=True,
                              env=env).stdout.strip()
    with tempfile.TemporaryDirectory() as tmp:
        index = pathlib.Path(tmp) / "index"
        shutil.copy(pathlib.Path(git("rev-parse", "--absolute-git-dir")) / "index", index)
        env = dict(os.environ, GIT_INDEX_FILE=str(index))
        git("add", "-A", path, env=env)
        return git("rev-parse", "--short=12", git("write-tree", env=env) + ":" + path)


def rtl_tree():
    return tree("rtl")
