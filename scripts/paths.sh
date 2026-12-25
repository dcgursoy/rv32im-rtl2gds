# Sourced by the other scripts. Defines where tools, sources and build output live.
#
# Everything heavy stays outside the git tree, on the Linux file system. The repository itself
# may sit on a Windows drive (/mnt/c/...), where builds are slow and a sync client would try to
# upload gigabytes of run directories.
#
#   RVP_TOOLS  installed tools (compilers, simulators, LibreLane checkout)   default ~/tools/rvp
#   RVP_SRC    third-party sources at pinned commits (tests, benchmarks)     default $RVP_TOOLS/src
#   RVP_WORK   build output, formal work directories, place-and-route runs   default ~/work/rv32im-rtl2gds
#   PDK_ROOT   PDKs fetched by ciel                                          default ~/.ciel
#
# Override any of them in the environment before calling a script or make.

RVP_REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export RVP_REPO
export RVP_TOOLS="${RVP_TOOLS:-$HOME/tools/rvp}"
export RVP_SRC="${RVP_SRC:-$RVP_TOOLS/src}"
export RVP_WORK="${RVP_WORK:-$HOME/work/rv32im-rtl2gds}"
export PDK_ROOT="${PDK_ROOT:-$HOME/.ciel}"
