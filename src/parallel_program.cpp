#include "parallel_program.h"
#include "data.h"
#include "emit_policy.h"
#include "options.h"
#include "stmt.h"
#include "type.h"

#include <fstream>
#include <memory>
#include <sstream>

using namespace yarpgen;

ParallelProgramGenerator::ParallelProgramGenerator()
    : block_dim_x(128), grid_dim_x(4), use_shared(false) {
    ext_inp_sym_tbl = std::make_shared<SymbolTable>();
    ext_out_sym_tbl = std::make_shared<SymbolTable>();
}

void ParallelProgramGenerator::emitKernel(std::shared_ptr<EmitCtx> ctx,
                                           std::ostream &stream) {}

void ParallelProgramGenerator::emitDriver(std::shared_ptr<EmitCtx> ctx,
                                           std::ostream &stream) {}

void ParallelProgramGenerator::emit() {}
