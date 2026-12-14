#!/usr/bin/env bash
set -euo pipefail

# Default single-host layout: MPI ranks and OpenMP threads per rank.
MPI_RANKS=${MPI_RANKS:-6}
export OMP_NUM_THREADS=${OMP_NUM_THREADS:-2}

case_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
bin_dir=${JOREK_BIN_DIR:-"$case_dir/bin"}
bin_dir=$(cd -- "$bin_dir" && pwd)
eq="$bin_dir/jorek_model710_1_1_1"
kinetic="$bin_dir/kinetic_main"
seed_dir="$case_dir/initial_state"
if [[ $# == 0 ]]; then
    for checkpoint in jorek_ep_init.h5 part_restart_init.h5; do
        [[ -s "$seed_dir/$checkpoint" ]] || { echo "Missing checkpoint: $seed_dir/$checkpoint" >&2; exit 1; }
    done
elif [[ $# == 1 && $1 == --fresh ]]; then
    [[ -x "$eq" ]] || { echo "Missing executable: $eq" >&2; exit 1; }
else
    echo "Usage: $0 [--fresh]" >&2
    exit 2
fi
[[ -x "$kinetic" ]] || { echo "Missing executable: $kinetic" >&2; exit 1; }
command -v mpirun >/dev/null || { echo "Load the Intel MPI runtime for the case binaries." >&2; exit 1; }

# Single-host Intel MPI launch. Each rank receives one OpenMP team.
export OMP_DYNAMIC=false
export OMP_PLACES=cores
export OMP_PROC_BIND=close
export I_MPI_HYDRA_BOOTSTRAP=fork
export I_MPI_FABRICS=shm
# Use Raven's system GPFS library when available, or the local copy in the sandbox.
export I_MPI_EXTRA_FILESYSTEM=${I_MPI_EXTRA_FILESYSTEM:-1}
if [[ ! -r /usr/lib64/libgpfs.so && -r "$HOME/gpfs_lib/libgpfs.so" ]]; then
    export LD_LIBRARY_PATH="${LD_LIBRARY_PATH:+$LD_LIBRARY_PATH:}$HOME/gpfs_lib"
fi
export I_MPI_PIN=1
export I_MPI_PIN_RESPECT_CPUSET=1
export I_MPI_PIN_DOMAIN=omp
export OMP_STACKSIZE=${OMP_STACKSIZE:-256M}

work=$(mktemp -d "$case_dir/run.XXXXXXXX")
echo "Using $MPI_RANKS MPI ranks and $OMP_NUM_THREADS OpenMP threads per rank"
echo "Demo outputs: $work"
cd -- "$work"
cp "$case_dir"/input_fu_2006* "$case_dir"/*.dat .
run_stage() {
    local executable=$1 input=$2 log=$3
    local start=$SECONDS
    mpirun -np "$MPI_RANKS" "$executable" < "$input" 2>&1 | tee "$log"
    # JOREK can exit successfully even when checkpoint I/O failed.
    if grep -Fq -e 'HDF5-DIAG: Error' -e 'MPI_File_open failed' "$log"; then
        echo "HDF5 or MPI-IO failure; see $work/$log" >&2
        exit 1
    fi
    echo "$log elapsed: $((SECONDS - start)) s"
}
require_file() {
    [[ -s "$1" ]] || { echo "Stage did not produce $1; see $2" >&2; exit 1; }
}

if [[ ${1:-} == --fresh ]]; then
    run_stage "$eq" input_fu_2006_equilibrium logfile_eq
    require_file jorek000000.h5 logfile_eq
    cp jorek000000.h5 jorek_restart_eq_total_pressure.h5
    cp jorek_restart_eq_total_pressure.h5 jorek_restart.h5

    run_stage "$kinetic" input_fu_2006_gen_ep logfile_gen_ep
    require_file jorek_ep_init.h5 logfile_gen_ep
    require_file part_restart_init.h5 logfile_gen_ep
    seed_dir="$work"
fi

cp "$seed_dir/jorek_ep_init.h5" jorek_restart.h5
cp "$seed_dir/jorek_ep_init.h5" jorek000000.h5
cp "$seed_dir/part_restart_init.h5" part_restart.h5
cp "$seed_dir/part_restart_init.h5" part_restart_000000.h5

run_stage "$kinetic" input_fu_2006 logfile
grep -Fq 'Writing final part_restart.h5' logfile || { echo "Incomplete coupled run; see $work/logfile" >&2; exit 1; }
echo "Demo finished in $work"
