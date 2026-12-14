# Fu energetic-particle demo on one host

Run either command from this directory. Both advance the fluid and particles for 5 coupled steps in a new `run.*` directory.

| Command | Starting state |
|---|---|
| `./run_demo.sh` | Load the saved step-zero fluid and particle checkpoints from `initial_state/` and begin coupled evolution. |
| `./run_demo_fresh.sh` | Construct the total-pressure equilibrium, initialize the Fu particles and pressure-balanced fluid, then begin coupled evolution from that new pair. |

The saved pair, `jorek_ep_init.h5` and `part_restart_init.h5`, contains the 100,000-marker population and its matching pressure-balanced fluid state at time zero. Each launcher copies its starting states into its own output directory before evolution. Use the fresh launcher after changing the equilibrium or particle loading parameters.

## Runtime and physics

The launchers use local Intel MPI with shared-memory communication. The default is 6 MPI ranks × 2 OpenMP threads on 12 physical cores, with two ranks per toroidal harmonic group. Set `MPI_RANKS` and `OMP_NUM_THREADS` to override the layout. Choose a rank count divisible by three and enough physical cores for all threads.

The executables come from `./bin`. Set `JOREK_BIN_DIR` to use another compatible build. Both launchers use `kinetic_main`. The fresh launcher also uses `jorek_model710_1_1_1`.

| Setting | Demo value |
|---|---|
| Model | 710 |
| Initial grid and flux grid | 21 × 21 each |
| Initial energetic-particle markers | 100,000 |
| Loading and target EP beta fraction | Fu closed orbit, 0.25 |
| Stored toroidal components / initialization planes | 5 / 8 |
| Coupled fluid steps / normalized timestep | 5 / 0.5 |
| Target particle timestep | 2 × 10⁻¹⁰ s |

The demo retains feedback on every particle substep. Each invocation prints its output directory and copies the namelists and profile tables there. A fresh run writes `logfile_eq` for equilibrium and `logfile_gen_ep` for initialization. Closed-orbit sampling can be quiet before the first batch completes.

Both launchers write the coupled output to `logfile`. With the supplied `input_fu_2006`, look for `After step 000005` in the coupled log. The two-step output interval schedules numbered checkpoint pairs at steps 2 and 4. To change the run length, edit `nstep` in that input. To change the checkpoint interval, edit `nout` and `nout_particles` together.

## One-step bitwise check at 12 x 1

Run `./comparison_demo_12x1.sh` from the demo directory with the usual MPI environment.
It runs three cases sequentially, each with 12 MPI ranks and one OpenMP thread per rank.
It sets `nstep=1` in a private copy and clears inherited `EPF_SIMD_*` settings.

| Case | Particle evolution | Required comparison |
|---|---|---|
| A | Scalar reference (`ref`) | A target and case B |
| B | `simd8`, `chunk10`, no sorting or regrouping, exact math, replay buffer | B target and case A |
| C | Compiled default (`simd4`, SVML, element grouping and combined deposition) | C target |

The fixed one-step results live in `targets_12x1/{A,B,C}`. The script saves new results in
`comparison_12x1.XXXXXXXX/{A,B,C}` and the timings and verdicts in `comparison.txt`.
A failed required comparison returns a nonzero exit status. Differences between C and A or B
are informational. Each check covers the final fluid and particle HDF5 datasets and attributes
including signed zeros, macroscopic diagnostics, particle totals and live counts. Build revision
labels are excluded. The comparison uses Python with NumPy and h5py, loading
`python-waterboa/2025.06` on Raven if needed.

Use `JOREK_BIN_DIR=/path/to/bin ./comparison_demo_12x1.sh` to test another build.
Pass an existing one-step results directory containing A, B and C as the optional first argument
to compare against that set. To compare saved results without launching MPI, run
`python3 epf_tests/compare_step1.py targets_12x1 RESULTS_DIR` with NumPy and h5py available.
Use the five-step procedure below to check how differences evolve over time.

## FP64 throughput on 12 physical Raven cores

Run these commands from a native Raven shell on one Xeon Platinum 8360Y node.
Use 12 available physical cores, with no simultaneous VTune collection.

```bash
./measure_fp64_12x1.sh          # C, two steps
./measure_fp64_12x1.sh all 1    # A, B and C, one step each
./measure_fp64_12x1.sh C 5      # C, first step and four subsequent steps
./measure_fp64_12x1.sh peak     # register FMA benchmark only
./measure_fp64_12x1.sh --timing-only C 2
```

The script selects 12 distinct cores in the current CPU affinity mask. It runs one
MPI rank per core and sets OpenMP and MKL to one computation thread per rank.
It loads the production modules in its shell. For JOREK runs it needs a completed
Intel model 710 build in `~/jorek` (override with `JOREK_ROOT`) matching the demo
binary. Keep the build objects, module files and dependency files available.
The profiler recompiles private copies of the two drivers with timing and counter
markers and links them with the existing objects. It leaves the production tree,
executables, inputs and targets in place.

The [Intel 8360Y specifications](https://www.intel.com/content/www/us/en/products/sku/212459/intel-xeon-platinum-8360y-processor-54m-cache-2-40-ghz/specifications.html)
give a base frequency of 2.40 GHz and two AVX-512 FMA units per core.
The nominal peak is 12 cores x 2.40 GHz x 2 FMAs/cycle x 8 doubles x 2 FLOPs
= 921.6 GFLOP/s. The corresponding 256-bit ceiling is 460.8 GFLOP/s.
Actual frequency can vary. The register test reports the best of four timed
trials at each width using the known number of independent FMAs.

Each `fp64_12x1.XXXXXXXX/` holds `summary.txt`, the build log, and a directory
per case with `fp64.csv`, rank counter data and the simulation log. Step 1 includes
solver setup. Compare subsequent steps separately. Matrix assembly and sparse
solve are included in MHD. The coupled step includes all phases and intervening
work through conservation checks. Do not add these overlapping rows.

- Average GFLOP/s sums the rank-local operation counts and divides by wall time
  from the earliest entry to the last exit on the same host. This includes rank skew.
- Best 50 ms GFLOP/s uses the fastest common interval wholly inside that phase
  on all 12 ranks. One observer thread per rank reads its main thread's counters
  on the same core. Each sample must arrive within 1 ms of its scheduled boundary.
  Rates use actual elapsed time. Short phases may have no complete window.
  Both percentages use the 921.6 GFLOP/s nominal hardware peak.
- Counts use [Intel's Ice Lake-SP events](https://github.com/intel/perfmon/blob/main/ICX/events/icelakex_core.json)
  for retired scalar, 128-, 256- and 512-bit double arithmetic, weighted by 1, 2, 4
  and 8. FMA already counts twice. These are hardware operation counts, including
  library arithmetic on each rank's main thread. They exclude helper threads.
  The counter group requires at least 99% running coverage and is calibrated with
  known FMA counts. The profiler leaves floating-point control settings unchanged.
- If Linux denies hardware counters, the default command reports the failed probe
  and returns a nonzero status after the FMA test. Use `--timing-only` for phase
  durations in the sandbox. Application rates then show `N/A`.

## Validation and timing for future optimizations

**Use 12 × 1 for bitwise validation. Benchmark both 12 × 1 and 6 × 2.** Layouts are MPI ranks × OpenMP threads per rank. Compare the control and candidate within each layout. Changing the MPI decomposition can change the order of floating-point sums.

| Layout | Launcher settings | Numerical check | Performance test |
|---|---|---|---|
| 12 × 1 | `MPI_RANKS=12 OMP_NUM_THREADS=1` | Require bitwise agreement with the control | Required |
| 6 × 2 | `MPI_RANKS=6 OMP_NUM_THREADS=2` | Check against measured run-to-run variation | Required |

The **original 12 × 1 reference** is `run.G5o4fEwO`, built from `Merge_AUG_Hybrid_02_treat_irregular_develop20260829` at `9b644bf935cec81e997a20eb69502f0cd629cbe0`. The standard demo configuration changes only `n_tor` and `n_plane`, which explains the `-dirty` revision suffix. Optimized revision `6c91ec12f` matched all 462 scientific datasets at steps 2, 4 and 5. Use this fixed reference to check cumulative correctness and the most recent accepted build to measure incremental performance. See the [original build, comparison and replay instructions](ep_base.DpqaWVKs/README.md).

Run each build sequentially with `./run_demo.sh`, setting `JOREK_BIN_DIR` to its absolute binary directory. Keep the saved `initial_state/` pair, inputs, compiler settings and 12 physical cores identical. Use the original five coupled steps with feedback every substep. Confirm 2,548 substeps per step and 99,992 live markers after each step.

- **12 × 1** — Run `bash epf_tests/check_replay.sh CONTROL CANDIDATE` and `python3 ep_validation.PcUopiA3/bits.py CONTROL CANDIDATE` on the two run directories. Require byte-for-byte agreement of numeric datasets and attributes in both fluid and particle checkpoints at steps 2, 4 and 5, including signed zeros. Check macroscopic diagnostics, particle totals and live counts at logged precision. Exclude only build provenance. Repeat this check on the rebuilt binary before installation.
- **6 × 2** — Use `python3 epf_tests/compare_parallel.py CONTROL CANDIDATE` and compare repeats of each build. Require exact integer data and finite values. Investigate floating-point differences outside the spread measured in repeated runs.
- **Both layouts** — Use `python3 epf_tests/measure_steps.py CONTROL CANDIDATE` for each matched pair. Report step 1 separately from the steps 2–5 average. Include rank-mean and slowest-rank particle and coupled times, throughput, speedups and run directories. See the [matched timing example](ep_validation.PcUopiA3/table.md).

### Why 6 × 2 runs can differ with identical initial conditions

In repeated runs of `6c91ec12f`, the first difference arose during **MHD matrix and right-hand-side assembly**. Step 1 particle states after all 2,548 pushes, deposited feedback and projected fields matched bit for bit. After the fluid solve, the maximum absolute difference in nodal values and deltas was 1.34 × 10⁻¹⁵. Step 2 began with identical particles and slightly different fields. Particle trajectories then diverged.

In `matrix/construct_matrix_mod.f90`, two threads can add neighboring elements' contributions to the same entry. OpenMP atomic additions and critical sections protect the updates but allow different addition orders. Floating-point rounding depends on that order. With 12 × 1, each rank has one thread, so these updates occur in a fixed order.

All 539 local element calculations matched. Replaying the observed addition orders reproduced all 42 differing right-hand-side entries exactly. Enforcing a fixed assembly order restored bitwise agreement in two full 6 × 2 runs at steps 2, 4 and 5. This slowed assembly, so the change remains confined to the diagnostic build. See the [investigation and replay evidence](ep_origin.9CqMulKJ/README.md).

## Particle evolution benchmark

The optimized model 710 build packs field coefficients once per element for each particle-group advance, shares the interpolation basis between field values and their deltas, skips unused spatial derivatives of static field deltas, reuses the previous mesh search geometry, computes only the basis values needed for deposition, and vectorizes feedback deposition contiguously across the 16 `(m, l)` basis entries (`mod_epf_deposit`, commit `83688c6d9`). Each full run starts with the same 100,000 markers and executes 2,548 particle substeps per fluid step, finishing step 1 with 99,992 live markers and retaining them through step 5.

The times below average steps 2–5 (excluding step-1 startup). The particle timer includes feedback deposition.

### Vectorized feedback deposition (`83688c6d9` vs `d690889d8` baseline)

| MPI ranks × threads | Baseline EP mean / max (s) | Optimized EP mean / max (s) | EP speedup (mean / max) | Rate (M substeps/s) | Baseline coupled max (s) | Optimized coupled max (s) | Coupled speedup |
|---|---:|---:|---:|---:|---:|---:|---:|
| 6 × 2 (2 A/B pairs) | 52.47 / 54.22 | 28.98 / 29.67 | 1.81× / 1.83× | 4.70 → 8.59 | 56.51 | 31.87 | 1.77× |
| 12 × 1 (candidate) | 51.86 / 53.18 | 28.84 / 29.56 | 1.80× / 1.80× | 4.79 → 8.62 | 55.68 | 32.04 | 1.74× |
| 12 × 1 (installed `./bin`) | 51.86 / 53.18 | 28.83 / 29.74 | 1.80× / 1.79× | 4.79 → 8.57 | 55.68 | 32.20 | 1.73× |

- **12 × 1 exact replay:** `bash epf_tests/check_replay.sh run.kws1nokZ run.HVMuh01J` and `bash epf_tests/check_replay.sh run.kws1nokZ run.PN9ylUwd` both match bit-identically across steps 2, 4 and final checkpoints, `macroscopic_vars.dat`, and logged particle counts (excluding `/RCS_version`).
- **6 × 2 parallel repeatability:** across all 462 checkpoint datasets, `epf_tests/compare_parallel.py` gave final `flux_qpar_t` relative L2 differences of 3.51e-7 (`run.V8yvfB78` vs `run.eNc6mFJF`) and 4.15e-7 (`run.BAi1GOOn` vs `run.QjsfaGru`) versus 4.50e-7 between baseline repeats (`run.V8yvfB78` vs `run.BAi1GOOn`), final particle `x`/`v` relative L2 differences of 3.73e-14/2.85e-12 and 7.65e-15/1.48e-12 versus 7.98e-15/1.56e-12 between baseline repeats, and exact agreement on all integer datasets.
- **Historical builds** — This benchmark used `./bin_d690889d8` as the control and `83688c6d9` as the optimized build.

### Earlier baseline (`7e683a844` vs original `9b644bf93`, slowest MPI rank, steps 2–5)

[Per-step timings](epf_tests/particle_step_timings.csv)

| MPI ranks × threads | Original particle (s) | Optimized particle (s) | Particle speedup | Original coupled (s) | Optimized coupled (s) |
|---|---:|---:|---:|---:|---:|
| 6 × 2 | 84.66 | 65.55 | 1.29× | 88.30 | 68.01 |
| 12 × 1 | 73.97 | 66.36 | 1.11× | 76.48 | 68.67 |

Reproduce the earlier 12 × 1 replay check with `bash epf_tests/check_replay.sh run.2TcTsKc0 run.7IRHaB6k` and the earlier 6 × 2 comparison with `python epf_tests/compare_parallel.py run.5GaYC9DV run.C1sM7KZ7` (`run.Vod9FOZD run.5GaYC9DV` for the original-run repeat).
