#!/bin/bash

if [[ ${BASH_SOURCE[0]} == "$0" ]] && [[ $# -ne 1 || ${1:-} != --check ]]; then
    printf 'Load settings with: source ./env.sh\nRun build checks with: bash ./env.sh --check\n' >&2
    exit 2
fi

_therock_env_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || {
    return 1 2>/dev/null || exit 1
}
if [[ -f $_therock_env_dir/env.local.sh ]]; then
    # shellcheck source=/dev/null
    source "$_therock_env_dir/env.local.sh" || { return 1 2>/dev/null || exit 1; }
fi

# shellcheck source=config/rocm-build
source "$_therock_env_dir/config/rocm-build" || { return 1 2>/dev/null || exit 1; }
export ROCM_BUILD_ROOT THEROCK_WORK_DIR THEROCK_OUTPUT_DIR CMAKE_BUILD_PARALLEL_LEVEL

unset _therock_env_dir

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    mkdir -p -- "$ROCM_BUILD_ROOT/logs" || exit 1
    df -h -- "$ROCM_BUILD_ROOT" || exit 1

    status=0
    for tool in git cmake ninja python3 gcc g++ gfortran make pkg-config bison \
        flex makeinfo patchelf rustc cargo flock; do
        if ! command -v "$tool"; then
            printf 'Missing build tool: %s\n' "$tool" >&2
            status=1
        fi
    done
    exit "$status"
fi
