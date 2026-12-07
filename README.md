# ROCm 10.2 for Slackware

This branch builds and packages the ROCm SDK on Slackware x86_64 current.
It pins the
[TheRock 10.2 release](https://github.com/ROCm/TheRock/releases/tag/therock-10.2)
to commit `9a27442c51d1857d642a0990bdd5de19a55226aa`.
The ROCm 7.2.4 SlackBuilds and their build instructions are on the `main`
branch. To keep both source trees open, run
`git worktree add ../ROCm-7.x main` from this checkout.

Use a Bash session with the system compiler and without an active ROCm or
Python environment. The build needs Git, CMake 3.25 or newer, Ninja, Python
with venv and pip, GCC/G++, GNU build tools and the
[patchelf build specified by TheRock](https://github.com/ROCm/TheRock/blob/9a27442c51d1857d642a0990bdd5de19a55226aa/dockerfiles/install_pinned_patchelf.sh).
TheRock installs Meson into the build venv. Keep network access available
during fetch and build, since some subprojects download their own pinned
dependencies during configuration. TheRock estimates roughly 200 GB of
free disk space for a source build. The full profile also builds ROCgdb and
the Mirage emulator. TheRock documents a Rust 1.95 toolchain for Mirage.

## Build and package

Run the build from the repository root. Load [env.sh](env.sh) in Bash before
running `build.sh`. Repeat the `source` command when you open a new shell.

```bash
cd /path/to/ROCm
git switch therock-10.2.0
source ./env.sh
./build.sh
```

`env.sh` reads the build settings from [config/rocm-build](config/rocm-build).
By default, the build uses `.work/`, writes archives to `packages/`, and
starts with four parallel jobs. For a build volume outside the checkout,
uncomment and adjust this line in `config/rocm-build` before sourcing `env.sh`.

```bash
ROCM_BUILD_ROOT=${ROCM_BUILD_ROOT:-/mnt/hd/build/rocm-10.2}
```

This uses `work/` and `packages/` under the selected build root. An existing
`env.local.sh` and variables already exported in the shell can still supply
values for the build settings. Open a fresh shell before sourcing `env.sh`
after changing the configured defaults.

Run the optional build checks from the repository root.

```bash
bash ./env.sh --check
```

This creates `$ROCM_BUILD_ROOT/logs`, shows available disk space on the build
volume, and lists the required tools and any that are missing. Run
`source ./env.sh` to load settings into the shell where you will build.

If the earlier build used these same absolute paths on the build volume,
keep them to resume the build after moving the scripts out of `new/`. If
the earlier build used the repository-local defaults under `new/`, point
`THEROCK_WORK_DIR` to the absolute path of `new/.work` to resume it. Set
`THEROCK_OUTPUT_DIR` to the absolute path of `new/packages` if you want to
keep writing packages there.

For a separate local checkout of the same committed revision, run
`git worktree add --detach /mnt/build/rocm-packaging-src therock-10.2.0`
from the original repository, then run the build from the root of that
worktree. A different builder can clone the same branch once it has been
published to the packaging repository's Git remote. During `fetch`, the build
script clones the pinned release directly from AMD's `ROCm/TheRock` repository
and fetches its pinned submodules. Build trees and generated packages are
ignored by Git.

Run the commands from the repository root.
[config/rocm-version](config/rocm-version) sets the ROCm version, TheRock tag
and commit, default GPU target (`gfx1100`), family (`gfx110X-all`), and
install prefix. The
[GPU definitions at the pinned commit](https://github.com/ROCm/TheRock/blob/9a27442c51d1857d642a0990bdd5de19a55226aa/cmake/therock_amdgpu_targets.cmake)
list the accepted targets.

Pass an explicit target such as `./build.sh gfx1101` for one GPU, or
`./build.sh --family` for all targets in the configured family.
For separate steps or resuming after a failure, pass `fetch`, `configure`,
`build` or `package` after the optional target or family flag.
Pass `--pilot` first to build just the compiler, ROCR/HSA, `rocminfo` and HIP.
The full SDK and pilot install under the same prefix. Remove the pilot package
before installing the individual SDK packages to avoid shared file ownership.

Run the three steps in sequence for `gfx1100`.

```bash
source ./env.sh

./build.sh gfx1100 configure && ./build.sh gfx1100 build && ./build.sh gfx1100 package
```

If `rocRAND` failed while importing `amd_smi` from its generated
`_init.cmake`, rerun the wrapper's `configure` step and then `build` with
the same target and work directory. The wrapper patches the pinned source
checkout so the primitive-library benchmark hook is used only when
benchmarks are enabled. Ninja reuses completed build steps.

If `hipfile` or `rocRoller` failed in libstdc++ 16's `<format>` at the
`[[__gnu__::__noinline__]]` attribute, rerun `build` with the same target
and work directory. Both `configure` and `build` apply the local patches
before invoking CMake. The Linux `amd-hip` toolchain adds `-include chrono`
to the host C++ flags so libstdc++ parses the attribute before HIP defines
the macro. RCCL's device linker reads the HIP paths from those flags.
Rerun `configure` if an earlier build reported a `COMPILE_LANGUAGE` error
from RCCL's device linker. Ninja rebuilds affected objects as needed.

If `rocprofiler-systems` reports `install CODE given unknown argument:
"OPTIONAL"`, rerun `build` with the same target and work directory. The
wrapper prepares the pinned timemory submodule and fixes its install rule
before the profiler is configured.

## Package layout

[config/rocm-packages.tsv](config/rocm-packages.tsv) records the package groups
from the [AMD ROCm 10.2 transition guide](https://rocm.docs.amd.com/en/docs-10.2.0/about/transition-guide-TheRock.html#linux-packages-available-in-rocm-10-2-0).
In particular, `amdrocm-ccl-dev` contains rocPRIM, rocThrust, hipCUB,
rocWMMA, and libhipcxx. RCCL has its own `amdrocm-rccl` entry.

The [native package manifest at the pinned commit](https://github.com/ROCm/TheRock/blob/9a27442c51d1857d642a0990bdd5de19a55226aa/build_tools/packaging/linux/package.json)
supplies the artifact selectors for the file-level split. It uses
`amdrocm-ccl-devel` and `amdrocm-threads` as manifest keys. Slackware uses
`amdrocm-ccl-dev` and `amdrocm-thread` from the catalog. The packager assigns
hipSPARSELt to BLAS, and combines runtime and development files when the
manifest has both package variants. For profiling, ROCprofiler-SDK and
ROCTracer files are owned by `amdrocm-profiler-base`, and the systems and
compute tools by `amdrocm-profiler`. Every generated `.txz` has its own
`install/slack-desc`. The SDK includes the components supported by TheRock
for the selected GPU. For example, `gfx1100` excludes hipSPARSELt and
ROCprofiler Compute.

## Test and install

TheRock's CMake graph determines the build order. The `package` step writes an
`install-order-<version>-<target>.txt` file for Slackware. It uses the same
TheRock package dependencies as `install/slack-required` and lists the
archives generated for that target. Mutually dependent packages are grouped
together after their external prerequisites, in the order they appear in
TheRock's native package manifest.

Run the following in a Bash shell as root, from the package output directory.
For a family build, use `install-order-10.2.0-gfx110X-all.txt`.

```bash
mapfile -t rocm_packages < install-order-10.2.0-gfx1100.txt &&
  test "${#rocm_packages[@]}" -gt 0 &&
  /sbin/installpkg "${rocm_packages[@]}"
```

After all packages are installed, activate the SDK in a fresh Bash session
as your regular user and run the smoke test from this source directory.

```bash
source /opt/rocm/core-10.2/activate.sh
./smoke-test.sh "$ROCM_PATH" gfx1100
```

Use `--compile-only` on a host without GPU access. The full smoke test runs
`rocminfo` and executes a HIP kernel on a matching device. The pilot also
supports testing directly from its build tree.

```bash
./smoke-test.sh .work/build-gfx1100/dist/rocm gfx1100 --compile-only
```

To switch back to the existing 7.2.4 environment, exit the activated shell.
To remove the pilot package, run `removepkg rocm-therock-core` as root.

## Updating to the next ROCm release

When AMD publishes the next release, branch from this packaging branch. For
ROCm 10.3.0, use `git switch -c therock-10.3.0 therock-10.2.0`.

1. Update `ROCM_VERSION`, `THEROCK_TAG`, `THEROCK_COMMIT` and
   `ROCM_INSTALL_PREFIX` in [config/rocm-version](config/rocm-version).
   Resolve the official TheRock release tag to its commit before pinning it.
2. Compare the new TheRock `build_tools/packaging/linux/package.json` with
   the 10.2 manifest. Update the package catalog or file selectors where
   AMD changes a package name, artifact, or dependency.
3. Check each local workaround on the new upstream sources. Drop the
   workarounds covered upstream and update the remaining patches and their
   application in `build.sh`.
4. Set `THEROCK_WORK_DIR` and `THEROCK_OUTPUT_DIR` to fresh, release-specific
   paths such as `/mnt/build/rocm-10.3/work` and
   `/mnt/build/rocm-10.3/packages`. Build and package the SDK, install it on
   the test host using the generated order file, and run the HIP smoke test
   there before publishing it.

## Alternative build

This repository provides an alternative approach to building TheRock on
Slackware. I recommend using James Patrick's build.
