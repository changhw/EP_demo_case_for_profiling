#!/usr/bin/env bash
# Measure nominal and attained FP64 rates on Raven Ice Lake-SP.
set -euo pipefail
usage() {
    cat <<'HELP'
Usage: ./measure_fp64_12x1.sh [--timing-only] [A|B|C|all|peak] [STEPS]
  C 2 (default)    Optimized SIMD4, two coupled steps
  A, B, all        Reference, exact SIMD8 replay, or all three in sequence
  peak             Only the 12-rank 256/512-bit register FMA test
  --timing-only    FMA test and phase timings without hardware counters
Run in a Raven shell with 12 physical cores available. JOREK_ROOT defaults to
~/jorek and must contain the built model 710 objects matching the demo.
HELP
}
mode=count
if [[ ${1:-} == --timing-only ]]; then mode=timing; shift; fi
case ${1:-C} in
    A|B|C) cases=("${1:-C}") ;;
    all) cases=(A B C) ;;
    peak) cases=(); mode=timing ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac
steps=${2:-2}
if (( $# > 2 )) || [[ ! $steps =~ ^[1-9][0-9]?$ ]]; then usage >&2; exit 2; fi

demo=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
tools="$demo/epf_tests/fp64"
repo=${JOREK_ROOT:-"$HOME/jorek"}
if type module >/dev/null 2>&1; then
    module purge
    module load intel/2025.1 impi/2021.15 mkl/2026.0 hdf5-mpi/1.14.1 fftw-mpi/3.3.10
fi
# Pick one available logical CPU per physical core, preferring one socket.
cpus=$(python3 - <<'PY'
import os
from pathlib import Path
from collections import defaultdict
info=Path('/proc/cpuinfo').read_text().split('\n\n')[0]
if '8360Y' not in info or 'avx512f' not in info or 'fma' not in info:
    raise SystemExit('[FAIL] The counter masks and peak model require a Xeon Platinum 8360Y.')
cores=defaultdict(dict)
for cpu in sorted(os.sched_getaffinity(0)):
    t=Path(f'/sys/devices/system/cpu/cpu{cpu}/topology')
    socket=int((t/'physical_package_id').read_text())
    cores[socket].setdefault((t/'core_id').read_text().strip(), cpu)
ids=[i for socket in sorted(cores.values(),key=len,reverse=True) for i in socket.values()]
if len(ids)<12: raise SystemExit('[FAIL] Need 12 allowed physical cores.')
print(','.join(map(str,ids[:12])))
PY
)
out=$(mktemp -d "$demo/fp64_12x1.XXXXXXXX")
echo "Results: $out"
exec > >(tee "$out/summary.txt") 2>&1
echo "Host: $(hostname)   12 ranks x 1 thread   CPUs: $cpus"
echo "Nominal FP64 at 2.40 GHz: 921.60 GFLOP/s AVX-512, 460.80 GFLOP/s AVX2"
export OMP_NUM_THREADS=1 MPI_RANKS=12 OMP_DYNAMIC=false MKL_NUM_THREADS=1
export I_MPI_HYDRA_BOOTSTRAP=fork I_MPI_FABRICS=shm I_MPI_PIN=1 I_MPI_PIN_RESPECT_CPUSET=1 I_MPI_PIN_DOMAIN=omp
unset FP64_COUNT
for option in "${!EPF_SIMD_@}"; do unset "$option"; done
mpiicx -O2 -xHost "$tools/fma.c" -o "$out/fma"
if [[ $mode == count ]]; then
    if "$out/fma" probe; then
        export FP64_COUNT=1
    else
        echo "[FAIL] FP64 counter probe failed. Run outside the sandbox on Raven."
        echo "Use --timing-only for phase timing without application GFLOP/s."
    fi
fi
taskset -c "$cpus" mpirun -np 12 "$out/fma"
if [[ $mode == count && -z ${FP64_COUNT:-} ]]; then exit 2; fi
if (( ${#cases[@]} == 0 )); then exit 0; fi

# Only profile the matching production build. Keep all generated code local.
repo=$(cd -- "$repo" && pwd)
cmp "$demo/bin/kinetic_main" "$repo/bin/kinetic_main" ||
    { echo '[FAIL] The demo and JOREK_ROOT binaries differ.'; exit 1; }
sha256sum "$demo/bin/kinetic_main" | tee "$out/production.sha256"
mkdir "$out/build"
cp "$repo/.mod/version.h" "$out/build/"
python3 "$tools/build.py" "$repo" "$out/build" >"$out/build.log" 2>&1 ||
    { tail -12 "$out/build.log"; exit 1; }
export JOREK_BIN_DIR="$out/build"
cp "$demo"/{run_demo.sh,input_fu_2006*,*.dat} "$out/"
ln -s "$demo/initial_state" "$out/initial_state"
sed -i -E "s/^[[:space:]]*nstep[[:space:]]*=[[:space:]]*[0-9]+/ nstep = $steps/i" "$out/input_fu_2006"
grep -q "^ nstep = $steps$" "$out/input_fu_2006"

profile_case() (
    local name=$1
    case "$name" in
        A) export EPF_SIMD_MODE=ref ;;
        B) export EPF_SIMD_MODE=simd8 EPF_SIMD_SCHED=chunk10 EPF_SIMD_SORT=none
           export EPF_SIMD_REGROUP=0 EPF_SIMD_MATH=exact EPF_SIMD_DEPOSIT=replay_buffer ;;
        C) ;; # compiled defaults
    esac
    echo "[RUN] $name  ${EPF_SIMD_MODE:-default}  nstep=$steps  $mode"
    taskset -c "$cpus" "$out/run_demo.sh" >"$out/$name.log" 2>&1 ||
        { tail -18 "$out/$name.log"; exit 1; }
    mv -- "$out"/run.???????? "$out/$name"
    python3 "$tools/report.py" "$out/$name" "$steps" "$mode"
)
for name in "${cases[@]}"; do profile_case "$name"; done
echo "Results: $out"
