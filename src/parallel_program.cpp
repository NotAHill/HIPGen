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

// Size of the EMI dead[] array — keep in sync with EMI_DEAD_SIZE in
// stmt.cpp and program.cpp.
static constexpr int EMI_DEAD_SIZE = 8;

ParallelProgramGenerator::ParallelProgramGenerator() {
    // Choose grid/block dimensions at generation time.
    // Embedded as literals so compiler can apply thread-count-specific optimisations.
    auto gen_ctx = std::make_shared<GenCtx>();
    auto gen_pol = gen_ctx->getGenPolicy();

    block_dim_x = rand_val_gen->getRandId(gen_pol->block_dim_x_distr);
    grid_dim_x  = rand_val_gen->getRandId(gen_pol->grid_dim_x_distr);
    use_shared  = rand_val_gen->getRandId(gen_pol->shared_var_prob);

    // For barrier-warp: one-warp blocks; size from --warp-size (default 32)
    Options &options = Options::getInstance();
    if (options.hasHIPMode(HIPMode::BARRIER_WARP))
        block_dim_x = options.getWarpSize();

    // For semaphore: exactly 2 threads in 1 block (fixed — not a distribution)
    if (options.hasHIPMode(HIPMode::SEMAPHORE)) {
        block_dim_x = 2;
        grid_dim_x  = 1;
    }

    // Generate permutation arrays for barrier modes
    if (options.hasHIPMode(HIPMode::BARRIER_BLOCK) ||
        options.hasHIPMode(HIPMode::BARRIER_WARP)) {
        barrier_d = gen_pol->barrier_d_val;
        permutations.resize(barrier_d);
        for (size_t i = 0; i < barrier_d; ++i) {
            // Identity permutation {0, 1, ..., block_dim_x - 1}
            permutations[i].resize(block_dim_x);
            for (size_t j = 0; j < block_dim_x; ++j)
                permutations[i][j] = static_cast<unsigned int>(j);
            // Fisher-Yates shuffle using rand_val_gen
            for (size_t j = block_dim_x - 1; j > 0; --j) {
                size_t k = rand_val_gen->getRandValue(
                    static_cast<size_t>(0), j);
                std::swap(permutations[i][j], permutations[i][k]);
            }
        }
    }

    // Choose atomic mode counts (embedded as literals in generated code)
    if (options.hasHIPMode(HIPMode::ATOMIC_REDUCTION))
        atomic_num_reductions = rand_val_gen->getRandValue(
            static_cast<size_t>(1), static_cast<size_t>(5));
    if (options.hasHIPMode(HIPMode::ATOMIC_SECTION))
        atomic_num_pairs = rand_val_gen->getRandValue(
            static_cast<size_t>(1), static_cast<size_t>(5));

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

    // Semaphore mode has a fixed, dedicated kernel structure — dispatch and return
    if (options.hasHIPMode(HIPMode::SEMAPHORE)) {
        emitSemaphoreKernel(ctx, stream);
        return;
    }

    bool is_barrier = options.hasHIPMode(HIPMode::BARRIER_BLOCK) ||
                      options.hasHIPMode(HIPMode::BARRIER_WARP);
    bool is_warp    = options.hasHIPMode(HIPMode::BARRIER_WARP);
    bool is_atomic_red = options.hasHIPMode(HIPMode::ATOMIC_REDUCTION);
    bool is_atomic_sec = options.hasHIPMode(HIPMode::ATOMIC_SECTION);

    stream << "#include \"init.h\"\n";
    stream << "#include <hip/hip_runtime.h>\n";
    stream << "#include <algorithm>\n\n";

    if (is_warp)
        stream << "#define WARP_SIZE " << block_dim_x << "\n\n";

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
        // Body references device arrays with a d_ prefix (see
        // SubscriptExpr::emit HIP path), so the parameter must match.
        stream << "const " << arr_type->getBaseType()->getName(ctx)
               << "* __restrict__ d_" << arr->getName(ctx);
        emit_any = true;
    }
    // Per-thread output array
    stream << (emit_any ? ", " : "");
    stream << "unsigned long long int* __restrict__ out";

    // Barrier permutation array
    if (is_barrier)
        stream << ", const unsigned int* __restrict__ perms";

    // EMI dead[] if any EMI mode active
    if (options.hasAnyEMIMode())
        stream << ", const int* dead";

    stream << ") {\n";

    // --- Thread index ---
    stream << "    const int tlinear = (int)blockIdx.x * " << block_dim_x
           << " + (int)threadIdx.x;\n\n";

    // --- Barrier prologue ---
    if (is_barrier) {
        // Shared array A uniformly initialised — prevents barrier divergence
        stream << "    __shared__ unsigned int A[" << block_dim_x << "];\n";
        stream << "    A[threadIdx.x] = 1u;\n";
        stream << "    __syncthreads();\n\n";
        // Initial A_offset from a random permutation row (literal chosen at gen time)
        size_t rnd0 = rand_val_gen->getRandValue(
            static_cast<size_t>(0), barrier_d - 1);
        stream << "    unsigned int A_offset = perms["
               << rnd0 << " * " << block_dim_x << " + threadIdx.x];\n\n";
        // Set EmitCtx fields so StmtBlock::emit can use them for sync points
        ctx->setBarrierBlockDim(block_dim_x);
        ctx->setBarrierD(barrier_d);
    }

    // --- Atomic prologue ---
    if (is_atomic_red) {
        stream << "    __shared__ volatile unsigned int _r["
               << atomic_num_reductions << "];\n";
        stream << "    unsigned int _total = 0u;\n";
        stream << "    if (threadIdx.x == 0) {\n";
        stream << "        for (unsigned int _i = 0; _i < "
               << atomic_num_reductions << "; ++_i) _r[_i] = 0u;\n";
        stream << "    }\n";
        stream << "    __syncthreads();\n\n";
        ctx->setAtomicNumReductions(atomic_num_reductions);
    }
    if (is_atomic_sec) {
        stream << "    __shared__ volatile unsigned int _counters["
               << atomic_num_pairs << "];\n";
        stream << "    __shared__ volatile unsigned int _specials["
               << atomic_num_pairs << "];\n";
        stream << "    if (threadIdx.x == 0) {\n";
        stream << "        for (unsigned int _i = 0; _i < "
               << atomic_num_pairs << "; ++_i) {\n";
        stream << "            _counters[_i] = 0u; _specials[_i] = 0u;\n";
        stream << "        }\n";
        stream << "    }\n";
        stream << "    __syncthreads();\n\n";
        ctx->setAtomicNumSections(atomic_num_pairs);
    }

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

    // Optional __shared__ scratch buffer
    if (use_shared) {
        stream << "\n    // __shared__ scratch: race-free (each thread owns _shmem[threadIdx.x])\n";
        stream << "    __shared__ unsigned long long int _shmem[" << block_dim_x << "];\n";
    }

    stream << "\n    // Aggregate thread result into out[tlinear]\n";
    stream << "    unsigned long long int _t = 0ULL;\n";
    for (auto &var : ext_out_sym_tbl->getVars()) {
        if (!options.getAllowDeadData() && var->getIsDead())
            continue;
        stream << "    hip_hash(&_t, (unsigned long long int)"
               << var->getName(ctx) << ");\n";
    }

    // Keep the barrier shared array "live" by folding it into the hash
    if (is_barrier)
        stream << "    hip_hash(&_t, (unsigned long long int)"
                  "A[A_offset % " << block_dim_x << "]);\n";

    // --- Atomic epilogue ---
    if (is_atomic_red)
        stream << "    if (threadIdx.x == 0) "
                  "hip_hash(&_t, (unsigned long long int)_total);\n";

    if (is_atomic_sec) {
        stream << "    if (threadIdx.x == 0) {\n";
        for (size_t i = 0; i < atomic_num_pairs; ++i)
            stream << "        hip_hash(&_t, (unsigned long long int)_specials["
                   << i << "]);\n";
        stream << "    }\n";
    }

    if (use_shared) {
        stream << "    _shmem[threadIdx.x] = _t;\n";
        stream << "    __syncthreads();\n";
        // Read back own slot — same value as _t, but compiler cannot statically prove it
        stream << "    out[tlinear] = _shmem[threadIdx.x];\n";
    } else {
        stream << "    out[tlinear] = _t;\n";
    }
    stream << "}\n";
}

void ParallelProgramGenerator::emitDriver(std::shared_ptr<EmitCtx> ctx,
                                           std::ostream &stream) {
    Options &options = Options::getInstance();
    size_t total_threads = block_dim_x * grid_dim_x;
    bool is_barrier = options.hasHIPMode(HIPMode::BARRIER_BLOCK) ||
                      options.hasHIPMode(HIPMode::BARRIER_WARP);

    std::vector<std::shared_ptr<Array>> live_arrays;
    for (auto &arr : ext_inp_sym_tbl->getArrays()) {
        if (!options.getAllowDeadData() && arr->getIsDead()) continue;
        live_arrays.push_back(arr);
    }

    // Headers and hash function
    stream << "#include <stdio.h>\n";
    stream << "#include <hip/hip_runtime.h>\n";
    stream << "#include <cstdlib>\n";
    stream << "#include <cstring>\n";
    stream << "#include \"func.hip\"\n\n";

    stream << "#define HIP_CHECK(call) do { \\\n";
    stream << "    hipError_t err = call; \\\n";
    stream << "    if (err != hipSuccess) { \\\n";
    stream << "        printf(\"HIP error %d at %s:%d\\n\", err, __FILE__, __LINE__); \\\n";
    stream << "        exit(1); \\\n";
    stream << "    } \\\n";
    stream << "} while(0)\n\n";

    stream << "unsigned long long int seed = 0;\n";
    stream << "void hash(unsigned long long int *seed, "
              "unsigned long long int const v) {\n";
    stream << "    *seed ^= v + 0x9e3779b9 + ((*seed) << 6) + ((*seed) >> 2);\n";
    stream << "}\n\n";

    // Declare input variables at global scope (init() sets them)
    for (auto &var : ext_inp_sym_tbl->getVars()) {
        if (!options.getAllowDeadData() && var->getIsDead())
            continue;
        auto init_val = std::make_shared<ConstantExpr>(var->getInitValue());
        auto decl = std::make_shared<DeclStmt>(var, init_val);
        decl->emit(ctx, stream);
        stream << "\n";
    }
    // Declare input arrays at global scope
    for (auto &arr : ext_inp_sym_tbl->getArrays()) {
        if (!options.getAllowDeadData() && arr->getIsDead())
            continue;
        auto arr_type = std::static_pointer_cast<ArrayType>(arr->getType());
        stream << arr_type->getBaseType()->getName(ctx) << " "
               << arr->getName(ctx);
        for (auto dim : arr_type->getDimensions())
            stream << "[" << dim << "]";
        stream << ";\n";
    }
    stream << "\n";

    // init() — initialises input arrays
    stream << "void init() {\n";
    for (auto &arr : ext_inp_sym_tbl->getArrays()) {
        if (!options.getAllowDeadData() && arr->getIsDead())
            continue;
        auto arr_type = std::static_pointer_cast<ArrayType>(arr->getType());
        size_t idx = 0;
        std::string offset = "    ";
        for (auto dim : arr_type->getDimensions()) {
            stream << offset << "for (size_t i_" << idx << " = 0; i_"
                   << idx << " < " << dim << "; ++i_" << idx << ")\n";
            offset += "    ";
            ++idx;
        }
        stream << offset << arr->getName(ctx);
        for (size_t i = 0; i < idx; ++i)
            stream << "[i_" << i << "]";
        stream << " = ";
        auto init_val =
            std::make_shared<ConstantExpr>(arr->getInitValues(true));
        init_val->emit(ctx, stream);
        stream << ";\n";
    }
    stream << "}\n\n";

    // main()
    stream << "int main(int argc, char *argv[]) {\n";
    stream << "    init();\n\n";

    // Permutation arrays for barrier mode
    if (is_barrier) {
        size_t perm_size = barrier_d * block_dim_x;
        stream << "    // Permutation arrays for barrier mode (flat [d * Wlinear])\n";
        stream << "    unsigned int host_perms[" << perm_size << "] = {";
        for (size_t i = 0; i < barrier_d; ++i) {
            for (size_t j = 0; j < block_dim_x; ++j) {
                if (i > 0 || j > 0) stream << ", ";
                stream << permutations[i][j] << "u";
            }
        }
        stream << "};\n";
        stream << "    unsigned int* d_perms;\n";
        stream << "    HIP_CHECK(hipMalloc(&d_perms, " << perm_size
               << " * sizeof(unsigned int)));\n";
        stream << "    HIP_CHECK(hipMemcpy(d_perms, host_perms, "
               << perm_size << " * sizeof(unsigned int), "
               << "hipMemcpyHostToDevice));\n\n";
    }

    // Per-thread output array on device
    stream << "    // Per-thread output array\n";
    stream << "    unsigned long long int* d_out;\n";
    stream << "    HIP_CHECK(hipMalloc(&d_out, " << total_threads
           << " * sizeof(unsigned long long int)));\n\n";

    // --- Pack input arrays into contiguous buffer ---
    if (!live_arrays.empty()) {
        stream << "    // Contiguous array buffer\n";
        stream << "    size_t _arr_total = 0;\n";
        for (auto &arr : live_arrays) {
            auto arr_type = std::static_pointer_cast<ArrayType>(arr->getType());
            size_t total_elems = 1;
            for (auto d : arr_type->getDimensions()) total_elems *= d;
            std::string base_type = arr_type->getBaseType()->getName(ctx);
            std::string arr_name = arr->getName(ctx);
            stream << "    _arr_total = (_arr_total + sizeof(" << base_type
                   << ") - 1) & ~(sizeof(" << base_type << ") - 1);\n";
            stream << "    const size_t _off_" << arr_name << " = _arr_total;\n";
            stream << "    _arr_total += " << total_elems << " * sizeof("
                   << base_type << ");\n";
        }

        stream << "\n    char* h_arr_buf = (char*)malloc(_arr_total);\n";
        for (auto &arr : live_arrays) {
            auto arr_type = std::static_pointer_cast<ArrayType>(arr->getType());
            size_t total_elems = 1;
            for (auto d : arr_type->getDimensions()) total_elems *= d;
            std::string base_type = arr_type->getBaseType()->getName(ctx);
            std::string arr_name = arr->getName(ctx);
            stream << "    memcpy(h_arr_buf + _off_" << arr_name << ", "
                   << arr_name << ", " << total_elems << " * sizeof("
                   << base_type << "));\n";
        }

        stream << "\n    char* d_arr_buf;\n";
        stream << "    HIP_CHECK(hipMalloc(&d_arr_buf, _arr_total));\n";
        stream << "    HIP_CHECK(hipMemcpy(d_arr_buf, h_arr_buf, _arr_total, hipMemcpyHostToDevice));\n\n";

        for (auto &arr : live_arrays) {
            auto arr_type = std::static_pointer_cast<ArrayType>(arr->getType());
            std::string base_type = arr_type->getBaseType()->getName(ctx);
            std::string arr_name = arr->getName(ctx);
            stream << "    " << base_type << "* d_" << arr_name
                   << " = (" << base_type << "*)(d_arr_buf + _off_"
                   << arr_name << ");\n";
        }
        stream << "\n";
    }

    // EMI dead[] if needed
    if (options.hasAnyEMIMode()) {
        stream << "    int host_dead[" << EMI_DEAD_SIZE << "];\n";
        stream << "    for (int _j = 0; _j < " << EMI_DEAD_SIZE
               << "; _j++) host_dead[_j] = _j;\n";
        stream << "    int* d_dead;\n";
        stream << "    HIP_CHECK(hipMalloc(&d_dead, " << EMI_DEAD_SIZE
               << " * sizeof(int)));\n";
        stream << "    HIP_CHECK(hipMemcpy(d_dead, host_dead, " << EMI_DEAD_SIZE
               << " * sizeof(int), hipMemcpyHostToDevice));\n";
    }
    stream << "\n";

    // Kernel launch with embedded dimension literals
    stream << "    // Launch with embedded literals — compiler can specialise\n";
    stream << "    test_kernel<<<" << grid_dim_x << ", " << block_dim_x << ">>>(";
    bool emit_any = false;
    for (auto &var : ext_inp_sym_tbl->getVars()) {
        if (!options.getAllowDeadData() && var->getIsDead())
            continue;
        stream << (emit_any ? ", " : "") << var->getName(ctx);
        emit_any = true;
    }
    for (auto &arr : ext_inp_sym_tbl->getArrays()) {
        if (!options.getAllowDeadData() && arr->getIsDead())
            continue;
        stream << (emit_any ? ", " : "") << "d_" << arr->getName(ctx);
        emit_any = true;
    }
    stream << (emit_any ? ", " : "") << "d_out";
    if (is_barrier)
        stream << ", d_perms";
    if (options.hasAnyEMIMode())
        stream << ", d_dead";
    stream << ");\n";
    stream << "    HIP_CHECK(hipDeviceSynchronize());\n\n";

    // Copy out[] back and hash in index order
    stream << "    unsigned long long int host_out[" << total_threads << "];\n";
    stream << "    HIP_CHECK(hipMemcpy(host_out, d_out, " << total_threads
           << " * sizeof(unsigned long long int), hipMemcpyDeviceToHost));\n";
    stream << "    for (size_t _i = 0; _i < " << total_threads
           << "; ++_i) hash(&seed, host_out[_i]);\n\n";

    // Cleanup
    stream << "    HIP_CHECK(hipFree(d_out));\n";
    if (!live_arrays.empty()) {
        stream << "    HIP_CHECK(hipFree(d_arr_buf));\n";
        stream << "    free(h_arr_buf);\n";
    }
    if (options.hasAnyEMIMode())
        stream << "    HIP_CHECK(hipFree(d_dead));\n";
    if (is_barrier)
        stream << "    HIP_CHECK(hipFree(d_perms));\n";
    stream << "\n    printf(\"%llu\\n\", seed);\n";
    stream << "    return 0;\n";
    stream << "}\n";
}

void ParallelProgramGenerator::emit() {
    Options &options = Options::getInstance();
    auto emit_ctx = std::make_shared<EmitCtx>();

    std::string out_dir = options.getOutDir() + "/";
    std::ofstream out_file;
    auto open_file = [&out_file, &out_dir](const std::string &name) {
        out_file.open(out_dir + name);
        if (!out_file)
            ERROR(std::string("Can't open file ") + name);
    };

    // init.h — extern declarations for input vars and arrays. The kernel
    // translation unit pulls these in via #include; the driver provides the
    // real definitions. Output vars are thread-local in the kernel, so they
    // are intentionally NOT declared here.
    open_file("init.h");
    for (auto &var : ext_inp_sym_tbl->getVars()) {
        if (!options.getAllowDeadData() && var->getIsDead())
            continue;
        out_file << "extern " << var->getType()->getName(emit_ctx)
                 << " " << var->getName(emit_ctx) << ";\n";
    }
    for (auto &arr : ext_inp_sym_tbl->getArrays()) {
        if (!options.getAllowDeadData() && arr->getIsDead())
            continue;
        auto arr_type = std::static_pointer_cast<ArrayType>(arr->getType());
        out_file << "extern " << arr_type->getBaseType()->getName(emit_ctx)
                 << " " << arr->getName(emit_ctx);
        for (auto dim : arr_type->getDimensions())
            out_file << "[" << dim << "]";
        out_file << ";\n";
    }
    out_file.close();

    // func.hip — kernel
    open_file("func.hip");
    out_file << "/*\n";
    options.dump(out_file);
    out_file << "*/\n";
    emitKernel(emit_ctx, out_file);
    out_file.close();

    // driver.hip — host harness
    open_file("driver.hip");
    emitDriver(emit_ctx, out_file);
    out_file.close();
}

void ParallelProgramGenerator::emitSemaphoreKernel(
    std::shared_ptr<EmitCtx> ctx, std::ostream &stream) {
    Options &options = Options::getInstance();

    stream << "#include \"init.h\"\n";
    stream << "#include <hip/hip_runtime.h>\n";
    stream << "#include <algorithm>\n\n";

    // __device__ hash (same as other parallel kernels)
    stream << "__device__ __forceinline__ void hip_hash("
              "unsigned long long int* seed, unsigned long long int v) {\n";
    stream << "    *seed ^= v + 0x9e3779b9ULL + ((*seed) << 6) + ((*seed) >> 2);\n";
    stream << "}\n\n";

    // Kernel declaration — always 2 threads, 1 block
    stream << "__global__ void test_kernel(";
    bool emit_any = false;
    for (auto &var : ext_inp_sym_tbl->getVars()) {
        if (!options.getAllowDeadData() && var->getIsDead()) continue;
        stream << (emit_any ? ", " : "");
        stream << var->getType()->getName(ctx) << " " << var->getName(ctx);
        emit_any = true;
    }
    for (auto &arr : ext_inp_sym_tbl->getArrays()) {
        if (!options.getAllowDeadData() && arr->getIsDead()) continue;
        auto arr_type = std::static_pointer_cast<ArrayType>(arr->getType());
        stream << (emit_any ? ", " : "");
        // d_ prefix matches SubscriptExpr::emit HIP path
        stream << "const " << arr_type->getBaseType()->getName(ctx)
               << "* __restrict__ d_" << arr->getName(ctx);
        emit_any = true;
    }
    stream << (emit_any ? ", " : "");
    stream << "unsigned long long int* __restrict__ out";
    if (options.hasAnyEMIMode())
        stream << ", const int* dead";
    stream << ") {\n";

    // Thread-local output vars (NOT in hip_output_vars — emit as plain names)
    for (auto &var : ext_out_sym_tbl->getVars()) {
        if (!options.getAllowDeadData() && var->getIsDead()) continue;
        auto init_val = std::make_shared<ConstantExpr>(var->getInitValue());
        auto decl = std::make_shared<DeclStmt>(var, init_val);
        decl->emit(ctx, stream, "    ");
        stream << "\n";
    }
    stream << "\n";

    // Semaphore flag: volatile prevents compiler from caching reads in registers
    stream << "    __shared__ volatile unsigned int _flag;\n";
    stream << "    if (threadIdx.x == 0) _flag = 0u;\n";
    stream << "    __syncthreads();\n\n";

    // Enable HIP kernel emit mode — set ONCE for both body emits
    ctx->setHIPKernel(true);
    ctx->setGenPolicy(std::make_shared<GenPolicy>());

    // Thread 0: run body, signal thread 1, wait for acknowledgement
    stream << "    if (threadIdx.x == 0) {\n";
    new_test->emit(ctx, stream, "        ");
    stream << "        atomicExch((unsigned int*)&_flag, 1u);\n";
    stream << "        while (atomicAdd((unsigned int*)&_flag, 0u) != 0u) {}\n";
    stream << "    } else {\n";
    // Thread 1: wait for signal, run body, acknowledge
    stream << "        while (atomicAdd((unsigned int*)&_flag, 0u) == 0u) {}\n";
    new_test->emit(ctx, stream, "        ");
    stream << "        atomicExch((unsigned int*)&_flag, 0u);\n";
    stream << "    }\n";
    stream << "    __syncthreads();\n\n";

    ctx->setHIPKernel(false);

    // Hash output vars into per-thread slot (out[0] for thread 0, out[1] for thread 1)
    stream << "    unsigned long long int _t = 0ULL;\n";
    for (auto &var : ext_out_sym_tbl->getVars()) {
        if (!options.getAllowDeadData() && var->getIsDead()) continue;
        stream << "    hip_hash(&_t, (unsigned long long int)"
               << var->getName(ctx) << ");\n";
    }
    stream << "    out[threadIdx.x] = _t;\n";
    stream << "}\n";
}
