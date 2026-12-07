#!/bin/bash

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    printf 'Load this file in Bash with: source ./env.sh\n' >&2
    exit 2
fi

_therock_env_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || return
if [[ -f $_therock_env_dir/env.local.sh ]]; then
    # shellcheck source=/dev/null
    source "$_therock_env_dir/env.local.sh" || return
fi

export ROCM_BUILD_ROOT=${ROCM_BUILD_ROOT:-"$_therock_env_dir"}
if [[ $ROCM_BUILD_ROOT == "$_therock_env_dir" ]]; then
    export THEROCK_WORK_DIR=${THEROCK_WORK_DIR:-"$ROCM_BUILD_ROOT/.work"}
else
    export THEROCK_WORK_DIR=${THEROCK_WORK_DIR:-"$ROCM_BUILD_ROOT/work"}
fi
export THEROCK_OUTPUT_DIR=${THEROCK_OUTPUT_DIR:-"$ROCM_BUILD_ROOT/packages"}
export CMAKE_BUILD_PARALLEL_LEVEL=${CMAKE_BUILD_PARALLEL_LEVEL:-4}

unset _therock_env_dir
