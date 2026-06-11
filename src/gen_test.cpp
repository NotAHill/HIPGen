/*
Copyright (c) 2020, Intel Corporation
Copyright (c) 2020, University of Utah

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

     http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
*/

//////////////////////////////////////////////////////////////////////////////

#include "context.h"
#include "options.h"
#include "parallel_program.h"
#include "program.h"
#include "statistics.h"
#include "stmt.h"
#include "utils.h"

#include <cassert>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <string>
#include <sys/stat.h>
#include <sys/types.h>

using namespace yarpgen;

static std::string readFile(const std::string &path) {
    std::ifstream f(path);
    return std::string((std::istreambuf_iterator<char>(f)),
                        std::istreambuf_iterator<char>());
}

void test_simple_sync_emits_barriers() {
    yarpgen::Statistics::getInstance().reset();
    yarpgen::OptionParser::initOptions();
    mkdir("/tmp/sync_test", 0755);
    // Use = syntax since yarpgen uses --option=value style
    const char *args[] = {"yarpgen", "--std=hip", "--mode=simple-sync",
                          "--seed=1", "--out-dir=/tmp/sync_test"};
    yarpgen::OptionParser::parse(5, const_cast<char**>(args));
    yarpgen::rand_val_gen =
        std::make_shared<yarpgen::RandValGen>(yarpgen::Options::getInstance().getSeed());
    yarpgen::ProgramGenerator gen;
    gen.emit();
    std::string content = readFile("/tmp/sync_test/func.hip");
    if (content.find("__syncthreads()") == std::string::npos &&
        content.find("__syncwarp()") == std::string::npos) {
        std::cerr << "FAIL: test_simple_sync_emits_barriers: "
                  << "no __syncthreads() or __syncwarp() found in func.hip\n";
        std::exit(1);
    }
}

void test_emi_dead_inserts_real_blocks() {
    yarpgen::Statistics::getInstance().reset();
    yarpgen::OptionParser::initOptions();
    // Ensure the output directory exists — yarpgen does not create it.
    mkdir("/tmp/emi_dead_test", 0755);
    const char *args[] = {"yarpgen", "--std=hip", "--mode=emi-dead",
                          "--seed=7", "--out-dir=/tmp/emi_dead_test"};
    yarpgen::OptionParser::parse(5, const_cast<char**>(args));
    // Re-seed the global RNG using the parsed --seed value, mirroring main().
    yarpgen::rand_val_gen =
        std::make_shared<yarpgen::RandValGen>(yarpgen::Options::getInstance().getSeed());
    yarpgen::ProgramGenerator gen;
    gen.emit();
    std::string content = readFile("/tmp/emi_dead_test/func.hip");
    if (content.find("if (dead[") == std::string::npos) {
        std::cerr << "FAIL: test_emi_dead_inserts_real_blocks - no dead block found\n";
        std::exit(1);
    }
    std::cerr << "PASS: test_emi_dead_inserts_real_blocks\n";
}

void test_emi_live_mutates_expressions() {
    yarpgen::Statistics::getInstance().reset();
    yarpgen::OptionParser::initOptions();
    mkdir("/tmp/emi_live_test", 0755);
    const char *args[] = {"yarpgen", "--std=hip", "--mode=emi-live",
                          "--seed=123", "--out-dir=/tmp/emi_live_test"};
    yarpgen::OptionParser::parse(5, const_cast<char**>(args));
    yarpgen::rand_val_gen =
        std::make_shared<yarpgen::RandValGen>(yarpgen::Options::getInstance().getSeed());
    yarpgen::ProgramGenerator gen;
    gen.emit();
    std::string content = readFile("/tmp/emi_live_test/func.hip");
    bool has_mutation = content.find("+ 0)") != std::string::npos ||
                        content.find("| 0)") != std::string::npos ||
                        content.find("^ 0)") != std::string::npos;
    if (!has_mutation) {
        std::cerr << "FAIL: test_emi_live_mutates_expressions - no identity mutations found\n";
        std::exit(1);
    }
    std::cerr << "PASS: test_emi_live_mutates_expressions\n";
}

void test_basic_mode_generates_parallel_kernel() {
    yarpgen::Statistics::getInstance().reset();
    yarpgen::OptionParser::initOptions();
    mkdir("/tmp/basic_kernel_test", 0755);
    const char *args[] = {"yarpgen", "--std=hip", "--mode=basic",
                          "--seed=1", "--out-dir=/tmp/basic_kernel_test"};
    yarpgen::OptionParser::parse(5, const_cast<char**>(args));
    // Re-seed the global RNG using the parsed --seed value, mirroring main().
    yarpgen::rand_val_gen =
        std::make_shared<yarpgen::RandValGen>(yarpgen::Options::getInstance().getSeed());
    // Call directly (dispatch wired in Task 7)
    yarpgen::ParallelProgramGenerator gen;
    gen.emit();
    std::string func = readFile("/tmp/basic_kernel_test/func.hip");
    if (func.find("__global__") == std::string::npos) {
        std::cerr << "FAIL: no __global__ in func.hip\n"; std::exit(1);
    }
    if (func.find("tlinear") == std::string::npos) {
        std::cerr << "FAIL: no tlinear in func.hip\n"; std::exit(1);
    }
    if (func.find("out[tlinear]") == std::string::npos) {
        std::cerr << "FAIL: no out[tlinear] in func.hip\n"; std::exit(1);
    }
    if (func.find("hip_hash") == std::string::npos) {
        std::cerr << "FAIL: no hip_hash in func.hip\n"; std::exit(1);
    }
    std::cerr << "PASS: test_basic_mode_generates_parallel_kernel\n";
}

void test_basic_mode_shared_scratch_appears() {
    // 15% probability per kernel — try 30 seeds to get at least one
    bool found = false;
    for (int seed = 1; seed <= 30 && !found; ++seed) {
        yarpgen::Statistics::getInstance().reset();
        yarpgen::OptionParser::initOptions();
        std::string out_dir = "/tmp/shared_test_" + std::to_string(seed);
        std::string arg_seed = "--seed=" + std::to_string(seed);
        std::string arg_out  = "--out-dir=" + out_dir;
        const char *args[] = {"yarpgen", "--std=hip", "--mode=basic",
                               arg_seed.c_str(), arg_out.c_str()};
        yarpgen::OptionParser::parse(5, const_cast<char**>(args));
        yarpgen::rand_val_gen = std::make_shared<yarpgen::RandValGen>(seed);
        // mkdir for output dir
        std::string mkdir_cmd = "mkdir -p " + out_dir;
        (void)system(mkdir_cmd.c_str());
        yarpgen::ParallelProgramGenerator gen;
        gen.emit();
        std::string func = readFile(out_dir + "/func.hip");
        if (func.find("__shared__") != std::string::npos)
            found = true;
    }
    if (!found) {
        std::cerr << "FAIL: test_basic_mode_shared_scratch_appears - "
                     "no __shared__ in 30 seeds\n";
        std::exit(1);
    }
    std::cerr << "PASS: test_basic_mode_shared_scratch_appears\n";
}

void test_basic_mode_driver_hashes_all_threads() {
    yarpgen::Statistics::getInstance().reset();
    yarpgen::OptionParser::initOptions();
    mkdir("/tmp/basic_driver_test", 0755);
    const char *args[] = {"yarpgen", "--std=hip", "--mode=basic",
                          "--seed=2", "--out-dir=/tmp/basic_driver_test"};
    yarpgen::OptionParser::parse(5, const_cast<char**>(args));
    yarpgen::rand_val_gen = std::make_shared<yarpgen::RandValGen>(2);
    yarpgen::ParallelProgramGenerator gen;
    gen.emit();
    std::string driver = readFile("/tmp/basic_driver_test/driver.hip");
    if (driver.find("host_out") == std::string::npos) {
        std::cerr << "FAIL: test_basic_mode_driver_hashes_all_threads - no host_out\n";
        std::exit(1);
    }
    if (driver.find("test_kernel<<<") == std::string::npos) {
        std::cerr << "FAIL: test_basic_mode_driver_hashes_all_threads - no kernel launch\n";
        std::exit(1);
    }
    if (driver.find("hash(&seed, host_out") == std::string::npos) {
        std::cerr << "FAIL: test_basic_mode_driver_hashes_all_threads - no hash loop\n";
        std::exit(1);
    }
    std::cerr << "PASS: test_basic_mode_driver_hashes_all_threads\n";
}

void test_barrier_block_kernel_structure() {
    yarpgen::Statistics::getInstance().reset();
    yarpgen::OptionParser::initOptions();
    const char *args[] = {"yarpgen", "--std=hip", "--mode=barrier-block",
                          "--seed=1", "--out-dir=/tmp/barrier_block_test"};
    yarpgen::OptionParser::parse(5, const_cast<char**>(args));
    yarpgen::rand_val_gen = std::make_shared<yarpgen::RandValGen>(1);
    (void)system("mkdir -p /tmp/barrier_block_test");
    yarpgen::ParallelProgramGenerator gen;
    gen.emit();
    std::string func = readFile("/tmp/barrier_block_test/func.hip");
    if (func.find("__shared__ unsigned int A[") == std::string::npos) {
        std::cerr << "FAIL: barrier-block kernel missing shared A array\n"; std::exit(1);
    }
    if (func.find("A_offset") == std::string::npos) {
        std::cerr << "FAIL: barrier-block kernel missing A_offset\n"; std::exit(1);
    }
    if (func.find("const unsigned int* __restrict__ perms") == std::string::npos) {
        std::cerr << "FAIL: barrier-block kernel missing perms parameter\n"; std::exit(1);
    }
    std::cerr << "PASS: test_barrier_block_kernel_structure\n";
}

void test_barrier_block_driver_has_perms() {
    yarpgen::Statistics::getInstance().reset();
    yarpgen::OptionParser::initOptions();
    const char *args[] = {"yarpgen", "--std=hip", "--mode=barrier-block",
                          "--seed=2", "--out-dir=/tmp/barrier_driver_test"};
    yarpgen::OptionParser::parse(5, const_cast<char**>(args));
    yarpgen::rand_val_gen = std::make_shared<yarpgen::RandValGen>(2);
    (void)system("mkdir -p /tmp/barrier_driver_test");
    yarpgen::ParallelProgramGenerator gen;
    gen.emit();
    std::string driver = readFile("/tmp/barrier_driver_test/driver.hip");
    if (driver.find("host_perms") == std::string::npos) {
        std::cerr << "FAIL: barrier driver missing host_perms\n"; std::exit(1);
    }
    if (driver.find("d_perms") == std::string::npos) {
        std::cerr << "FAIL: barrier driver missing d_perms\n"; std::exit(1);
    }
    if (driver.find(", d_perms") == std::string::npos) {
        std::cerr << "FAIL: barrier driver missing d_perms in kernel call\n"; std::exit(1);
    }
    std::cerr << "PASS: test_barrier_block_driver_has_perms\n";
}

void test_barrier_block_emits_sync_points() {
    bool found = false;
    for (int seed = 1; seed <= 20 && !found; ++seed) {
        yarpgen::Statistics::getInstance().reset();
        yarpgen::OptionParser::initOptions();
        std::string out_dir = "/tmp/barrier_sync_" + std::to_string(seed);
        std::string arg_seed = "--seed=" + std::to_string(seed);
        std::string arg_out  = "--out-dir=" + out_dir;
        const char *args[] = {"yarpgen", "--std=hip", "--mode=barrier-block",
                               arg_seed.c_str(), arg_out.c_str()};
        yarpgen::OptionParser::parse(5, const_cast<char**>(args));
        yarpgen::rand_val_gen = std::make_shared<yarpgen::RandValGen>(seed);
        std::string mkdir_cmd = "mkdir -p " + out_dir;
        (void)system(mkdir_cmd.c_str());
        yarpgen::ParallelProgramGenerator gen;
        gen.emit();
        std::string func = readFile(out_dir + "/func.hip");
        if (func.find("__syncthreads()") != std::string::npos &&
            func.find("A_offset = perms[") != std::string::npos)
            found = true;
    }
    if (!found) {
        std::cerr << "FAIL: test_barrier_block_emits_sync_points - "
                     "no sync point found in 20 seeds\n";
        std::exit(1);
    }
    std::cerr << "PASS: test_barrier_block_emits_sync_points\n";
}

void test_barrier_warp_emits_syncwarp() {
    bool found = false;
    for (int seed = 1; seed <= 20 && !found; ++seed) {
        yarpgen::Statistics::getInstance().reset();
        yarpgen::OptionParser::initOptions();
        std::string out_dir = "/tmp/barrier_warp_" + std::to_string(seed);
        std::string arg_seed = "--seed=" + std::to_string(seed);
        std::string arg_out  = "--out-dir=" + out_dir;
        const char *args[] = {"yarpgen", "--std=hip", "--mode=barrier-warp",
                               arg_seed.c_str(), arg_out.c_str()};
        yarpgen::OptionParser::parse(5, const_cast<char**>(args));
        yarpgen::rand_val_gen = std::make_shared<yarpgen::RandValGen>(seed);
        std::string mkdir_cmd = "mkdir -p " + out_dir;
        (void)system(mkdir_cmd.c_str());
        yarpgen::ParallelProgramGenerator gen;
        gen.emit();
        std::string func = readFile(out_dir + "/func.hip");
        if (func.find("__syncwarp()") != std::string::npos &&
            func.find("A_offset = perms[") != std::string::npos)
            found = true;
    }
    if (!found) {
        std::cerr << "FAIL: test_barrier_warp_emits_syncwarp\n"; std::exit(1);
    }
    std::cerr << "PASS: test_barrier_warp_emits_syncwarp\n";
}

void test_atomic_reduction_emits_constructs() {
    bool found = false;
    for (int seed = 1; seed <= 20 && !found; ++seed) {
        yarpgen::Statistics::getInstance().reset();
        yarpgen::OptionParser::initOptions();
        std::string out_dir = "/tmp/atomic_red_emit_" + std::to_string(seed);
        std::string arg_seed = "--seed=" + std::to_string(seed);
        std::string arg_out  = "--out-dir=" + out_dir;
        const char *args[] = {"yarpgen", "--std=hip", "--mode=atomic-reduction",
                               arg_seed.c_str(), arg_out.c_str()};
        yarpgen::OptionParser::parse(5, const_cast<char**>(args));
        yarpgen::rand_val_gen = std::make_shared<yarpgen::RandValGen>(seed);
        (void)system(("mkdir -p " + out_dir).c_str());
        yarpgen::ParallelProgramGenerator gen;
        gen.emit();
        std::string func = readFile(out_dir + "/func.hip");
        if (func.find("atomicAdd((unsigned int*)&_r[") != std::string::npos ||
            func.find("atomicMin((unsigned int*)&_r[") != std::string::npos ||
            func.find("atomicMax((unsigned int*)&_r[") != std::string::npos)
            found = true;
    }
    if (!found) {
        std::cerr << "FAIL: test_atomic_reduction_emits_constructs\n"; std::exit(1);
    }
    std::cerr << "PASS: test_atomic_reduction_emits_constructs\n";
}

void test_atomic_section_emits_constructs() {
    bool found = false;
    for (int seed = 1; seed <= 20 && !found; ++seed) {
        yarpgen::Statistics::getInstance().reset();
        yarpgen::OptionParser::initOptions();
        std::string out_dir = "/tmp/atomic_sec_emit_" + std::to_string(seed);
        std::string arg_seed = "--seed=" + std::to_string(seed);
        std::string arg_out  = "--out-dir=" + out_dir;
        const char *args[] = {"yarpgen", "--std=hip", "--mode=atomic-section",
                               arg_seed.c_str(), arg_out.c_str()};
        yarpgen::OptionParser::parse(5, const_cast<char**>(args));
        yarpgen::rand_val_gen = std::make_shared<yarpgen::RandValGen>(seed);
        (void)system(("mkdir -p " + out_dir).c_str());
        yarpgen::ParallelProgramGenerator gen;
        gen.emit();
        std::string func = readFile(out_dir + "/func.hip");
        if (func.find("atomicAdd((unsigned int*)&_counters[") != std::string::npos)
            found = true;
    }
    if (!found) {
        std::cerr << "FAIL: test_atomic_section_emits_constructs\n"; std::exit(1);
    }
    std::cerr << "PASS: test_atomic_section_emits_constructs\n";
}

void test_atomic_reduction_kernel_structure() {
    yarpgen::Statistics::getInstance().reset();
    yarpgen::OptionParser::initOptions();
    const char *args[] = {"yarpgen", "--std=hip", "--mode=atomic-reduction",
                          "--seed=1", "--out-dir=/tmp/atomic_red_test"};
    yarpgen::OptionParser::parse(5, const_cast<char**>(args));
    yarpgen::rand_val_gen = std::make_shared<yarpgen::RandValGen>(1);
    (void)system("mkdir -p /tmp/atomic_red_test");
    yarpgen::ParallelProgramGenerator gen;
    gen.emit();
    std::string func = readFile("/tmp/atomic_red_test/func.hip");
    if (func.find("__shared__ volatile unsigned int _r[") == std::string::npos) {
        std::cerr << "FAIL: atomic-reduction kernel missing _r array\n"; std::exit(1);
    }
    if (func.find("_total") == std::string::npos) {
        std::cerr << "FAIL: atomic-reduction kernel missing _total\n"; std::exit(1);
    }
    std::cerr << "PASS: test_atomic_reduction_kernel_structure\n";
}

void test_atomic_section_kernel_structure() {
    yarpgen::Statistics::getInstance().reset();
    yarpgen::OptionParser::initOptions();
    const char *args[] = {"yarpgen", "--std=hip", "--mode=atomic-section",
                          "--seed=1", "--out-dir=/tmp/atomic_sec_test"};
    yarpgen::OptionParser::parse(5, const_cast<char**>(args));
    yarpgen::rand_val_gen = std::make_shared<yarpgen::RandValGen>(1);
    (void)system("mkdir -p /tmp/atomic_sec_test");
    yarpgen::ParallelProgramGenerator gen;
    gen.emit();
    std::string func = readFile("/tmp/atomic_sec_test/func.hip");
    if (func.find("__shared__ volatile unsigned int _counters[") == std::string::npos) {
        std::cerr << "FAIL: atomic-section kernel missing _counters\n"; std::exit(1);
    }
    if (func.find("_specials") == std::string::npos) {
        std::cerr << "FAIL: atomic-section kernel missing _specials\n"; std::exit(1);
    }
    std::cerr << "PASS: test_atomic_section_kernel_structure\n";
}

void test_semaphore_kernel_structure() {
    yarpgen::Statistics::getInstance().reset();
    yarpgen::OptionParser::initOptions();
    const char *args[] = {"yarpgen", "--std=hip", "--mode=semaphore",
                          "--seed=1", "--out-dir=/tmp/semaphore_test"};
    yarpgen::OptionParser::parse(5, const_cast<char**>(args));
    yarpgen::rand_val_gen = std::make_shared<yarpgen::RandValGen>(1);
    (void)system("mkdir -p /tmp/semaphore_test");
    yarpgen::ParallelProgramGenerator gen;
    gen.emit();
    std::string func = readFile("/tmp/semaphore_test/func.hip");
    if (func.find("_flag") == std::string::npos) {
        std::cerr << "FAIL: semaphore kernel missing _flag\n"; std::exit(1);
    }
    if (func.find("atomicExch") == std::string::npos) {
        std::cerr << "FAIL: semaphore kernel missing atomicExch\n"; std::exit(1);
    }
    if (func.find("threadIdx.x == 0") == std::string::npos) {
        std::cerr << "FAIL: semaphore kernel missing threadIdx.x == 0 branch\n"; std::exit(1);
    }
    std::string driver = readFile("/tmp/semaphore_test/driver.hip");
    if (driver.find("test_kernel<<<1, 2>>>") == std::string::npos) {
        std::cerr << "FAIL: semaphore driver not using <<<1, 2>>>\n"; std::exit(1);
    }
    std::cerr << "PASS: test_semaphore_kernel_structure\n";
}

int main() {
    rand_val_gen = std::make_shared<RandValGen>(0);

    auto gen_ctx = std::make_shared<GenCtx>();
    auto scope_stmt = ScopeStmt::generateStructure(gen_ctx);
    auto emit_ctx = std::make_shared<EmitCtx>();
    scope_stmt->emit(emit_ctx, std::cout);
    std::cout << std::endl;

    // Run the EMI-dead test first — yarpgen's Statistics singleton accumulates
    // stmt_num across invocations within the same process. The first emit()
    // exhausts the stmt budget; subsequent emits produce minimal programs that
    // cannot exercise statement-injection logic reliably.
    test_emi_dead_inserts_real_blocks();
    std::cout << "test_emi_dead_inserts_real_blocks PASSED" << std::endl;

    test_simple_sync_emits_barriers();
    std::cout << "test_simple_sync_emits_barriers PASSED" << std::endl;

    test_emi_live_mutates_expressions();
    std::cout << "test_emi_live_mutates_expressions PASSED" << std::endl;

    test_basic_mode_generates_parallel_kernel();
    std::cout << "test_basic_mode_generates_parallel_kernel PASSED" << std::endl;

    test_basic_mode_driver_hashes_all_threads();
    std::cout << "test_basic_mode_driver_hashes_all_threads PASSED" << std::endl;

    test_basic_mode_shared_scratch_appears();
    std::cout << "test_basic_mode_shared_scratch_appears PASSED" << std::endl;

    test_barrier_block_kernel_structure();
    std::cout << "test_barrier_block_kernel_structure PASSED" << std::endl;

    test_barrier_block_driver_has_perms();
    std::cout << "test_barrier_block_driver_has_perms PASSED" << std::endl;

    test_barrier_block_emits_sync_points();
    std::cout << "test_barrier_block_emits_sync_points PASSED" << std::endl;

    test_barrier_warp_emits_syncwarp();
    std::cout << "test_barrier_warp_emits_syncwarp PASSED" << std::endl;

    test_atomic_reduction_kernel_structure();
    std::cout << "test_atomic_reduction_kernel_structure PASSED" << std::endl;

    test_atomic_section_kernel_structure();
    std::cout << "test_atomic_section_kernel_structure PASSED" << std::endl;

    test_atomic_reduction_emits_constructs();
    std::cout << "test_atomic_reduction_emits_constructs PASSED" << std::endl;

    test_atomic_section_emits_constructs();
    std::cout << "test_atomic_section_emits_constructs PASSED" << std::endl;

    test_semaphore_kernel_structure();
    std::cout << "test_semaphore_kernel_structure PASSED" << std::endl;
    return 0;
}
