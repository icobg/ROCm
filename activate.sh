# Source this file in Bash to activate the SDK rooted next to it.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    printf 'Use source %s\n' "${BASH_SOURCE[0]}" >&2
    exit 2
fi

ROCM_PATH=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P) || return
export ROCM_PATH
export HIP_PATH="$ROCM_PATH"
export PATH="$ROCM_PATH/bin:$ROCM_PATH/lib/llvm/bin:$PATH"
export LD_LIBRARY_PATH="$ROCM_PATH/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export CMAKE_PREFIX_PATH="$ROCM_PATH${CMAKE_PREFIX_PATH:+:$CMAKE_PREFIX_PATH}"
