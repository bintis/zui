#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

mkdir -p target/release target/min
./env.sh zig build -Doptimize=ReleaseFast
cp -f zig-out/bin/zui-bench target/release/zui-bench

./env.sh zig build -Doptimize=ReleaseSmall
cp -f zig-out/bin/zui-bench target/min/zui-bench

ls -lh target/release/zui-bench target/min/zui-bench
