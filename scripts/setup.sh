#!/usr/bin/env bash
# Rebuilds the complete tool environment for this project.
#
#   scripts/setup.sh              run every stage that is not already done
#   scripts/setup.sh STAGE...     run only the named stages
#   scripts/setup.sh --list       list the stages
#   scripts/setup.sh --force STAGE...   redo a stage even if its stamp exists
#
# Host: Ubuntu 24.04 x86_64 (native or WSL2 with systemd). About 12 GB of downloads and
# builds; allow an hour on eight cores. Every version comes from scripts/versions.env.
#
# What it changes outside the repository:
#   - apt packages (stage "apt"), needs sudo
#   - the Nix package manager in /nix with its daemon (stage "nix"), needs sudo once
#   - $RVP_TOOLS, $RVP_SRC, $RVP_WORK and $PDK_ROOT (see scripts/paths.sh), all under $HOME
# Nothing else. It never installs with pip into the system Python.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=paths.sh
. "$HERE/paths.sh"
# shellcheck source=versions.env
. "$HERE/versions.env"

STAGES=(apt nix librelane pdk verilator iverilog osscad gcc spike sail sources tests freertos venv act tt check)
STAMPS="$RVP_TOOLS/.stamps"
LOGS="$RVP_WORK/logs/setup"
DL="$RVP_TOOLS/dl"
JOBS="${JOBS:-$(nproc)}"

mkdir -p "$RVP_TOOLS" "$RVP_SRC" "$RVP_WORK" "$STAMPS" "$LOGS" "$DL"

say()  { printf '\n==> %s\n' "$*"; }
die()  { printf 'setup: %s\n' "$*" >&2; exit 1; }
done_p() { [[ -e "$STAMPS/$1" ]]; }
mark()   { date -u +%Y-%m-%dT%H:%M:%SZ > "$STAMPS/$1"; }

need_sudo() {
  if ! sudo -n true 2>/dev/null; then
    die "this stage needs sudo and sudo wants a password. Run 'sudo -v' in this terminal, then rerun."
  fi
}

# fetch URL FILE SHA256: download into $DL unless present, then verify the checksum.
fetch() {
  local url="$1" file="$DL/$2" sum="$3"
  if [[ ! -s "$file" ]]; then
    curl --proto '=https' --tlsv1.2 -fL --retry 3 -o "$file.part" "$url"
    mv "$file.part" "$file"
  fi
  echo "$sum  $file" | sha256sum -c - >/dev/null || die "checksum mismatch for $file (expected $sum)"
}

# clone_at URL DIR COMMIT: shallow clone of exactly one commit.
clone_at() {
  local url="$1" dir="$2" commit="$3"
  if [[ ! -d "$dir/.git" ]]; then
    mkdir -p "$dir"
    git -C "$dir" init -q
    git -C "$dir" remote add origin "$url"
  fi
  if [[ "$(git -C "$dir" rev-parse -q --verify HEAD 2>/dev/null || true)" != "$commit" ]]; then
    git -C "$dir" fetch -q --depth 1 origin "$commit"
    git -C "$dir" -c advice.detachedHead=false checkout -q FETCH_HEAD
  fi
  [[ "$(git -C "$dir" rev-parse HEAD)" == "$commit" ]] || die "$dir is not at $commit"
}

load_nix() {
  local prof=/nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
  if ! command -v nix >/dev/null 2>&1 && [[ -e "$prof" ]]; then
    # shellcheck disable=SC1090
    . "$prof"
  fi
  command -v nix >/dev/null 2>&1
}

in_librelane() {  # run a command line inside the pinned LibreLane Nix shell
  load_nix || die "nix is not installed (run the 'nix' stage)"
  NIX_BUILD_SHELL="${NIX_BUILD_SHELL:-$(command -v bash)}" \
    nix-shell "$RVP_TOOLS/librelane-$LIBRELANE_VERSION/shell.nix" --run "$*"
}

# ---------------------------------------------------------------------------------------------

stage_apt() {
  need_sudo
  sudo apt-get update
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    build-essential git curl ca-certificates xz-utils zstd unzip pkg-config \
    python3 python3-venv python3-pip \
    autoconf automake libtool bison flex libfl2 libfl-dev gperf help2man perl ccache \
    zlib1g zlib1g-dev liblz4-dev libgmp-dev \
    device-tree-compiler libboost-regex-dev libboost-system-dev \
    lcov
}

stage_nix() {
  if load_nix; then
    echo "nix already installed: $(nix --version)"
    return
  fi
  need_sudo
  # Command from the LibreLane installation guide (Nix, Windows/WSL page). The extra-conf
  # lines add the FOSSi Foundation binary cache so the EDA tools are downloaded, not built.
  curl --proto '=https' --tlsv1.2 -fsSL "$NIX_INSTALLER_URL" | sh -s -- install --no-confirm --extra-conf "
extra-substituters = $NIX_CACHE_URL
extra-trusted-public-keys = $NIX_CACHE_KEY
extra-experimental-features = nix-command flakes
"
  load_nix || die "nix was installed but is not on PATH; open a new terminal and rerun"
  nix --version
}

stage_librelane() {
  local dir="$RVP_TOOLS/librelane-$LIBRELANE_VERSION"
  # Full history is required here: shell.nix evaluates the checkout as a flake and Nix
  # refuses a shallow repository ("revCount is not available").
  if [[ ! -d "$dir/.git" ]]; then
    git clone -q https://github.com/librelane/librelane "$dir"
  elif [[ "$(git -C "$dir" rev-parse --is-shallow-repository)" == "true" ]]; then
    git -C "$dir" fetch -q --unshallow origin
  fi
  git -C "$dir" -c advice.detachedHead=false checkout -q "$LIBRELANE_COMMIT"
  [[ "$(git -C "$dir" rev-parse HEAD)" == "$LIBRELANE_COMMIT" ]] || die "$dir is not at $LIBRELANE_COMMIT"
  # First entry downloads the pinned tool set (about 3 GiB) from the binary cache.
  in_librelane "librelane --version"
  in_librelane "cd '$RVP_WORK' && librelane --smoke-test"
}

stage_pdk() {
  # ciel stores builds under $PDK_ROOT (exported by paths.sh).
  in_librelane "ciel enable --pdk-family sky130 $PDK_SKY130_COMMIT"
  in_librelane "ciel enable --pdk-family ihp-sg13 $PDK_IHP_COMMIT"
  in_librelane "ciel ls --pdk-family sky130 && ciel ls --pdk-family ihp-sg13"
}

stage_verilator() {
  local src="$RVP_SRC/verilator" prefix="$RVP_TOOLS/verilator-$VERILATOR_VERSION"
  clone_at https://github.com/verilator/verilator "$src" "$VERILATOR_COMMIT"
  ( cd "$src" && unset VERILATOR_ROOT && autoconf && ./configure --prefix="$prefix" \
      && make -j"$JOBS" && make install )
  "$prefix/bin/verilator" --version
}

stage_iverilog() {
  local src="$RVP_SRC/iverilog" prefix="$RVP_TOOLS/iverilog-$IVERILOG_VERSION"
  clone_at https://github.com/steveicarus/iverilog "$src" "$IVERILOG_COMMIT"
  ( cd "$src" && sh autoconf.sh && ./configure --prefix="$prefix" \
      && make -j"$JOBS" && make install )
  "$prefix/bin/iverilog" -V | head -n1
}

stage_osscad() {
  local dir="$RVP_TOOLS/oss-cad-suite-$OSSCAD_DATE"
  fetch "$OSSCAD_URL" "oss-cad-suite-linux-x64-$OSSCAD_DATE.tgz" "$OSSCAD_SHA256"
  rm -rf "$dir" "$dir.tmp" && mkdir -p "$dir.tmp"
  tar -xzf "$DL/oss-cad-suite-linux-x64-$OSSCAD_DATE.tgz" -C "$dir.tmp" --strip-components=1
  mv "$dir.tmp" "$dir"
  "$dir/bin/yosys" -V
  "$dir/bin/sby" --version
}

stage_gcc() {
  local dir="$RVP_TOOLS/xpack-riscv-none-elf-gcc-$GCC_XPACK_VERSION"
  fetch "$GCC_XPACK_URL" "xpack-riscv-none-elf-gcc-$GCC_XPACK_VERSION-linux-x64.tar.gz" "$GCC_XPACK_SHA256"
  rm -rf "$dir" "$dir.tmp" && mkdir -p "$dir.tmp"
  tar -xzf "$DL/xpack-riscv-none-elf-gcc-$GCC_XPACK_VERSION-linux-x64.tar.gz" -C "$dir.tmp" --strip-components=1
  mv "$dir.tmp" "$dir"
  "$dir/bin/riscv-none-elf-gcc" --version | head -n1
}

stage_spike() {
  local src="$RVP_SRC/riscv-isa-sim" prefix="$RVP_TOOLS/spike-${SPIKE_COMMIT:0:10}"
  clone_at https://github.com/riscv-software-src/riscv-isa-sim "$src" "$SPIKE_COMMIT"
  git -C "$src" submodule update -q --init --recursive --depth 1
  mkdir -p "$src/build"
  ( cd "$src/build" && ../configure --prefix="$prefix" && make -j"$JOBS" && make install )
  [[ -x "$prefix/bin/spike" ]] || die "spike was not installed"
}

stage_sail() {
  local dir="$RVP_TOOLS/sail-riscv-$SAIL_VERSION"
  fetch "$SAIL_URL" "sail-riscv-$SAIL_VERSION-Linux-x86_64.tar.gz" "$SAIL_SHA256"
  rm -rf "$dir" "$dir.tmp" && mkdir -p "$dir.tmp"
  tar -xzf "$DL/sail-riscv-$SAIL_VERSION-Linux-x86_64.tar.gz" -C "$dir.tmp" --strip-components=1
  mv "$dir.tmp" "$dir"
  "$dir/bin/$SAIL_BINARY" --version
}

stage_sources() {
  clone_at https://github.com/YosysHQ/riscv-formal    "$RVP_SRC/riscv-formal"         "$RISCV_FORMAL_COMMIT"
  clone_at https://github.com/riscv/riscv-arch-test   "$RVP_SRC/riscv-arch-test"      "$ARCH_TEST_COMMIT"
  clone_at https://github.com/riscv/riscv-arch-test   "$RVP_SRC/riscv-arch-test-act3" "$ARCH_TEST_ACT3_COMMIT"
  clone_at https://github.com/eembc/coremark          "$RVP_SRC/coremark"             "$COREMARK_COMMIT"
  # CoreMark may only be called CoreMark when its benchmark files are unmodified.
  ( cd "$RVP_SRC/coremark" && md5sum -c coremark.md5 )
  # Dhrystone 2.1: the netlib file is a shell archive. It is parsed, never run.
  fetch "$DHRYSTONE_URL" "dhry-c.shar" "$DHRYSTONE_SHA256"
  python3 "$HERE/unshar.py" "$DL/dhry-c.shar" "$RVP_SRC/dhrystone" dhry.h dhry_1.c dhry_2.c
  ls -l "$RVP_SRC/dhrystone"
}

stage_tests() {
  # riscv-tests with its environment submodule at the commit riscv-tests records.
  clone_at https://github.com/riscv-software-src/riscv-tests "$RVP_SRC/riscv-tests" "$RISCV_TESTS_COMMIT"
  git -C "$RVP_SRC/riscv-tests" submodule update -q --init --depth 1 env
  [[ "$(git -C "$RVP_SRC/riscv-tests/env" rev-parse HEAD)" == "$RISCV_TEST_ENV_COMMIT" ]] \
    || die "riscv-tests/env is not at $RISCV_TEST_ENV_COMMIT"
}

stage_freertos() {
  # The kernel, and of the large distribution only the standard test tasks.
  clone_at https://github.com/FreeRTOS/FreeRTOS-Kernel "$RVP_SRC/freertos-kernel" "$FREERTOS_KERNEL_COMMIT"
  local demo="$RVP_SRC/freertos-demo"
  if [[ ! -d "$demo/.git" ]]; then
    git init -q "$demo"
    git -C "$demo" remote add origin https://github.com/FreeRTOS/FreeRTOS
    git -C "$demo" config remote.origin.promisor true
    git -C "$demo" config remote.origin.partialclonefilter blob:none
    git -C "$demo" sparse-checkout set --no-cone /FreeRTOS/Demo/Common/Minimal/ /FreeRTOS/Demo/Common/include/
  fi
  clone_at https://github.com/FreeRTOS/FreeRTOS "$demo" "$FREERTOS_DEMO_COMMIT"
  ls "$demo/FreeRTOS/Demo/Common"
}

stage_venv() {
  python3 -m venv "$RVP_TOOLS/venv"
  "$RVP_TOOLS/venv/bin/pip" install --quiet --upgrade pip
  "$RVP_TOOLS/venv/bin/pip" install --quiet -r "$HERE/requirements.txt"
  "$RVP_TOOLS/venv/bin/pip" freeze
}

stage_act() {
  # The architecture-test framework has its own locked Python environment (uv.lock in its
  # repository). uv creates it inside the checkout and downloads the Python it asks for.
  "$RVP_TOOLS/venv/bin/pip" install --quiet "uv==$UV_VERSION"
  ( cd "$RVP_SRC/riscv-arch-test" && "$RVP_TOOLS/venv/bin/uv" sync --frozen )
  ( cd "$RVP_SRC/riscv-arch-test" && "$RVP_TOOLS/venv/bin/uv" run --frozen python --version )
}

stage_tt() {
  # Tiny Tapeout's own build steps for a machine without a container runtime (docs/tiny.md).
  # The tools want LibreLane from a container; the same release from its Nix flake replaces it.
  clone_at https://github.com/TinyTapeout/tt-support-tools       "$RVP_SRC/tt-support-tools"       "$TT_TOOLS_COMMIT"
  clone_at https://github.com/TinyTapeout/ttihp-verilog-template "$RVP_SRC/ttihp-verilog-template" "$TT_TEMPLATE_COMMIT"
  local dir="$RVP_TOOLS/librelane-$TT_LIBRELANE_VERSION" tt="$RVP_TOOLS/tt"
  [[ -d "$dir/.git" ]] || git clone -q https://github.com/librelane/librelane "$dir"
  git -C "$dir" -c advice.detachedHead=false checkout -q "$TT_LIBRELANE_COMMIT"
  # "venv" has to be a directory of its own in the path: tt_tool.py --no-venv looks for it.
  python3 -m venv "$tt/tools/venv"
  "$tt/tools/venv/bin/pip" install --quiet -r "$RVP_SRC/tt-support-tools/requirements.txt"
  python3 -m venv "$tt/precheck/venv"
  "$tt/precheck/venv/bin/pip" install --quiet -r "$RVP_SRC/tt-support-tools/precheck/requirements.txt"
  python3 -m venv "$tt/test/venv"
  "$tt/test/venv/bin/pip" install --quiet -r "$RVP_SRC/ttihp-verilog-template/test/requirements.txt"
  load_nix || die "nix is not installed (run the 'nix' stage)"
  export NIX_BUILD_SHELL="${NIX_BUILD_SHELL:-$(command -v bash)}"
  nix-shell "$dir/shell.nix" --run "librelane --version"
  nix-shell "$RVP_SRC/tt-support-tools/precheck/default.nix" --run "klayout -v; magic --version"
}

stage_check() {
  bash "$HERE/check_env.sh"
}

# ---------------------------------------------------------------------------------------------

stamp_name() {  # the stamp changes when the pinned version changes, so a new pin reruns the stage
  case "$1" in
    apt)        echo "apt-1" ;;
    nix)        echo "nix-1" ;;
    librelane)  echo "librelane-$LIBRELANE_COMMIT" ;;
    pdk)        echo "pdk-$PDK_SKY130_COMMIT-$PDK_IHP_COMMIT" ;;
    verilator)  echo "verilator-$VERILATOR_COMMIT" ;;
    iverilog)   echo "iverilog-$IVERILOG_COMMIT" ;;
    osscad)     echo "osscad-$OSSCAD_SHA256" ;;
    gcc)        echo "gcc-$GCC_XPACK_SHA256" ;;
    spike)      echo "spike-$SPIKE_COMMIT" ;;
    sail)       echo "sail-$SAIL_SHA256" ;;
    sources)    echo "sources-${RISCV_FORMAL_COMMIT:0:12}-${ARCH_TEST_COMMIT:0:12}-${ARCH_TEST_ACT3_COMMIT:0:12}-${COREMARK_COMMIT:0:12}-${DHRYSTONE_SHA256:0:12}" ;;
    tests)      echo "tests-${RISCV_TESTS_COMMIT:0:12}-${RISCV_TEST_ENV_COMMIT:0:12}" ;;
    freertos)   echo "freertos-${FREERTOS_KERNEL_COMMIT:0:12}-${FREERTOS_DEMO_COMMIT:0:12}" ;;
    venv)       echo "venv-$(sha256sum "$HERE/requirements.txt" | cut -c1-16)" ;;
    act)        echo "act-${ARCH_TEST_COMMIT:0:12}-$UV_VERSION" ;;
    tt)         echo "tt-${TT_LIBRELANE_COMMIT:0:12}-${TT_TOOLS_COMMIT:0:12}-${TT_TEMPLATE_COMMIT:0:12}" ;;
    check)      echo "" ;;
    *)          die "unknown stage '$1' (try --list)" ;;
  esac
}

# Everything below runs inside main(), and main is called on the last line together with
# exit. Bash reads a script while it executes it; with this structure the whole file has
# been parsed before the first stage starts, so editing the script during a long stage
# cannot change what the running copy does.
main() {
  local FORCE=0 ARGS=() a s stamp start rc
  for a in "$@"; do
    case "$a" in
      --list)  printf '%s\n' "${STAGES[@]}"; exit 0 ;;
      --force) FORCE=1 ;;
      -h|--help) sed -n '2,18p' "${BASH_SOURCE[0]}"; exit 0 ;;
      *) ARGS+=("$a") ;;
    esac
  done
  [[ ${#ARGS[@]} -gt 0 ]] || ARGS=("${STAGES[@]}")

  for s in "${ARGS[@]}"; do
    stamp="$(stamp_name "$s")"
    if [[ -n "$stamp" && $FORCE -eq 0 ]] && done_p "$stamp"; then
      say "$s: already done ($(cat "$STAMPS/$stamp"))"
      continue
    fi
    say "$s"
    start=$SECONDS
    # Not "if stage_...": bash ignores "set -e" inside a condition, so a stage whose build
    # failed half way would run on and be stamped as done.
    set +e
    ( set -euo pipefail; "stage_$s" ) > >(tee "$LOGS/$s.log") 2>&1
    rc=$?
    set -e
    [[ $rc -eq 0 ]] || die "stage '$s' failed, see $LOGS/$s.log"
    if [[ -n "$stamp" ]]; then mark "$stamp"; fi
    echo "$s: ok in $((SECONDS - start)) s (log: $LOGS/$s.log)"
  done
}

main "$@"; exit $?
