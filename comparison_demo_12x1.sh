#!/usr/bin/env bash
# Run from any directory. Each target is a finished one-step demo in A/, B/ or C/.
set -euo pipefail

demo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
if [[ ${1:-} == --help || ${1:-} == -h || $# -gt 1 ]]; then
    echo "Usage: $0 [TARGET_DIR]"
    echo "Runs one step per case at 12 MPI ranks x 1 thread. TARGET_DIR defaults to $demo/targets_12x1."
    echo "Use JOREK_BIN_DIR to test a different build. Targets are never updated."
    exit "$(( $# > 1 ? 2 : 0 ))"
fi
target=$(cd -- "${1:-$demo/targets_12x1}" && pwd)
export JOREK_BIN_DIR
JOREK_BIN_DIR=$(cd -- "${JOREK_BIN_DIR:-$demo/bin}" && pwd)
export MPI_RANKS=12 OMP_NUM_THREADS=1
for option in "${!EPF_SIMD_@}"; do unset "$option"; done

# Keep Python module changes local to validation, outside the MPI launches.
validation_python() (
    if ! python3 -c 'import numpy, h5py' 2>/dev/null; then
        type module >/dev/null 2>&1 || { echo "[FAIL] Python needs numpy and h5py" >&2; exit 1; }
        module load python-waterboa/2025.06
    fi
    export OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1
    python3 -B "$@"
)
if [[ -f "$target/SHA256SUMS" ]]; then
    (cd -- "$target" && sha256sum --quiet -c SHA256SUMS) ||
        { echo "[FAIL] Target files have changed" >&2; exit 1; }
fi
validation_python "$demo/epf_tests/compare_step1.py" "$target"

out=$(mktemp -d "$demo/comparison_12x1.XXXXXXXX")
echo "Results: $out"
echo "Targets: $target"
sha256sum "$JOREK_BIN_DIR/kinetic_main" | tee "$out/binary.sha256"
# Stage a private launcher and namelist. The original five-step case stays intact.
cp "$demo"/{run_demo.sh,input_fu_2006*,*.dat} "$out/"
ln -s "$demo/initial_state" "$out/initial_state"
sed -i -E 's/^[[:space:]]*nstep[[:space:]]*=[[:space:]]*[0-9]+/ nstep = 1/i' "$out/input_fu_2006"
[[ $(grep -Eic '^[[:space:]]*nstep[[:space:]]*=[[:space:]]*1([[:space:]]|!|$)' "$out/input_fu_2006") == 1 ]] ||
    { echo "[FAIL] Could not set nstep=1" >&2; exit 1; }

run_case() (
    local name=$1
    case "$name" in
        A) export EPF_SIMD_MODE=ref ;;
        B) export EPF_SIMD_MODE=simd8 EPF_SIMD_SCHED=chunk10 EPF_SIMD_SORT=none
           export EPF_SIMD_REGROUP=0 EPF_SIMD_MATH=exact EPF_SIMD_DEPOSIT=replay_buffer ;;
        C) ;;  # Test the actual compiled defaults.
    esac
    echo "[RUN] $name  ${EPF_SIMD_MODE:-default}  12 x 1  nstep=1"
    if ! "$out/run_demo.sh" >"$out/$name.log" 2>&1; then
        tail -n 15 "$out/$name.log" >&2
        echo "[FAIL] Case $name failed. See $out/$name.log" >&2
        exit 1
    fi
    mv -- "$out"/run.???????? "$out/$name"
)
for name in A B C; do run_case "$name"; done
sha256sum --status -c "$out/binary.sha256" || { echo "[FAIL] Binary changed during comparison" >&2; exit 1; }
validation_python "$demo/epf_tests/compare_step1.py" "$target" "$out" 2>&1 | tee "$out/comparison.txt"
