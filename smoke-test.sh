#!/bin/bash
set -euo pipefail

if [[ $# -lt 2 || $# -gt 3 || ! $2 =~ ^gfx[0-9][0-9a-f]+$ ||
      ( $# == 3 && $3 != --compile-only ) ]]; then
    printf 'Usage: %s <SDK directory> <gfx target> [--compile-only]\n' "${0##*/}" >&2
    exit 2
fi

test_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
sdk_dir=$(realpath -e -- "$1")
gpu=$2

if [[ ! -x $sdk_dir/bin/hipcc || ! -x $sdk_dir/bin/rocminfo ]]; then
    printf 'hipcc or rocminfo is missing from %s/bin\n' "$sdk_dir" >&2
    exit 1
fi

export ROCM_PATH="$sdk_dir"
export HIP_PATH="$sdk_dir"
unset HIP_CLANG_PATH HIP_DEVICE_LIB_PATH
export LD_LIBRARY_PATH="$sdk_dir/lib"

tmp_dir=$(mktemp -d)
trap 'rm -rf -- "$tmp_dir"' EXIT

"$sdk_dir/bin/hipcc" -std=c++17 --offload-arch="$gpu" "$test_dir/smoke-test.hip" -o "$tmp_dir/check-hip"
dependencies=$(ldd "$tmp_dir/check-hip")
if [[ $dependencies == *'not found'* ]] ||
    ! awk -v prefix="$sdk_dir/lib/" '
        $1 ~ /^libamdhip64\.so(\.|$)/ && $2 == "=>" {
            sub(/^[[:space:]]*[^[:space:]]+[[:space:]]+=>[[:space:]]+/, "")
            if (index($0, prefix) == 1) found = 1
        }
        END { exit !found }
    ' <<< "$dependencies"; then
    printf 'Unexpected HIP dependencies:\n%s\n' "$dependencies" >&2
    exit 1
fi
printf 'HIP compilation and runtime library resolution passed for %s.\n' "$gpu"

if [[ ${3:-} != --compile-only ]]; then
    "$sdk_dir/bin/rocminfo" > "$tmp_dir/rocminfo"
    if ! awk -v gpu="$gpu" '$1 == "Name:" && $2 == gpu { found = 1 }
        END { exit !found }' "$tmp_dir/rocminfo"; then
        printf 'rocminfo did not report %s.\n' "$gpu" >&2
        exit 1
    fi
    "$tmp_dir/check-hip" "$gpu"
fi
