#!/bin/bash
set -euo pipefail

project_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=new/config/rocm-version
source "$project_dir/config/rocm-version"
tag=therock-10.2
commit=9a27442c51d1857d642a0990bdd5de19a55226aa
prefix=${ROCM_INSTALL_PREFIX#/}

die() {
    printf '%s\n' "$*" >&2
    exit 1
}

usage() {
    printf 'Usage: %s [--pilot] [<gfx target>|--family] [all|fetch|configure|build|package]\n' "${0##*/}"
    printf 'Optional environment: THEROCK_WORK_DIR, THEROCK_OUTPUT_DIR, CMAKE_BUILD_PARALLEL_LEVEL\n'
}

if [[ ${1:-} == --help ]]; then
    usage
    exit 0
fi

gpu=$ROCM_ARCH
family=
profile_arg=
pilot=OFF
if [[ ${1:-} == --pilot ]]; then
    pilot=ON
    profile_arg="--pilot "
    shift
fi
case "${1:-}" in
    --family)
        family=$THEROCK_GPU_FAMILY
        profile_arg+="$1 "
        shift
        ;;
    gfx*)
        gpu=$1
        profile_arg+="$1 "
        shift
        ;;
esac
[[ $# -le 1 && $gpu =~ ^gfx[0-9][0-9a-f]+$ ]] || { usage >&2; exit 2; }
[[ $profile_arg != *"--family "* || $family =~ ^gfx[0-9a-fA-FxX]+-[a-z]+$ ]] ||
    die "Invalid GPU family in config/rocm-version: $family"
[[ $ROCM_INSTALL_PREFIX =~ ^/opt/rocm/[[:alnum:]][[:alnum:]_.-]*$ ]] ||
    die "Invalid installation prefix in config/rocm-version: $ROCM_INSTALL_PREFIX"
action=${1:-all}
case "$action" in
    all|fetch|configure|build|package) ;;
    *) usage >&2; exit 2 ;;
esac
[[ $(uname -m) == x86_64 ]] || die 'This package targets Slackware x86_64.'

work_dir=${THEROCK_WORK_DIR:-"$project_dir/.work"}
output_dir=${THEROCK_OUTPUT_DIR:-"$project_dir/packages"}
mkdir -p -- "$work_dir"
work_dir=$(realpath -- "$work_dir")
source_dir=$work_dir/TheRock
venv_dir=$work_dir/venv
target=${family:-$gpu}
build_dir=$work_dir/build-$target
source_stamp=$work_dir/sources-$commit.ready
build_target=dist-rocm
full=OFF
fetch_args=(--stage compiler-runtime)
if [[ $pilot == OFF ]]; then
    build_dir=$work_dir/build-full-$target
    source_stamp=$work_dir/sources-$commit-full.ready
    build_target=therock-artifacts
    full=ON
    fetch_args=()
fi
sdk_dir=$build_dir/dist/rocm
build_stamp=$build_dir/sdk.ready

# Fetch, configure, build and package share the workspace.
exec 9>"$work_dir/.lock"
flock 9

check_checkout() {
    [[ -e $source_dir/.git ]] || die "Missing TheRock checkout. Run $0 ${profile_arg}fetch."
    [[ $(git -C "$source_dir" rev-parse HEAD) == "$commit" ]] ||
        die "Expected $tag ($commit) in $source_dir."
}

fetch_sources() {
    if [[ ! -e $source_dir ]]; then
        git clone --depth 1 --branch "$tag" https://github.com/ROCm/TheRock.git "$source_dir"
    fi
    check_checkout
    if [[ ! -f $source_stamp || ! -x $venv_dir/bin/python3 ]]; then
        python3 -m venv "$venv_dir"
        "$venv_dir/bin/python3" -m pip install --cache-dir "$work_dir/pip-cache" \
            -r "$source_dir/requirements.txt"
        # Both profiles share submodules that can be reset and patched here.
        rm -f -- "$work_dir/sources-$commit.ready" "$work_dir/sources-$commit-full.ready"
        (
            cd -- "$source_dir"
            PATH="$venv_dir/bin:$PATH" python3 -u build_tools/fetch_sources.py \
                "${fetch_args[@]}" --depth 1 --jobs 4
        )
        touch -- "$source_stamp"
        if [[ $full == ON ]]; then
            touch -- "$work_dir/sources-$commit.ready"
        fi
    fi
}

apply_local_patch() {
    local checkout=$1
    local patch_file=$project_dir/patches/$2
    if ! git -C "$checkout" apply --reverse --check "$patch_file" 2>/dev/null; then
        printf 'Applying %s\n' "${patch_file##*/}"
        git -C "$checkout" apply "$patch_file"
    fi
}

apply_local_patches() {
    apply_local_patch "$source_dir" therock-10.2-primlibs-benchmark-deps.patch
    if [[ $full == ON ]]; then
        # Migrate existing source trees from the directory-wide compile option.
        local old_patch=$project_dir/patches/therock-10.2-amd-hip-gcc16-format.patch
        if git -C "$source_dir" apply --reverse --check "$old_patch" 2>/dev/null; then
            git -C "$source_dir" apply --reverse "$old_patch"
        fi
        apply_local_patch "$source_dir" therock-10.2-amd-hip-host-flags.patch
    fi
}

configure() {
    check_checkout
    [[ -f $source_stamp && -x $venv_dir/bin/python3 ]] ||
        die "Run $0 ${profile_arg}fetch before configuring."
    apply_local_patches
    local exact_target=
    if [[ -z $family ]]; then
        exact_target=$gpu
    fi
    rm -f -- "$build_stamp"
    PATH="$venv_dir/bin:$PATH" cmake -S "$source_dir" -B "$build_dir" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DPython3_EXECUTABLE="$venv_dir/bin/python3" \
        -DTHEROCK_AMDGPU_FAMILIES="$family" \
        -DTHEROCK_AMDGPU_TARGETS="$exact_target" \
        -DTHEROCK_DIST_AMDGPU_FAMILIES="$family" \
        -DTHEROCK_DIST_AMDGPU_TARGETS="$exact_target" \
        -DTHEROCK_ENABLE_ALL="$full" \
        -DTHEROCK_ENABLE_CORE="$full" \
        -DTHEROCK_ENABLE_HOST_MATH="$full" \
        -DTHEROCK_FLAG_KPACK_SPLIT_ARTIFACTS=OFF \
        -DTHEROCK_ENABLE_COMPILER=ON \
        -DTHEROCK_ENABLE_CORE_RUNTIME=ON \
        -DTHEROCK_ENABLE_HIP_RUNTIME=ON \
        -DTHEROCK_BUNDLE_SYSDEPS=ON \
        -DBUILD_TESTING=OFF
}

build() {
    [[ -f $build_dir/build.ninja ]] || die "Run $0 ${profile_arg}configure before building."
    check_checkout
    apply_local_patches
    if [[ $full == ON ]]; then
        local systems_dir=$source_dir/rocm-systems
        local timemory_path=projects/rocprofiler-systems/external/timemory
        local timemory_dir=$systems_dir/$timemory_path
        if [[ ! -f $timemory_dir/source/tools/timemory-stubs/CMakeLists.txt ]]; then
            git -C "$systems_dir" submodule update --init --depth 1 -- "$timemory_path"
        fi
        apply_local_patch "$timemory_dir" timemory-cmake-install-code.patch
    fi
    rm -f -- "$build_stamp"
    PATH="$venv_dir/bin:$PATH" cmake --build "$build_dir" --target "$build_target"
    touch -- "$build_stamp"
}

package_pilot() (
    [[ -f $build_stamp && -x $sdk_dir/bin/rocminfo && -x $sdk_dir/bin/hipcc &&
       -e $sdk_dir/lib/libamdhip64.so && -e $sdk_dir/lib/libhsa-runtime64.so.1 ]] ||
        die "Incomplete SDK in $sdk_dir. Run $0 ${profile_arg}build."
    mkdir -p -- "$output_dir"
    output_dir=$(realpath -- "$output_dir")
    staging=$(mktemp -d -- "$output_dir/.therock-package.XXXXXXXX")
    trap 'rm -rf -- "$staging"' EXIT

    root=$staging/root
    mkdir -p -- "$root/$prefix" "$root/install"
    cp -a --reflink=auto --no-preserve=ownership -- "$sdk_dir/." "$root/$prefix/"
    install -m 0644 "$project_dir/activate.sh" "$root/$prefix/activate.sh"
    install -m 0644 "$project_dir/slack-desc" "$root/install/slack-desc"

    package_name=rocm-therock-core-$ROCM_VERSION-x86_64-1_${target//-/_}condor.txz
    tar -C "$root" --owner=0 --group=0 --numeric-owner -cJf "$staging/$package_name" opt install
    mv -fT -- "$staging/$package_name" "$output_dir/$package_name"
    printf '%s\n' "$output_dir/$package_name"
)

package() {
    if [[ $full == OFF ]]; then
        package_pilot
    else
        [[ -f $build_stamp ]] || die "Run $0 ${profile_arg}build before packaging."
        "$venv_dir/bin/python3" "$project_dir/package-sdk.py" "$source_dir" \
            "$build_dir/artifacts" "$output_dir" "$prefix" "$ROCM_VERSION" "$target"
    fi
}

case "$action" in
    all) fetch_sources; configure; build; package ;;
    fetch) fetch_sources ;;
    configure) configure ;;
    build) build ;;
    package) package ;;
esac
