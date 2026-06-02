/*
 * ParallelProgramGenerator: generates multi-threaded HIP kernels where each
 * thread independently computes the same program body and writes its result
 * to out[tlinear]. The driver hashes all thread outputs as the oracle.
 */
#pragma once

#include "stmt.h"
#include <memory>
#include <vector>

namespace yarpgen {

class ParallelProgramGenerator {
  public:
    ParallelProgramGenerator();
    void emit();

  private:
    // Emit the __global__ kernel function to func.hip
    void emitKernel(std::shared_ptr<EmitCtx> ctx, std::ostream &stream);
    // Emit driver.hip: hash(), init(), checksum(), main()
    void emitDriver(std::shared_ptr<EmitCtx> ctx, std::ostream &stream);
    // Emit the fixed 2-thread flag-passing kernel (semaphore mode only)
    void emitSemaphoreKernel(std::shared_ptr<EmitCtx> ctx, std::ostream &stream);

    std::shared_ptr<SymbolTable> ext_inp_sym_tbl;
    std::shared_ptr<SymbolTable> ext_out_sym_tbl;
    std::shared_ptr<ScopeStmt> new_test;

    // Chosen at construction time, embedded as literals in generated code
    size_t block_dim_x;
    size_t grid_dim_x;
    bool use_shared;   // true = emit __shared__ scratch buffer in kernel

    // Barrier mode state (populated when BARRIER_BLOCK or BARRIER_WARP active)
    size_t barrier_d{0};
    std::vector<std::vector<unsigned int>> permutations;  // [barrier_d][block_dim_x]

    // Atomic mode state (chosen at construction)
    size_t atomic_num_reductions{0};  // for ATOMIC_REDUCTION
    size_t atomic_num_pairs{0};        // for ATOMIC_SECTION (counter/special pairs)
};

} // namespace yarpgen
