#!/usr/bin/env python3
"""Convert a HIP program to a host-only C++ program for UBSan checking.

Usage: hip_to_host.py <input.hip> <output.cpp>
       hip_to_host.py <test_dir> <output.cpp>  (merges func.hip + driver.hip + init.h)
"""
import sys, os, re

def merge_files(test_dir):
    func = open(os.path.join(test_dir, "func.hip")).read()
    driver = open(os.path.join(test_dir, "driver.hip")).read()
    func = re.sub(r'#include\s+"init\.h"', '', func)
    driver = re.sub(r'#include\s+"func\.hip"', '', driver)
    driver = re.sub(r'#include\s+"init\.h"', '', driver)
    return func + "\n" + driver

def convert(src):
    # Remove HIP includes
    src = re.sub(r'#include\s*<hip/hip_runtime\.h>', '', src)
    src = re.sub(r'#include\s*<hip_runtime\.h>', '', src)

    # Remove HIP_CHECK macro definition (multi-line)
    src = re.sub(r'#define\s+HIP_CHECK\s*\(.*?\)\s*\\.*?while\s*\(\s*0\s*\)', '', src, flags=re.DOTALL)

    # Remove HIP_CHECK(...) calls
    src = re.sub(r'\s*HIP_CHECK\s*\([^)]*\)\s*;', '', src)

    # Remove kernel qualifiers
    src = re.sub(r'__global__\s*', '', src)
    src = re.sub(r'__device__\s*', '', src)
    src = re.sub(r'__host__\s*', '', src)
    src = re.sub(r'__shared__\s*', '', src)

    # Replace kernel launch syntax: test_kernel<<<...>>>(args) -> test_kernel(args)
    src = re.sub(r'(\w+)\s*<<<[^>]*>>>\s*\(', r'\1(', src)

    # Remove hipMalloc/hipMemcpy/hipFree/hipDeviceSynchronize lines
    src = re.sub(r'[^\n]*hipMalloc[^\n]*\n', '', src)
    src = re.sub(r'[^\n]*hipMemcpy[^\n]*\n', '', src)
    src = re.sub(r'[^\n]*hipFree[^\n]*\n', '', src)
    src = re.sub(r'[^\n]*hipDeviceSynchronize[^\n]*\n', '', src)
    src = re.sub(r'[^\n]*hipError_t[^\n]*\n', '', src)

    # Remove d_scalars / h_scalars / ScalarData pointer management lines
    src = re.sub(r'[^\n]*ScalarData\s*\*\s*d_scalars[^\n]*\n', '', src)
    src = re.sub(r'[^\n]*ScalarData\s+h_scalars[^\n]*\n', '', src)
    src = re.sub(r'[^\n]*h_scalars\.\w+\s*=[^\n]*\n', '', src)
    src = re.sub(r'[^\n]*=\s*h_scalars\.\w+[^\n]*\n', '', src)

    # Replace d_scalars-> with direct variable access (already declared as globals)
    src = re.sub(r'\(d_scalars->', '(', src)
    src = re.sub(r'd_scalars->', '', src)

    # Remove num_threads lines
    src = re.sub(r'[^\n]*num_threads[^\n]*\n', '', src)

    # Replace GPU thread builtins with single-thread values
    src = re.sub(r'threadIdx\.x', '0', src)
    src = re.sub(r'threadIdx\.y', '0', src)
    src = re.sub(r'threadIdx\.z', '0', src)
    src = re.sub(r'blockIdx\.x', '0', src)
    src = re.sub(r'blockIdx\.y', '0', src)
    src = re.sub(r'blockIdx\.z', '0', src)
    src = re.sub(r'blockDim\.x', '1', src)
    src = re.sub(r'blockDim\.y', '1', src)
    src = re.sub(r'blockDim\.z', '1', src)
    src = re.sub(r'gridDim\.x', '1', src)

    # Replace sync primitives with no-ops
    src = re.sub(r'__syncthreads\s*\(\s*\)\s*;', '/* syncthreads */;', src)
    src = re.sub(r'__syncwarp\s*\([^)]*\)\s*;', '/* syncwarp */;', src)
    src = re.sub(r'__builtin_amdgcn_wave_barrier\s*\(\s*\)\s*;', '/* wave_barrier */;', src)

    # Replace atomics with regular operations
    src = re.sub(r'atomicAdd\s*\(\s*&(\w+)\s*,\s*([^)]+)\)', r'(\1 += \2)', src)
    src = re.sub(r'atomicSub\s*\(\s*&(\w+)\s*,\s*([^)]+)\)', r'(\1 -= \2)', src)
    src = re.sub(r'atomicExch\s*\(\s*&(\w+)\s*,\s*([^)]+)\)', r'(\1 = \2)', src)
    src = re.sub(r'atomicCAS\s*\(\s*&(\w+)\s*,\s*([^)]+)\s*,\s*([^)]+)\)', r'(\1 == \2 ? (\1 = \3) : \1)', src)

    # Clean up blank lines
    src = re.sub(r'\n{3,}', '\n\n', src)

    return src

if __name__ == "__main__":
    if len(sys.argv) != 3:
        print(f"Usage: {sys.argv[0]} <input.hip|test_dir> <output.cpp>", file=sys.stderr)
        sys.exit(1)

    inp, out = sys.argv[1], sys.argv[2]
    if os.path.isdir(inp):
        src = merge_files(inp)
    else:
        src = open(inp).read()

    result = convert(src)
    open(out, 'w').write(result)
