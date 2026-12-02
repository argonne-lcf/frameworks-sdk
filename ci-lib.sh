# Common library for frameworks-sdk build scripts
# shellcheck shell=bash

set -x          # command trace
set -e          # non-zero exit
set -u          # fail on unset env var
set -o pipefail # pipe return last err

FRAMEWORKS_SDK_DIR="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"

if [ -v GITLAB_CI ]; then
	FRAMEWORKS_RUN_DIR="$FRAMEWORKS_ROOT_DIR/$CI_PIPELINE_ID"
else
	FRAMEWORKS_RUN_DIR="$FRAMEWORKS_ROOT_DIR/$(whoami)"
fi

# Loads the necessary environment for component builds.
setup_build_env() {
	module reset

	# `cmake` and `ninja` are not in the system path
	module load cmake ninja

	module use -a /soft/compilers/oneapi/2026.2.0/modulefiles
	module load oneapi/public/2026.2.0

	# The AICOE GPU UMD stack ships a new `igc` that fixes the XE2 D-store
	# codegen bug behind the vLLM XPU kernels grouped-GEMM repro; the stock
	# system IGC miscompiles it, so load the new IGC before building
	module load intel_gpu_umd_aicoe/2026.06.19

	# global MAX_JOBS for {torch, ipex}
	export MAX_JOBS=48

	# configure `uv`
	export UV_PYTHON_VERSION="$FRAMEWORKS_PYTHON_VERSION"
	export UV_VENV_CLEAR=1
	# User home disk quota fills up w/ caching if not on project allocation
	export UV_CACHE_DIR="$FRAMEWORKS_ROOT_DIR/uv-cache"
	# Lustre doesn't support hardlinks
	export UV_LINK_MODE="copy"

	# module unload oneapi mpich
	# module use /soft/compilers/oneapi/2025.1.3/modulefiles
	# module use /soft/compilers/oneapi/nope/modulefiles
	# module add mpich/nope/develop-git.6037a7a

	# TODO: are these needed?
	# unset CMAKE_ROOT
	# export A21_SDK_PTIROOT_OVERRIDE=/home/cchannui/debug5/pti-gpu-test/tools/pti-gpu/d5c2e2e
	# module add oneapi/public/2025.1.3
	#======================================================
	# [2025-07-06][NOTE][sam]: Not exported elsewhere (??)
	# export ZE_FLAT_DEVICE_HIERARCHY=FLAT
	#======================================================
}

# Generates a tmpdir and pulls a Git repo.
gen_build_dir_with_git() {
	section_start "gen_build_dir_with_git[collapsed=true]"

	FRAMEWORKS_BUILD_DIR="$(mktemp -d)"
	pushd "$FRAMEWORKS_BUILD_DIR"
	# Arm cleanup before cloning so a failed clone doesn't leak the tmpdir
	trap cleanup_build_dir 0
	git clone --depth=1 --recurse-submodules "$@" .

	section_end "gen_build_dir_with_git[collapsed=true]"
}

# Sets up a `uv venv` in `$PWD` and installs passed dependencies.
setup_uv_venv() {
	section_start "setup_uv_venv[collapsed=true]"

	# TODO Switch to `uv sync` and `uv build` for wheel compilation? There are
	# problems building with uv directly if the project has a poorly-written
	# pyproject.toml or expects build dependencies to be installed via pip
	# manually before or during compilation.
	uv venv
	if [ "$#" -gt 0 ]; then
		uv pip install "$@"
	fi

	section_end "setup_uv_venv[collapsed=true]"
}

# Build a bdist wheel from a source directory.
build_bdist_wheel() {
	section_start "build_bdist_wheel[collapsed=true]"

	# shellcheck source=/dev/null
	uv build --no-build-isolation --wheel > build_bdist_wheel.log 2>&1

	section_end "build_bdist_wheel[collapsed=true]"
}

# Copies artifacts from the per-run `$FRAMEWORKS_ROOT_DIR` to `$PWD`.
artifact_in() {
	find "$FRAMEWORKS_RUN_DIR" -type f -name "$1" -print0 | xargs -0 cp -t .
}

# Copies artifacts from the build tmpdir to `$FRAMEWORKS_ROOT_DIR`.
artifact_out() {
	find . -type f -name "$1" -print0 | xargs -0 install --backup=numbered -C -D -t "$FRAMEWORKS_RUN_DIR"
}

# Cleans up the build tmpdir and archives built artifacts to `$PWD`.
cleanup_build_dir() {
	# Always pull log files
	artifact_out "build_bdist_wheel.log" 2>/dev/null || true

	# Return to the workspace dir even if the build failed while nested
	# inside a `pushd`ed subdirectory
	while [ "${#DIRSTACK[@]}" -gt 1 ]; do
		popd || break
	done

	find "$FRAMEWORKS_BUILD_DIR" -type f -name "*.log" -print0 |
		xargs -0 cp -t . 2>/dev/null || true

	rm -rf "${FRAMEWORKS_BUILD_DIR:?}"
}

# Start a collapsible section in the GitLab log.
section_start() {
	echo -e "\e[0Ksection_start:$(date +%s):$1\r\e[0K${2:-${1%[\[]*}}"
}

# End a collapsible section in the GitLab log.
section_end() {
	echo -e "\e[0Ksection_end:$(date +%s):${1%[\[]*}\r\e[0K"
}
