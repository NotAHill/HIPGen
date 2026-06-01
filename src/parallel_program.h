/*
 * ParallelProgramGenerator: generates multi-threaded HIP kernels where each
 * thread independently computes the same program body and writes its result
 * to out[tlinear]. The driver hashes all thread outputs as the oracle.
 */
#pragma once

#include "stmt.h"
#include <memory>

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

    std::shared_ptr<SymbolTable> ext_inp_sym_tbl;
    std::shared_ptr<SymbolTable> ext_out_sym_tbl;
    std::shared_ptr<ScopeStmt> new_test;

    // Chosen at construction time, embedded as literals in generated code
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-private-field"
    size_t block_dim_x;
    size_t grid_dim_x;
    bool use_shared;   // true = emit __shared__ scratch buffer in kernel
#pragma clang diagnostic pop
};

} // namespace yarpgen
