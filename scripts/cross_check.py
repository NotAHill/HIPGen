#!/usr/bin/env python3
"""
cross_check.py: Compare yarpgen-hip checksums from two result directories.

Usage:
    cross_check.py <dir_a> <dir_b> [--label-a LABEL] [--label-b LABEL]

Each directory should contain per-seed subdirectories.
Within each subdirectory, reads checksum from checksum.txt (single line).

Example workflow:
  # On AMD machine:
  for seed in 1 2 3; do
      mkdir -p amd_results/seed_${seed}
      yarpgen --std=hip --seed=${seed} --out-dir=amd_results/seed_${seed}
      hipcc --offload-arch=gfx1100 -O3 amd_results/seed_${seed}/func.hip \\
            amd_results/seed_${seed}/driver.hip -o amd_results/seed_${seed}/test
      amd_results/seed_${seed}/test | head -1 > amd_results/seed_${seed}/checksum.txt
  done

  # On NVIDIA machine (same seeds):
  ... similar, writes to nvidia_results/

  # Compare:
  cross_check.py amd_results/ nvidia_results/ --label-a AMD --label-b NVIDIA
"""

import argparse
import os
import sys


def read_checksum(seed_dir: str):
    """Read checksum from checksum.txt in the given seed directory."""
    checksum_file = os.path.join(seed_dir, "checksum.txt")
    if not os.path.exists(checksum_file):
        return None
    with open(checksum_file) as f:
        line = f.read().strip()
    return line if line else None


def find_seed_dirs(result_dir: str) -> dict:
    """Return {seed_name: abs_path} for all seed subdirectories."""
    if not os.path.isdir(result_dir):
        print(f"Error: {result_dir!r} is not a directory", file=sys.stderr)
        sys.exit(1)
    return {
        entry: os.path.join(result_dir, entry)
        for entry in sorted(os.listdir(result_dir))
        if os.path.isdir(os.path.join(result_dir, entry))
    }


def main():
    parser = argparse.ArgumentParser(
        description="Compare yarpgen-hip checksums from two result directories",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__,
    )
    parser.add_argument("dir_a", help="First result directory (e.g. AMD machine results)")
    parser.add_argument("dir_b", help="Second result directory (e.g. NVIDIA machine results)")
    parser.add_argument("--label-a", default="dir_a", help="Label for first directory")
    parser.add_argument("--label-b", default="dir_b", help="Label for second directory")
    args = parser.parse_args()

    seeds_a = find_seed_dirs(args.dir_a)
    seeds_b = find_seed_dirs(args.dir_b)

    common_seeds = sorted(set(seeds_a) & set(seeds_b))
    only_a = sorted(set(seeds_a) - set(seeds_b))
    only_b = sorted(set(seeds_b) - set(seeds_a))

    if only_a:
        print(f"Seeds only in {args.label_a}: {only_a}")
    if only_b:
        print(f"Seeds only in {args.label_b}: {only_b}")

    mismatches = missing = matches = 0

    for seed in common_seeds:
        cs_a = read_checksum(seeds_a[seed])
        cs_b = read_checksum(seeds_b[seed])
        if cs_a is None or cs_b is None:
            miss_a = "missing" if cs_a is None else cs_a
            miss_b = "missing" if cs_b is None else cs_b
            print(f"MISSING  {seed}: {args.label_a}={miss_a} {args.label_b}={miss_b}")
            missing += 1
        elif cs_a != cs_b:
            print(f"MISMATCH {seed}: {args.label_a}={cs_a} {args.label_b}={cs_b}")
            mismatches += 1
        else:
            matches += 1

    total = len(common_seeds)
    print(f"\nSummary: {matches}/{total} match, {mismatches} mismatch, {missing} missing checksum")

    if mismatches > 0 or missing > 0:
        print("RESULT: DIFFERENCES FOUND")
        sys.exit(1)
    print("RESULT: ALL MATCH")


if __name__ == "__main__":
    main()
