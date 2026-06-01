#include "parallel_program.h"
#include "data.h"
#include "emit_policy.h"
#include "gen_policy.h"
#include "ir_value.h"
#include "options.h"
#include "stmt.h"
#include "type.h"
#include "utils.h"

#include <fstream>
#include <memory>
#include <sstream>

using namespace yarpgen;

ParallelProgramGenerator::ParallelProgramGenerator() {
    // Choose grid/block dimensions at generation time.
    // Embedded as literals so compiler can apply thread-count-specific optimisations.
    auto gen_ctx = std::make_shared<GenCtx>();
    auto gen_pol = gen_ctx->getGenPolicy();

    block_dim_x = rand_val_gen->getRandId(gen_pol->block_dim_x_distr);
    grid_dim_x  = rand_val_gen->getRandId(gen_pol->grid_dim_x_distr);
    use_shared  = false;  // set properly in Task 8

    // Phase 1: generate program structure (same as ProgramGenerator)
    new_test = ScopeStmt::generateStructure(gen_ctx);

    // Create external input variables
    ext_inp_sym_tbl = std::make_shared<SymbolTable>();
    ext_out_sym_tbl = std::make_shared<SymbolTable>();
    auto pop_ctx = std::make_shared<PopulateCtx>();
    gen_pol = pop_ctx->getGenPolicy();

    size_t inp_vars_num = rand_val_gen->getRandValue(gen_pol->min_inp_vars_num,
                                                     gen_pol->max_inp_vars_num);
    for (size_t i = 0; i < inp_vars_num; ++i) {
        auto new_var = ScalarVar::create(pop_ctx);
        ext_inp_sym_tbl->addVar(new_var);
        ext_inp_sym_tbl->addVarExpr(std::make_shared<ScalarVarUseExpr>(new_var));
    }

    pop_ctx->setExtInpSymTable(ext_inp_sym_tbl);
    pop_ctx->setExtOutSymTable(ext_out_sym_tbl);

    // Phase 2: populate — fills in real semantics, creates output variables
    new_test->populate(pop_ctx);

    // "zero" variable to prevent compiler from deducing input-output relationships
    auto zero_var = std::make_shared<ScalarVar>(
        "zero", IntegralType::init(IntTypeID::INT),
        IRValue(IntTypeID::INT, IRValue::AbsValue{false, 0}));
    zero_var->setIsDead(false);
    ext_inp_sym_tbl->addVar(zero_var);
}

void ParallelProgramGenerator::emitKernel(std::shared_ptr<EmitCtx> ctx,
                                           std::ostream &stream) {}

void ParallelProgramGenerator::emitDriver(std::shared_ptr<EmitCtx> ctx,
                                           std::ostream &stream) {}

void ParallelProgramGenerator::emit() {}
