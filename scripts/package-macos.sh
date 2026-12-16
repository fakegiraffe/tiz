#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_dir"
package_dir="$project_dir/dist/tiz-macos-aarch64"
export ZIG_GLOBAL_CACHE_DIR="${ZIG_GLOBAL_CACHE_DIR:-/tmp/tiz-zig-global-cache}"
export ZIG_LOCAL_CACHE_DIR="${ZIG_LOCAL_CACHE_DIR:-/tmp/tiz-zig-local-cache}"

# Cross-compile only macOS. Keep the native executable in zig-out intact.
zig build install test-bin \
    -Dtarget=aarch64-macos.13.0 \
    -Doptimize=ReleaseSafe \
    --prefix "$package_dir" --prefix-exe-dir . --summary all

cp tiz.macos.conf "$package_dir/tiz.conf"
cp docs/MACOS.md "$package_dir/README.md"
tar -czf "$project_dir/dist/tiz-macos-aarch64.tar.gz" -C "$project_dir/dist" tiz-macos-aarch64
printf 'Binary: %s/tiz\nBundle: %s/dist/tiz-macos-aarch64.tar.gz\n' "$package_dir" "$project_dir"
