#!/usr/bin/env python3
"""Convert a HIP program to a host-only C++ program for UBSan checking.

Handles: ScalarData struct output pattern, kernel launch, HIP_CHECK macro,
GPU builtins, sync primitives, atomics, and reorders declarations so the
kernel body can reference global variables.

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

def extract_global_vars(driver_src):
    """Extract global variable declarations from driver section."""
    decls = []
    for line in driver_src.split('\n'):
        line_s = line.strip()
        # Match: type var_N = value;  or  type zero = 0;
        if re.match(r'^(int|long long int|unsigned|short|signed char|unsigned char|'
                    r'unsigned short|unsigned int|unsigned long long int|bool|'
                    r'long long int)\s+\w+\s*=', line_s):
            decls.append(line)
    return decls

def convert(src):
    # Remove comment blocks at top
    src = re.sub(r'/\*.*?\*/', '', src, count=1, flags=re.DOTALL)

    # Remove HIP includes
    src = re.sub(r'#include\s*<hip/hip_runtime\.h>', '', src)
    src = re.sub(r'#include\s*<hip_runtime\.h>', '', src)

    # Remove HIP_CHECK macro definition (multi-line with backslash continuations)
    src = re.sub(r'#define\s+HIP_CHECK\s*\(.*?\)\s*\\.*?while\s*\(\s*0\s*\)', '', src, flags=re.DOTALL)

    # Remove HIP_CHECK(...) calls (may be nested)
    src = re.sub(r'\s*HIP_CHECK\s*\([^;]*\)\s*;', '', src)

    # Remove kernel qualifiers
    src = re.sub(r'__global__\s*', '', src)
    src = re.sub(r'__device__\s*', '', src)
    src = re.sub(r'__host__\s*', '', src)
    src = re.sub(r'__shared__\s*', '', src)
    src = re.sub(r'__forceinline__\s*', 'inline ', src)
    src = re.sub(r'__noinline__\s*', '', src)

    # Remove ScalarData struct definition
    src = re.sub(r'struct\s+ScalarData\s*\{[^}]*\}\s*;', '', src, flags=re.DOTALL)

    # Remove ScalarData* d_scalars from kernel parameter list
    src = re.sub(r',\s*ScalarData\s*\*\s*d_scalars', '', src)
    src = re.sub(r'ScalarData\s*\*\s*d_scalars\s*,?\s*', '', src)

    # Replace d_scalars-> with direct variable access
    src = re.sub(r'\(d_scalars->', '(', src)
    src = re.sub(r'd_scalars->', '', src)

    # Replace kernel launch syntax
    src = re.sub(r'(\w+)\s*<<<[^>]*>>>\s*\(', r'\1(', src)

    # Remove d_scalars from kernel call arguments
    src = re.sub(r',\s*d_scalars\s*\)', ')', src)
    src = re.sub(r'\(\s*d_scalars\s*,', '(', src)

    # Remove hipMalloc/hipMemcpy/hipFree/hipDeviceSynchronize lines
    for kw in ['hipMalloc', 'hipMemcpy', 'hipFree', 'hipDeviceSynchronize',
               'hipError_t', 'hipSuccess']:
        src = re.sub(rf'[^\n]*{kw}[^\n]*\n', '', src)

    # Remove d_scalars/h_scalars/ScalarData management lines
    src = re.sub(r'[^\n]*ScalarData\s*\*\s*d_scalars[^\n]*\n', '', src)
    src = re.sub(r'[^\n]*ScalarData\s+h_scalars[^\n]*\n', '', src)
    src = re.sub(r'[^\n]*h_scalars\.\w+\s*=[^\n]*\n', '', src)
    src = re.sub(r'[^\n]*=\s*h_scalars\.\w+[^\n]*\n', '', src)

    # Remove num_threads lines
    src = re.sub(r'[^\n]*num_threads[^\n]*\n', '', src)

    # Replace GPU thread builtins
    for dim in ['x', 'y', 'z']:
        src = re.sub(rf'threadIdx\.{dim}', '0', src)
        src = re.sub(rf'blockIdx\.{dim}', '0', src)
        src = re.sub(rf'blockDim\.{dim}', '1', src)
        src = re.sub(rf'gridDim\.{dim}', '1', src)

    # Replace sync primitives
    src = re.sub(r'__syncthreads\s*\(\s*\)\s*;', ';', src)
    src = re.sub(r'__syncwarp\s*\([^)]*\)\s*;', ';', src)
    src = re.sub(r'__builtin_amdgcn_wave_barrier\s*\(\s*\)\s*;', ';', src)

    # Replace atomics
    src = re.sub(r'atomicAdd\s*\(\s*&(\w+)\s*,\s*([^)]+)\)', r'(\1 += \2)', src)
    src = re.sub(r'atomicSub\s*\(\s*&(\w+)\s*,\s*([^)]+)\)', r'(\1 -= \2)', src)
    src = re.sub(r'atomicExch\s*\(\s*&(\w+)\s*,\s*([^)]+)\)', r'(\1 = \2)', src)
    src = re.sub(r'atomicCAS\s*\(\s*&(\w+)\s*,\s*([^)]+)\s*,\s*([^)]+)\)',
                 r'(\1 == \2 ? (\1 = \3) : \1)', src)

    # Now reorder: move global var declarations before the kernel function.
    # Find the kernel function (void test_kernel...) and extract global vars
    # declared after it, then move them before.
    lines = src.split('\n')
    kernel_start = None
    var_decl_lines = []
    other_lines = []
    var_pattern = re.compile(
        r'^\s*(int|long long int|unsigned long long int|unsigned int|'
        r'unsigned short|unsigned char|short|signed char|bool)\s+'
        r'(var_\d+|zero)\s*='
    )

    for i, line in enumerate(lines):
        if 'void test_kernel' in line or 'void test(' in line:
            kernel_start = i
            break

    if kernel_start is not None:
        # Collect var declarations from after the kernel
        for i, line in enumerate(lines):
            if i < kernel_start:
                other_lines.append(line)
            elif var_pattern.match(line):
                var_decl_lines.append(line)
            else:
                other_lines.append(line)
        # Insert var declarations just before the kernel
        result_lines = []
        for i, line in enumerate(other_lines):
            if 'void test_kernel' in line or 'void test(' in line:
                result_lines.extend(var_decl_lines)
                result_lines.append('')
            result_lines.append(line)
        lines = result_lines

    # Add using namespace std and includes at the top
    header = '#include <cstdio>\n#include <cstdlib>\n#include <cstring>\n#include <algorithm>\nusing namespace std;\n\n'
    src = header + '\n'.join(lines)

    # Remove duplicate #include lines
    for inc in ['<stdio.h>', '<cstdlib>', '<cstring>', '<algorithm>']:
        # Keep only the first occurrence
        count = src.count(f'#include {inc}')
        if count > 1:
            first = src.index(f'#include {inc}')
            rest = src[first + len(f'#include {inc}'):]
            rest = rest.replace(f'#include {inc}', '')
            src = src[:first + len(f'#include {inc}')] + rest

    # Replace #include <stdio.h> with nothing (we already have cstdio)
    src = re.sub(r'#include\s*<stdio\.h>', '', src)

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
