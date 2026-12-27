# One memory ceiling for everything this project runs at the same time. scripts/env.sh sources it.
#
#   . scripts/limit.sh            put the current script, and all it starts, under the ceiling
#   bash scripts/limit.sh CMD...  run one command under it
#
# Without it a compiler or a few solvers side by side can use up the memory of a small virtual machine, and then the
# kernel may end every session in it. The ceiling is a control group (cgroup v2, systemd user manager) that all jobs
# share: RVP_MEM_TOTAL, a number of bytes or a size like 8G, default 60 % of the memory. RVP_MEM_TOTAL=off turns it off.
# If the jobs together go over, the kernel kills the largest process (exit status 137), and with some kernels another large one before the
# memory of the first is back; small ones go on. A killed run has not been done: it is neither
# a pass nor a fail. Nothing happens in an interactive shell, on a hosted runner (CI is set; the machine is used once) and
# where there is no user manager.
_rvp_limit() {
  local slice="${RVP_SLICE:-rvp.slice}" total="${RVP_MEM_TOTAL:-}" i
  [[ "$total" != off && -z "${CI:-}" && $- != *i* ]] || return 0
  grep -q "/$slice/" /proc/self/cgroup 2>/dev/null && return 0          # already inside
  [[ -n "$total" ]] || total="$(awk '/^MemTotal/ {printf "%d", $2 * 1024 * 0.6}' /proc/meminfo)"
  local XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"; export XDG_RUNTIME_DIR
  if systemctl --user set-property --runtime "$slice" MemoryMax="$total" MemorySwapMax=0 >/dev/null 2>&1 &&
     busctl --user --quiet call org.freedesktop.systemd1 /org/freedesktop/systemd1 \
       org.freedesktop.systemd1.Manager StartTransientUnit 'ssa(sv)a(sa(sv))' "rvp-$$-$RANDOM.scope" fail 4 \
       PIDs au 1 $$ Slice s "$slice" OOMPolicy s continue CollectMode s inactive-or-failed 0 >/dev/null 2>&1; then
    for i in $(seq 50); do grep -q "/$slice/" /proc/self/cgroup && return 0; sleep 0.02; done
  fi
  echo "limit.sh: no memory ceiling here (no systemd user manager)" >&2
}
_rvp_limit
unset -f _rvp_limit
[[ "${BASH_SOURCE[0]}" != "$0" ]] || exec "$@"
