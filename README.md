HIPGen
======

[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE.txt)

``HIPGen`` is a random program generator for **testing HIP/ROCm GPU compilers**. It
is built on top of [YARPGen](https://github.com/intel/yarpgen) and extends it with a
HIP backend that emits GPU kernels exercising a range of GPU-specific behaviours:
thread synchronisation, warp/block barriers, atomics, semaphores, and dead/live
code motion across kernels.

Each generated program is guaranteed to be statically and dynamically correct (no
undefined behaviour). When compiled and run it produces a single checksum — a hash
of all global output values. That checksum must be identical across compilers,
optimisation levels, and codegen backends. **If two configurations disagree, you've
found a miscompilation.**

How it works
------------

For each test, HIPGen emits three files into an output directory:

| File         | Contents                                                        |
|--------------|-----------------------------------------------------------------|
| `func.hip`   | The generated `__global__` kernel(s) and helpers                |
| `driver.hip` | `main()` — allocates buffers, launches the kernel, prints hash  |
| `init.h`     | `extern` declarations shared between the two                    |

Differential testing compiles each program several ways and compares the printed
checksums. HIPGen's default oracle is **2-axis** — optimisation level (`-O0` vs
`-O3`) × instruction selector (SelectionDAG vs GlobalISel) — giving four
configurations per program. A mismatch is saved for reduction and triage.

Requirements
------------

* A C++17 host compiler and [CMake](https://cmake.org/) ≥ 3.x (to build the generator)
* [ROCm](https://rocm.docs.amd.com/) with `hipcc` on your `PATH` (to compile/run tests)
* An AMD GPU to execute the generated programs

The generator itself builds and runs anywhere; only compiling and running the
generated `.hip` programs needs ROCm + a GPU.

Building
--------

```sh
mkdir build
cd build
cmake ..
make
```

This produces the `yarpgen` binary in `build/`.

Generating a single test
-------------------------

```sh
mkdir -p out
./build/yarpgen --std=hip --mode=basic -o out
```

This writes `func.hip`, `driver.hip`, and `init.h` into `out/`. Compile and run it
manually with:

```sh
hipcc out/driver.hip -o out/test && ./out/test   # prints a checksum
```

Useful generator flags:

| Flag                 | Meaning                                                        |
|----------------------|----------------------------------------------------------------|
| `--std=hip`          | Emit a HIP program (required for all modes below)              |
| `--mode=<mode>`      | Select a HIP generation mode (see table); repeatable          |
| `-o, --out-dir=<d>`  | Output directory (must already exist; default `.`)            |
| `-s, --seed=<n>`     | Fixed seed for reproducibility (`0` = random)                 |
| `--no-arrays=<bool>` | Scalars only, no array generation                             |
| `--warp-size=<32\|64>` | Warp/wavefront size for `barrier-warp` (64 for GCN/CDNA)     |

### Generation modes

| `--mode`            | What it stresses                                              |
|---------------------|---------------------------------------------------------------|
| *(none)*            | Single-thread baseline kernel                                 |
| `simple-sync`       | Single thread with `__syncthreads()` / `__syncwarp()`        |
| `basic`             | Parallel kernel, one element per thread                       |
| `barrier-block`     | Block-level barrier synchronisation                          |
| `barrier-warp`      | Warp-level barrier synchronisation                           |
| `atomic-section`    | Atomics guarding critical sections                           |
| `atomic-reduction`  | Atomic reductions                                            |
| `semaphore`         | Semaphore-style coordination between threads                 |
| `emi-dead`          | Equivalence-modulo-inputs: dead code paths                   |
| `emi-live`          | Equivalence-modulo-inputs: live code paths                   |

Differential testing
---------------------

The recommended entry point is the differential test driver, which generates many
programs, compiles each under all configurations, and reports per-config statistics.

Run a single mode:

```sh
# test_differential.sh [yarpgen] [hipcc] [num_tests] [mode_flags] [bugs_dir]
scripts/test_differential.sh ./build/yarpgen hipcc 300 "--mode=basic" /path/to/bugs
```

Run every mode in sequence:

```sh
# run_all_modes.sh [yarpgen] [hipcc] [num_tests] [bugs_dir]
scripts/run_all_modes.sh ./build/yarpgen hipcc 300 /path/to/bugs
```

Tunable via environment variables:

| Variable          | Default | Meaning                                  |
|-------------------|---------|------------------------------------------|
| `COMPILE_TIMEOUT` | `60`    | Per-compile timeout (seconds)            |
| `RUN_TIMEOUT`     | `60`    | Per-run timeout (seconds)                |
| `NO_ARRAYS`       | `true`  | Generate scalars only (`false` to enable arrays) |

Any checksum mismatch is saved into the bugs directory, categorised by mode
(`parallel-basic`, `barrier`, `atomic`, `single-thread-sync`, …).

Reducing a bug
--------------

Once you have a failing test directory (containing `func.hip`, `driver.hip`,
`init.h`), shrink it to a minimal reproducer with the delta-debugging reducer:

```sh
# reduce.sh <test_dir> [oracle]
scripts/reduce.sh /path/to/bug            # default oracle: o0_vs_o3
scripts/reduce.sh /path/to/bug isel       # oracle: GlobalISel vs SelectionDAG at -O3
```

It merges the test into a single self-contained file and iteratively removes lines
while the mismatch still reproduces, writing the result to `<test_dir>/reduced.hip`.

Credits
-------

HIPGen extends [YARPGen](https://github.com/intel/yarpgen) by Vsevolod Livinskii,
Dmitry Babokin, and John Regehr. See [their PLDI'23 paper](papers/yarpgen-pldi-2023.pdf)
and [OOPSLA'20 paper](papers/yarpgen-ooplsa-2020.pdf) for the design of the
underlying generator. The HIP backend, GPU generation modes, and differential
testing / reduction tooling are this project's contribution.

License
-------

Apache-2.0. See [LICENSE.txt](LICENSE.txt).
