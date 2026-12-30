#!/usr/bin/env bash
# Install the pinned toolchain and the language model into .tools/ and check
# every version the flow depends on (ARCHITECTURE.md, sections 4 and 9).
#
#   scripts/setup.sh           build or download what is missing, then check
#   scripts/setup.sh --deps    first install distro packages with sudo
#                              (Ubuntu 24.04 or Arch Linux), then as above
#   scripts/setup.sh --model   only download the model, then check
#   scripts/setup.sh --check   only check, build nothing
#
# Afterwards `source .tools/env.sh` puts the tools on PATH. The Makefile finds
# them in .tools/ on its own, so sourcing is only needed for interactive use.
#
# Environment: JOBS (parallel build jobs, default nproc), CROSS (cross-compiler
# prefix, default riscv64-elf- if it exists, else riscv64-unknown-elf-).

set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TOOLS=$ROOT/.tools
JOBS=${JOBS:-$(nproc)}

# Pinned versions. Change them only together with ARCHITECTURE.md.
VERILATOR_URL=https://github.com/verilator/verilator.git
VERILATOR_TAG=v5.054
SPIKE_URL=https://github.com/riscv-software-src/riscv-isa-sim.git
SPIKE_SHA=7d673bdd2582a39e39d128167c80d0e068124f5d

# The workload (ARCHITECTURE.md 9.1): stories260K and its 512-token tokenizer
# from karpathy/tinyllamas (MIT), at one revision, checked by SHA-256.
MODEL_REV=0bd21da7698eaf29a0d7de3992de8a46ef624add
MODEL_URL=https://huggingface.co/karpathy/tinyllamas/resolve/$MODEL_REV/stories260K
MODEL_DIR=$TOOLS/model/stories260K
MODEL_FILES=(
  "stories260K.bin b0a507e7ad0f626624f17112325e66691f9076d622e1d3274d103d00299f2696"
  "tok512.bin      037cb335abb25d1fa9e8ecae30ed2a3a8ace9302862ebcdc05d51a6bbb10c312"
)

if [[ -z "${CROSS:-}" ]]; then
  if command -v riscv64-elf-gcc >/dev/null 2>&1; then CROSS=riscv64-elf-
  else CROSS=riscv64-unknown-elf-; fi
fi

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'setup.sh: %s\n' "$*" >&2; exit 1; }

# --------------------------------------------------------------------------
# Distro packages (needs sudo)
# --------------------------------------------------------------------------
install_deps() {
  . /etc/os-release
  case "${ID:-}" in
    ubuntu|debian)
      log "Installing Ubuntu packages"
      sudo apt-get update
      sudo apt-get install -y --no-install-recommends \
        git make curl autoconf g++ flex bison libfl2 libfl-dev help2man perl \
        python3 python3-venv zlib1g zlib1g-dev liblz4-dev ccache z3 \
        device-tree-compiler libboost-regex-dev libboost-system-dev \
        gcc-riscv64-unknown-elf binutils-riscv64-unknown-elf \
        picolibc-riscv64-unknown-elf
      ;;
    arch)
      log "Installing Arch packages"
      sudo pacman -S --needed --noconfirm \
        base-devel git curl autoconf flex bison help2man perl python zlib lz4 ccache z3 \
        dtc boost riscv64-elf-gcc riscv64-elf-binutils riscv64-elf-newlib
      ;;
    *) die "--deps supports Ubuntu and Arch only; install the packages by hand" ;;
  esac
}

# --------------------------------------------------------------------------
# Third-party sources (pinned submodules, never edited)
# --------------------------------------------------------------------------
init_submodules() {
  if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    log "Initialising submodules in third_party/"
    git -C "$ROOT" submodule update --init --recursive
  fi
}

# --------------------------------------------------------------------------
# Verilator, built from source (the pip wheel lacks verilator_coverage)
# --------------------------------------------------------------------------
build_verilator() {
  local prefix=$TOOLS/verilator src=$TOOLS/src/verilator
  if [[ -x $prefix/bin/verilator ]] &&
     "$prefix/bin/verilator" --version | grep -q "^Verilator ${VERILATOR_TAG#v} "; then
    echo "Verilator $VERILATOR_TAG already installed"
    return
  fi
  log "Building Verilator $VERILATOR_TAG into $prefix"
  rm -rf "$src"
  git clone --depth 1 --branch "$VERILATOR_TAG" "$VERILATOR_URL" "$src"
  (
    cd "$src"
    unset VERILATOR_ROOT
    autoconf
    ./configure --prefix="$prefix"
    make -j"$JOBS"
    make install
  )
}

# --------------------------------------------------------------------------
# Spike, built from a pinned commit
# --------------------------------------------------------------------------
build_spike() {
  local prefix=$TOOLS/spike src=$TOOLS/src/riscv-isa-sim
  if [[ -x $prefix/bin/spike && "$(cat "$prefix/COMMIT" 2>/dev/null)" == "$SPIKE_SHA" ]]; then
    echo "Spike ${SPIKE_SHA:0:12} already installed"
    return
  fi
  log "Building Spike ${SPIKE_SHA:0:12} into $prefix"
  rm -rf "$src"
  mkdir -p "$src"
  git -C "$src" init -q
  git -C "$src" remote add origin "$SPIKE_URL"
  git -C "$src" fetch -q --depth 1 origin "$SPIKE_SHA"
  git -C "$src" checkout -q FETCH_HEAD
  git -C "$src" submodule update --init --recursive --depth 1
  (
    mkdir -p "$src/build"
    cd "$src/build"
    ../configure --prefix="$prefix"
    make -j"$JOBS"
    make install
  )
  echo "$SPIKE_SHA" > "$prefix/COMMIT"
}

# --------------------------------------------------------------------------
# The model: downloaded once, kept only if its SHA-256 matches
# --------------------------------------------------------------------------
model_ok() {  # model_ok <file> <sha256>
  [[ -f $1 ]] && echo "$2  $1" | sha256sum -c --status
}

install_model() {
  local name sum
  mkdir -p "$MODEL_DIR"
  for entry in "${MODEL_FILES[@]}"; do
    read -r name sum <<< "$entry"
    if model_ok "$MODEL_DIR/$name" "$sum"; then
      echo "$name already installed"
      continue
    fi
    log "Downloading $name (tinyllamas ${MODEL_REV:0:12})"
    curl -fsSL --retry 3 -o "$MODEL_DIR/$name.part" "$MODEL_URL/$name"
    model_ok "$MODEL_DIR/$name.part" "$sum" || { rm -f "$MODEL_DIR/$name.part"; die "$name: SHA-256 mismatch"; }
    mv "$MODEL_DIR/$name.part" "$MODEL_DIR/$name"
  done
}

write_env() {
  cat > "$TOOLS/env.sh" <<EOF
# Generated by scripts/setup.sh. Usage: source .tools/env.sh
export PATH="$TOOLS/verilator/bin:$TOOLS/spike/bin:\$PATH"
export UVM="$ROOT/third_party/uvm-verilator"
export CROSS="$CROSS"
EOF
}

# --------------------------------------------------------------------------
# Version checks
# --------------------------------------------------------------------------
FAILED=0
pass() { printf '  [ ok ] %-12s %s\n' "$1" "$2"; }
fail() { printf '  [FAIL] %-12s %s\n' "$1" "$2"; FAILED=1; }
skip() { printf '  [ -- ] %-12s %s\n' "$1" "$2"; }

check_all() {
  log "Checking versions"
  local v

  v=$("$TOOLS/verilator/bin/verilator" --version 2>/dev/null || true)
  if [[ $v == "Verilator ${VERILATOR_TAG#v} "* ]]; then pass verilator "$v"
  else fail verilator "need ${VERILATOR_TAG#v} in .tools/verilator, found '${v:-nothing}'"; fi

  if [[ -x $TOOLS/verilator/bin/verilator_coverage ]]; then pass coverage "verilator_coverage present"
  else fail coverage "verilator_coverage missing (do not use the pip wheel)"; fi

  local uvm=$ROOT/third_party/uvm-verilator
  if [[ -f $uvm/src/uvm_pkg.sv ]]; then
    pass uvm "$(git -C "$uvm" rev-parse --short=12 HEAD 2>/dev/null || echo present)"
  else fail uvm "third_party/uvm-verilator missing: git submodule update --init"; fi

  # Verilator's FST writer includes lz4.h; regress.py repro builds with waveforms.
  if echo '#include <lz4.h>' | g++ ${CPPFLAGS:-} -x c++ -fsyntax-only - 2>/dev/null; then
    pass lz4 "lz4.h present"
  else fail lz4 "lz4.h not found: install liblz4-dev (Ubuntu) or lz4 (Arch)"; fi

  if v=$(z3 --version 2>/dev/null); then pass z3 "$v"
  else fail z3 "not found: Verilator needs it at run time to solve constraints"; fi

  if [[ -x $TOOLS/spike/bin/spike && "$(cat "$TOOLS/spike/COMMIT" 2>/dev/null)" == "$SPIKE_SHA" ]]; then
    pass spike "${SPIKE_SHA:0:12}"
  else fail spike "not built at ${SPIKE_SHA:0:12} in .tools/spike"; fi

  if v=$(dtc --version 2>/dev/null); then pass dtc "$v"
  else fail dtc "device-tree-compiler not found: Spike needs it at run time"; fi

  v=$("${CROSS}gcc" -march=rv32im -mabi=ilp32 -print-libgcc-file-name 2>/dev/null || true)
  if [[ $v == *rv32im* ]]; then pass gcc "${CROSS}gcc: $v"
  else fail gcc "${CROSS}gcc has no rv32im/ilp32 multilib (got '${v:-nothing}')"; fi

  if python3 -c 'import sys; sys.exit(sys.version_info < (3, 10))' 2>/dev/null; then
    pass python "$(python3 --version)"
  else fail python "need Python 3.10 or later"; fi

  if v=$(gcc -dumpfullversion 2>/dev/null); then pass host-gcc "gcc $v (host build of the LLM engine)"
  else fail host-gcc "gcc not found: the LLM engine and its float reference build on the host"; fi

  local name sum missing=""
  for entry in "${MODEL_FILES[@]}"; do
    read -r name sum <<< "$entry"
    model_ok "$MODEL_DIR/$name" "$sum" || missing+=" $name"
  done
  if [[ -z $missing ]]; then pass model "stories260K, tok512 (tinyllamas ${MODEL_REV:0:12}, SHA-256 checked)"
  else fail model "missing or corrupt in .tools/model/stories260K:$missing (run scripts/setup.sh --model)"; fi

  # Needed by later phases only: reported, never fatal.
  if v=$(yosys -V 2>/dev/null); then pass yosys "$v"; else skip yosys "not found (formal phase only)"; fi
  if command -v sby >/dev/null 2>&1; then pass sby "present"; else skip sby "not found (formal phase only)"; fi
  if command -v docker >/dev/null 2>&1 || command -v mariadb >/dev/null 2>&1; then
    pass database "docker or mariadb client present"
  else skip database "no docker or mariadb client (needed for regress.py load)"; fi

  if (( FAILED )); then die "some required tools are missing or have the wrong version"; fi
  echo; echo "All required tools are present. For interactive use: source .tools/env.sh"
}

# --------------------------------------------------------------------------
main() {
  local deps=0 check_only=0 model_only=0
  for arg in "$@"; do
    case $arg in
      --deps)  deps=1 ;;
      --check) check_only=1 ;;
      --model) model_only=1 ;;
      -h|--help) sed -n '2,16p' "${BASH_SOURCE[0]}"; exit 0 ;;
      *) die "unknown argument: $arg" ;;
    esac
  done

  mkdir -p "$TOOLS"
  if (( model_only )); then
    install_model
  elif (( !check_only )); then
    (( deps )) && install_deps
    init_submodules
    build_verilator
    build_spike
    install_model
    write_env
  fi
  check_all
}

main "$@"
