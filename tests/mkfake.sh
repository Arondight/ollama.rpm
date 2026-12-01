#!/usr/bin/env bash
# tests/mkfake.sh — create small fake source tarballs that mimic the real Ollama
# layout, so the packaging logic can be exercised offline (no multi-GB downloads).
# Each .so is a unique tiny ELF (distinct build-ids); one carries the bad upstream
# RUNPATH to exercise the patch, and cuda_v13 includes libnvfatbin to exercise its
# exclusion. Auxiliary license/doc files are faked too, except NOTICE, the GCC
# texts, the ROCm/MLX/cuDNN license files, and the service unit which are taken
# from the repo.
#
# usage: tests/mkfake.sh SOURCES_DIR
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$SCRIPT_DIR/.." && pwd)"

if [ "$#" -ne 1 ]; then
  echo "usage: tests/mkfake.sh SOURCES_DIR" >&2
  exit 1
fi
S="$1"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT

putso() {
  printf 'int %s(void){return 0;}\n' "$(echo "$1" | tr -cd 'a-zA-Z0-9')" >"$W/u.c"
  gcc -shared -fPIC -o "$1" "$W/u.c"
}
putbad() {
  printf 'int %s(void){return 0;}\n' "$(echo "$1" | tr -cd 'a-zA-Z0-9')" >"$W/u.c"
  # $ORIGIN must reach the linker literally, hence single quotes.
  # shellcheck disable=SC2016
  gcc -shared -fPIC -Wl,-rpath,'$ORIGIN:/build/llama-server-cpu/bin:' -o "$1" "$W/u.c"
}
putbadrocm() {
  printf 'int %s(void){return 0;}\n' "$(echo "$1" | tr -cd 'a-zA-Z0-9')" >"$W/u.c"
  # Upstream ROCm's libggml-hip.so carries this build-host RUNPATH.
  # shellcheck disable=SC2016
  gcc -shared -fPIC -Wl,-rpath,'$ORIGIN:/opt/rocm-7.2.1/lib' -o "$1" "$W/u.c"
}
mkbin() {
  mkdir -p "$1/bin"
  printf '#!/bin/sh\necho "ollama version 0.0.0-fake"\n' >"$1/bin/ollama"
  chmod +x "$1/bin/ollama"
}
mkrunner() {
  printf '#!/bin/sh\necho runner\n' >"$1"
  chmod +x "$1"
}

base_tree() { # dir cpu-lib-name
  local d="$1" cpu="$2" f
  mkbin "$d"
  mkdir -p "$d/lib/ollama/cuda_v12" "$d/lib/ollama/cuda_v13" "$d/lib/ollama/vulkan"
  for f in libggml-base.so libggml.so "$cpu" libgomp.so.1; do putso "$d/lib/ollama/$f"; done
  putbad "$d/lib/ollama/cuda_v12/libggml-cuda.so"
  putso "$d/lib/ollama/cuda_v12/libcudart.so.12"
  putso "$d/lib/ollama/cuda_v12/libnvfatbin.so.12"
  putbad "$d/lib/ollama/cuda_v13/libggml-cuda.so"
  putso "$d/lib/ollama/cuda_v13/libcudart.so.13"
  putso "$d/lib/ollama/cuda_v13/libnvfatbin.so.13"
  putso "$d/lib/ollama/vulkan/libggml-vulkan.so"
  echo "fake license" >"$d/lib/ollama/LLAMA_CPP_LICENSE"
  mkrunner "$d/lib/ollama/llama-server"
}

base_tree "$W/base-amd64" libggml-cpu-x64.so
base_tree "$W/base-arm64" libggml-cpu-arm64.so

R="$W/rocm"
mkdir -p "$R/lib/ollama/rocm_v7_1" "$R/lib/ollama/rocm_v7_2"
putbadrocm "$R/lib/ollama/rocm_v7_1/libggml-rocm.so"
putso "$R/lib/ollama/rocm_v7_2/libggml-rocm.so"
putso "$R/lib/ollama/rocm_v7_1/amdhipblas.so"
M="$W/mlx"
mkdir -p "$M/lib/ollama/mlx"
putso "$M/lib/ollama/mlx/libggml-mlx.so"
putso "$M/lib/ollama/mlx/libmlx.so"
J6="$W/jetpack6"
mkdir -p "$J6/lib/ollama/cuda_jetpack6"
putso "$J6/lib/ollama/cuda_jetpack6/libggml-cuda.so"
J5="$W/jetpack5"
mkdir -p "$J5/lib/ollama/cuda_jetpack5"
putso "$J5/lib/ollama/cuda_jetpack5/libggml-cuda.so"

mkdir -p "$S"
tar --zstd -cf "$S/ollama-linux-amd64.tar.zst" -C "$W/base-amd64" bin lib
tar --zstd -cf "$S/ollama-linux-arm64.tar.zst" -C "$W/base-arm64" bin lib
tar --zstd -cf "$S/ollama-linux-amd64-rocm.tar.zst" -C "$R" lib
tar --zstd -cf "$S/ollama-linux-amd64-mlx.tar.zst" -C "$M" lib
tar --zstd -cf "$S/ollama-linux-arm64-jetpack6.tar.zst" -C "$J6" lib
tar --zstd -cf "$S/ollama-linux-arm64-jetpack5.tar.zst" -C "$J5" lib

# Auxiliary files (faked, except NOTICE, GCC/ROCm/MLX license texts and service).
printf 'MIT License (fake for testing)\n' >"$S/LICENSE"
printf '# Ollama (fake README for testing)\n' >"$S/README.md"
printf '%%PDF-1.4 fake EULA for testing\n' >"$S/NVIDIA-CUDA-EULA.pdf"
cp -f "$repo_root/licenses/NOTICE" "$S/NOTICE"
MANIFEST="$repo_root/licenses/variants.conf"
while IFS=$'\t' read -r pattern _license files; do
  case "$pattern" in "" | "#"*) continue ;; esac
  for f in $files; do
    if [ ! -e "$S/$f" ] && [ -f "$repo_root/licenses/$f" ]; then
      cp -f "$repo_root/licenses/$f" "$S/$f"
    fi
  done
done <"$MANIFEST"
cp -f "$repo_root/ollama.service" "$S/ollama.service"
