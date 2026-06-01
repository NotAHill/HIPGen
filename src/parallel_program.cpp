#include "parallel_program.h"
#include "context.h"
#include "data.h"
#include "emit_policy.h"
#include "expr.h"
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
                                           std::ostream &stream) {
    Options &options = Options::getInstance();

    stream << "#include \"init.h\"\n";
    stream << "#include <hip/hip_runtime.h>\n";
    stream << "#include <algorithm>\n\n";

    // __device__ hash for use inside the kernel
    stream << "__device__ __forceinline__ void hip_hash("
              "unsigned long long int* seed, unsigned long long int v) {\n";
    stream << "    *seed ^= v + 0x9e3779b9ULL + ((*seed) << 6) + ((*seed) >> 2);\n";
    stream << "}\n\n";

    // --- Kernel declaration ---
    stream << "__global__ void test_kernel(";
    bool emit_any = false;

    // Input vars by value
    for (auto &var : ext_inp_sym_tbl->getVars()) {
        if (!options.getAllowDeadData() && var->getIsDead())
            continue;
        stream << (emit_any ? ", " : "");
        stream << var->getType()->getName(ctx) << " " << var->getName(ctx);
        emit_any = true;
    }
    // Input arrays as const pointers
    for (auto &arr : ext_inp_sym_tbl->getArrays()) {
        if (!options.getAllowDeadData() && arr->getIsDead())
            continue;
        auto arr_type = std::static_pointer_cast<ArrayType>(arr->getType());
        stream << (emit_any ? ", " : "");
        stream << "const " << arr_type->getBaseType()->getName(ctx)
               << "* __restrict__ " << arr->getName(ctx);
        emit_any = true;
    }
    // Per-thread output array
    stream << (emit_any ? ", " : "");
    stream << "unsigned long long int* __restrict__ out";

    // EMI dead[] if any EMI mode active
    if (options.hasAnyEMIMode())
        stream << ", const int* dead";

    stream << ") {\n";

    // --- Thread index ---
    stream << "    const int tlinear = (int)blockIdx.x * " << block_dim_x
           << " + (int)threadIdx.x;\n\n";

    // --- Declare output variables as thread-local ---
    // IMPORTANT: do NOT call ctx->addHIPOutputVar — output vars are local
    // and must emit as plain names (no *d_ dereferencing)
    for (auto &var : ext_out_sym_tbl->getVars()) {
        if (!options.getAllowDeadData() && var->getIsDead())
            continue;
        auto init_val = std::make_shared<ConstantExpr>(var->getInitValue());
        auto decl = std::make_shared<DeclStmt>(var, init_val);
        decl->emit(ctx, stream, "    ");
        stream << "\n";
    }
    stream << "\n";

    // --- Generated test body ---
    ctx->setHIPKernel(true);
    ctx->setGenPolicy(std::make_shared<GenPolicy>());
    new_test->emit(ctx, stream, "    ");
    ctx->setHIPKernel(false);

    // --- Hash output vars into per-thread slot ---
    stream << "\n    // Aggregate thread result into out[tlinear]\n";
    stream << "    unsigned long long int _t = 0ULL;\n";
    for (auto &var : ext_out_sym_tbl->getVars()) {
        if (!options.getAllowDeadData() && var->getIsDead())
            continue;
        stream << "    hip_hash(&_t, (unsigned long long int)"
               << var->getName(ctx) << ");\n";
    }
    stream << "    out[tlinear] = _t;\n";
    stream << "}\n";
}

void ParallelProgramGenerator::emitDriver(std::shared_ptr<EmitCtx> ctx,
                                           std::ostream &stream) {}

void ParallelProgramGenerator::emit() {
    Options &options = Options::getInstance();
    auto emit_ctx = std::make_shared<EmitCtx>();

    std::ofstream out_file;
    std::string out_dir = options.getOutDir() + "/";

    auto open_file = [&out_file, &out_dir](std::string file_name) {
        out_file.open(out_dir + file_name);
        if (!out_file)
            ERROR(std::string("Can't open file ") + file_name);
    };

    // init.h: extern declarations for input/output scalars, consumed by the
    // driver and pulled into the kernel translation unit via #include.
    open_file("init.h");
    for (auto &var : ext_inp_sym_tbl->getVars()) {
        if (!options.getAllowDeadData() && var->getIsDead())
            continue;
        out_file << "extern " << var->getType()->getName(emit_ctx) << " "
                 << var->getName(emit_ctx) << ";\n";
    }
    for (auto &var : ext_out_sym_tbl->getVars()) {
        if (!options.getAllowDeadData() && var->getIsDead())
            continue;
        out_file << "extern " << var->getType()->getName(emit_ctx) << " "
                 << var->getName(emit_ctx) << ";\n";
    }
    out_file.close();

    // func.hip: the __global__ kernel.
    open_file("func.hip");
    out_file << "/*\n";
    options.dump(out_file);
    out_file << "*/\n";
    emitKernel(emit_ctx, out_file);
    out_file.close();

    // driver.hip: host harness (Task 6).
    open_file("driver.hip");
    emitDriver(emit_ctx, out_file);
    out_file.close();
}
