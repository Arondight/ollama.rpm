#!/usr/bin/env bash
# tests/run.sh — offline end-to-end test of the packaging logic using fake sources.
# Verifies: base + supplement subpackages, file partitioning, nvfatbin exclusion
# (base and supplements), directory ownership, NVIDIA byte-identity, RUNPATH
# patch, service + license packaging, single-SRPM rebuild, base-only, the
# --no-fetch cache stamp, and cache/checksum helpers.
# Requires: rpmbuild, rpm/rpm2cpio, gcc, binutils, zstd, tar, cpio (no network).
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
repo_root="$(cd "$SCRIPT_DIR/.." && pwd)"
case "$(uname -m)" in
  x86_64) hostarch=amd64 ;;
  aarch64) hostarch=arm64 ;;
  *)
    echo "unsupported host arch: $(uname -m)" >&2
    exit 1
    ;;
esac

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}
ok() { echo "  ok: $*"; }

has() { rpm -qlp "$1" | grep -q "$2"; } # rpm, pattern

echo "== preparing fake sources =="
bash "$SCRIPT_DIR/mkfake.sh" "$WORK/src"
if tar --zstd -tf "$WORK/src/ollama-linux-arm64.tar.zst" | grep -q '/vulkan/'; then
  fail "arm64 fixture must not contain Vulkan (upstream ships it on amd64 only)"
fi

echo "== build base + supplements (host arch) =="
mkdir -p "$WORK/full/SOURCES"
cp "$WORK/src/"* "$WORK/full/SOURCES/"
bash "$repo_root/scripts/build.sh" --no-fetch --topdir "$WORK/full" 0.0.0 >/dev/null 2>&1 ||
  fail "full build failed"
base_rpm=$(find "$WORK/full/RPMS" -name 'ollama-0.0.0-*.rpm' -print -quit)
rocm_rpm=$(find "$WORK/full/RPMS" -name 'ollama-rocm-0.0.0-*.rpm' -print -quit)
mlx_rpm=$(find "$WORK/full/RPMS" -name 'ollama-mlx-0.0.0-*.rpm' -print -quit)
[ -n "$base_rpm" ] || fail "base RPM missing"
[ -n "$rocm_rpm" ] || fail "rocm subpackage missing"
[ -n "$mlx_rpm" ] || fail "mlx subpackage missing"
ok "base + rocm/mlx subpackages built"

echo "== generic package metadata =="
[ "$(rpm -qp --qf '%{RELEASE}' "$base_rpm")" = "1" ] ||
  fail "base package must use generic Release 1"
rpm -qp --requires "$base_rpm" | grep -qx 'libstdc++.so.6()(64bit)' ||
  fail "base package must require libstdc++ by soname"
rpm -qp --requires "$base_rpm" | grep -qx 'libgcc_s.so.1()(64bit)' ||
  fail "base package must require libgcc_s by soname"
if [ "$hostarch" = amd64 ]; then
  rpm -qp --requires "$base_rpm" | grep -qx 'libvulkan.so.1()(64bit)' ||
    fail "amd64 base package must require the Vulkan loader by soname"
else
  if rpm -qp --requires "$base_rpm" | grep -qx 'libvulkan.so.1()(64bit)'; then
    fail "arm64 base package must not require Vulkan"
  fi
fi
if rpm -qp --requires "$base_rpm" | grep -qxE 'libstdc\+\+|libgcc|vulkan-loader'; then
  fail "base package must not use distro-specific dependency names"
fi
ok "generic release and portable soname requirements"

echo "== variant manifest licenses =="
bash "$repo_root/scripts/gen-spec.sh" 0.0.0 "$WORK/src" "$WORK/arm.spec" arm64 all >/dev/null 2>&1 ||
  fail "arm64 gen-spec failed"
grep -q '^%package jetpack6$' "$WORK/arm.spec" || fail "jetpack6 subpackage missing"
grep -q '^License: MIT AND LicenseRef-NVIDIA-CUDA-EULA$' "$WORK/arm.spec" ||
  fail "jetpack license expression is wrong"
grep -q '^%license LICENSE NVIDIA-CUDA-EULA.pdf$' "$WORK/arm.spec" ||
  fail "jetpack license files are wrong"
ok "variant manifest supplies jetpack license fields"

echo "== unknown variant is rejected =="
mkdir -p "$WORK/unk/SOURCES" "$WORK/unk-src/lib/ollama/xxy"
cp "$WORK/src/"* "$WORK/unk/SOURCES/"
printf 'future backend\n' >"$WORK/unk-src/lib/ollama/xxy/libfuture.so"
tar --zstd -cf "$WORK/unk/SOURCES/ollama-linux-$hostarch-xxy.tar.zst" -C "$WORK/unk-src" lib
if bash "$repo_root/scripts/build.sh" --no-fetch --topdir "$WORK/unk" 0.0.0 >"$WORK/unk.out" 2>"$WORK/unk.err"; then
  fail "unknown variant xxy should be rejected"
fi
grep -q "unknown supplement variant 'xxy'" "$WORK/unk.err" ||
  fail "unknown variant was not rejected with a clear manifest message"
ok "unknown variants fail with a manifest error"

echo "== invalid --variants filter is rejected =="
if [ "$hostarch" = amd64 ]; then goodvar=rocm; else goodvar=jetpack6; fi
mkdir -p "$WORK/badvar/SOURCES"
cp "$WORK/src/"* "$WORK/badvar/SOURCES/"
if bash "$repo_root/scripts/build.sh" --no-fetch --variants nonexistent --topdir "$WORK/badvar" 0.0.0 >"$WORK/badvar.out" 2>"$WORK/badvar.err"; then
  fail "unknown --variants value should be rejected"
fi
grep -q "unknown variant 'nonexistent'" "$WORK/badvar.err" ||
  fail "unknown --variants value was not rejected with a clear message"
if bash "$repo_root/scripts/build.sh" --no-fetch --variants "$goodvar,nonexistent" --topdir "$WORK/badvar" 0.0.0 >"$WORK/badvar2.out" 2>"$WORK/badvar2.err"; then
  fail "partially unknown --variants value should be rejected"
fi
grep -q "unknown variant 'nonexistent'" "$WORK/badvar2.err" ||
  fail "mixed valid/invalid --variants was not rejected clearly"
ok "invalid --variants rejected with a clear message"

echo "== explicit valid --variants builds that supplement =="
mkdir -p "$WORK/onevar/SOURCES"
cp "$WORK/src/"* "$WORK/onevar/SOURCES/"
bash "$repo_root/scripts/build.sh" --no-fetch --variants "$goodvar" --topdir "$WORK/onevar" 0.0.0 >/dev/null 2>&1 ||
  fail "explicit valid --variants $goodvar build failed"
[ -n "$(find "$WORK/onevar/RPMS" -name "ollama-$goodvar-0.0.0-*.rpm" -print -quit)" ] ||
  fail "explicit --variants did not build the $goodvar supplement"
ok "explicit valid --variants builds the requested supplement"

grep -qF -- ' - 0.0.0-1' "$WORK/full/SPECS/ollama.spec" ||
  fail "generated spec has no current changelog entry"
grep -qF -- '- Build with Ollama v0.0.0' "$WORK/full/SPECS/ollama.spec" ||
  fail "generated changelog wording is wrong"
grep -qF -- 'github-actions[bot] <41898282+github-actions[bot]@users.noreply.github.com> - 0.0.0-1' \
  "$WORK/full/SPECS/ollama.spec" || fail "generated changelog bot identity is wrong"
ok "generated spec includes the current changelog entry"
has "$base_rpm" 'systemd/system/ollama.service' || fail "service not packaged"
grep -qx 'StateDirectory=ollama' "$repo_root/ollama.service" ||
  fail "unit does not declare StateDirectory=ollama"
grep -qx 'StateDirectoryMode=0750' "$repo_root/ollama.service" ||
  fail "unit does not set StateDirectoryMode=0750"
grep -qx 'Environment="HOME=/var/lib/ollama"' "$repo_root/ollama.service" ||
  fail "unit HOME is not /var/lib/ollama"
grep -qx 'Environment="OLLAMA_MODELS=/var/lib/ollama/.ollama/models"' "$repo_root/ollama.service" ||
  fail "unit OLLAMA_MODELS is not /var/lib/ollama/.ollama/models"
ok "unit keeps state under /var/lib/ollama"
has "$base_rpm" 'NVIDIA-CUDA-EULA.pdf' || fail "EULA not packaged"
has "$base_rpm" 'licenses/ollama/LICENSE' || fail "LICENSE not packaged"
has "$base_rpm" 'licenses/ollama/GPL-3.0.txt' || fail "GPL text not packaged"
has "$base_rpm" 'licenses/ollama/GCC-RUNTIME-LIBRARY-EXCEPTION.txt' || fail "GCC exception text not packaged"
ok "license/doc files packaged"
has "$rocm_rpm" 'licenses/ollama-rocm/ROCM-LICENSES.txt' || fail "ROCm license file not packaged"
has "$rocm_rpm" 'licenses/ollama-rocm/LICENSE' || fail "ROCm MIT license text not packaged"
has "$mlx_rpm" 'licenses/ollama-mlx/MLX-LICENSES.txt' || fail "MLX license file not packaged"
has "$mlx_rpm" 'licenses/ollama-mlx/LICENSE' || fail "MLX MIT license text not packaged"
has "$mlx_rpm" 'licenses/ollama-mlx/NVIDIA-cuDNN-SLA.txt' || fail "cuDNN SLA not packaged"
has "$mlx_rpm" 'licenses/ollama-mlx/NVIDIA-CUDA-EULA.pdf' || fail "MLX CUDA EULA not packaged"
rpm -qp --qf '%{LICENSE}' "$rocm_rpm" | grep -q 'LGPL-3.0-or-later' ||
  fail "ROCm license expression is missing LGPL"
rpm -qp --qf '%{LICENSE}' "$mlx_rpm" | grep -q 'LicenseRef-NVIDIA-cuDNN-SLA' ||
  fail "MLX license expression is missing the cuDNN SLA"
ok "supplement license files and expressions packaged"
if has "$base_rpm" 'nvfatbin'; then fail "nvfatbin should be excluded"; fi
ok "nvfatbin excluded"
if has "$base_rpm" 'rocm_v7'; then fail "base must not own supplement files"; fi
ok "base does not leak supplement files"
has "$rocm_rpm" 'rocm_v7_1/libggml-rocm.so' || fail "rocm files missing"
ok "rocm subpackage owns its files"
rpm -qp --requires "$rocm_rpm" | grep -q '^ollama = ' || fail "rocm must Require base"
ok "supplement Requires base"

echo "== packages own their nested directories =="
owns_dir() { # rpm dir
  rpm -qp --dump "$1" | awk -v d="$2" '$5=="040755" && $1==d{found=1} END{exit !found}'
}
for d in cuda_v12 cuda_v13; do
  owns_dir "$base_rpm" "/usr/lib/ollama/$d" || fail "base does not own /usr/lib/ollama/$d"
done
if [ "$hostarch" = amd64 ]; then
  owns_dir "$base_rpm" "/usr/lib/ollama/vulkan" || fail "base does not own /usr/lib/ollama/vulkan"
fi
for d in rocm_v7_1 rocm_v7_2; do
  owns_dir "$rocm_rpm" "/usr/lib/ollama/$d" || fail "rocm does not own /usr/lib/ollama/$d"
done
ok "nested directories are owned by their packages"

echo "== RUNPATH patch (explicit) =="
mkdir -p "$WORK/rpx"
(cd "$WORK/rpx" && rpm2cpio "$base_rpm" | cpio -idm --quiet)
if readelf -d "$WORK/rpx/usr/lib/ollama/cuda_v13/libggml-cuda.so" | grep -E 'RPATH|RUNPATH' | grep -q 'llama-server-cpu'; then
  fail "RUNPATH still contains the upstream build path"
fi
ok "RUNPATH build path removed"

mkdir -p "$WORK/rpx-rocm"
(cd "$WORK/rpx-rocm" && rpm2cpio "$rocm_rpm" | cpio -idm --quiet)
if readelf -d "$WORK/rpx-rocm/usr/lib/ollama/rocm_v7_1/libggml-rocm.so" |
  grep -E 'RPATH|RUNPATH' | grep -q '/opt/rocm'; then
  fail "ROCm RUNPATH still contains the upstream build path"
fi
ok "ROCm RUNPATH build path removed"
grep -q '^StateDirectory=ollama$' "$WORK/rpx/usr/lib/systemd/system/ollama.service" ||
  fail "packaged unit does not use StateDirectory"
grep -q '^Environment="OLLAMA_MODELS=/var/lib/ollama/.ollama/models"$' "$WORK/rpx/usr/lib/systemd/system/ollama.service" ||
  fail "packaged unit model path is wrong"
ok "packaged unit keeps state under /var/lib/ollama"

echo "== bundled NVIDIA files stay byte-identical =="
tar_hash=$(tar --zstd -xOf "$WORK/src/ollama-linux-$hostarch.tar.zst" lib/ollama/cuda_v12/libcudart.so.12 |
  sha256sum | cut -d' ' -f1)
rpm_hash=$(sha256sum "$WORK/rpx/usr/lib/ollama/cuda_v12/libcudart.so.12" | cut -d' ' -f1)
[ "$tar_hash" = "$rpm_hash" ] || fail "rpmbuild post-processing modified an NVIDIA library"
ok "NVIDIA library content preserved"

echo "== single all-arch SRPM, then rebuild =="
mkdir -p "$WORK/all/SOURCES"
cp "$WORK/src/"* "$WORK/all/SOURCES/"
bash "$repo_root/scripts/build.sh" --arch all --srpm-only --no-fetch --topdir "$WORK/all" 0.0.0 >/dev/null 2>&1 ||
  fail "SRPM build failed"
srpm=$(find "$WORK/all/SRPMS" -name '*.src.rpm' -print -quit)
[ -n "$srpm" ] || fail "SRPM missing"
rpm -qlp "$srpm" | grep -q 'ollama-linux-arm64.tar.zst' || fail "SRPM must contain all tarballs"
rpm -qlp "$srpm" | grep -q 'ollama.service' || fail "SRPM must contain service"
ok "SRPM contains all sources + service"
bash "$repo_root/scripts/build.sh" --rebuild "$srpm" --topdir "$WORK/rb" >/dev/null 2>&1 ||
  fail "rebuild failed"
[ -n "$(find "$WORK/rb/RPMS" -name 'ollama-rocm-0.0.0-*.rpm')" ] || fail "rebuild lost subpackages"
ok "rebuild from single SRPM reproduces subpackages"

echo "== base-only build =="
mkdir -p "$WORK/bo/SOURCES"
cp "$WORK/src/"* "$WORK/bo/SOURCES/"
bash "$repo_root/scripts/build.sh" --base-only --no-fetch --topdir "$WORK/bo" 0.0.0 >/dev/null 2>&1 ||
  fail "base-only build failed"
n=$(find "$WORK/bo/RPMS" -name '*.rpm' | wc -l)
[ "$n" -eq 1 ] || fail "base-only should produce exactly 1 binary RPM (got $n)"
ok "base-only produces a single package"

echo "== --no-fetch without VERSION uses the cache stamp =="
mkdir -p "$WORK/nf/SOURCES"
cp "$WORK/src/"* "$WORK/nf/SOURCES/"
printf '0.0.0\n' >"$WORK/nf/SOURCES/.ollama-source-version"
bash "$repo_root/scripts/build.sh" --no-fetch --base-only --topdir "$WORK/nf" >/dev/null 2>&1 ||
  fail "--no-fetch without VERSION failed despite a cache stamp"
[ -n "$(find "$WORK/nf/RPMS" -name 'ollama-0.0.0-*.rpm' -print -quit)" ] ||
  fail "no RPM built from the cached version"
ok "--no-fetch used the cached version"

echo "== redundant supplement is skipped gracefully (H1) =="
mkdir -p "$WORK/es/SOURCES" "$WORK/empty-src"
cp "$WORK/src/"* "$WORK/es/SOURCES/"
(cd "$WORK/empty-src" &&
  tar --zstd -xf "$WORK/src/ollama-linux-amd64.tar.zst" lib/ollama/libggml-base.so &&
  tar --zstd -cf "$WORK/es/SOURCES/ollama-linux-amd64-redundant.tar.zst" lib)
bash "$repo_root/scripts/build.sh" --no-fetch --topdir "$WORK/es" 0.0.0 >/dev/null 2>&1 ||
  fail "build crashed on a redundant supplement"
[ -n "$(find "$WORK/es/RPMS" -name 'ollama-0.0.0-*.rpm')" ] || fail "base missing"
[ -z "$(find "$WORK/es/RPMS" -name 'ollama-redundant-*')" ] || fail "redundant subpackage should be skipped"
ok "redundant supplement skipped without crashing"

echo "== supplement with libnvfatbin builds and excludes it =="
mkdir -p "$WORK/nv/SOURCES" "$WORK/nv-src/lib/ollama/nvtest"
cp "$WORK/src/"* "$WORK/nv/SOURCES/"
echo 'int nv_ok(void){return 0;}' >"$WORK/nv-src/nv.c"
gcc -shared -fPIC -o "$WORK/nv-src/lib/ollama/nvtest/libnvfatbin.so.12" "$WORK/nv-src/nv.c"
gcc -shared -fPIC -o "$WORK/nv-src/lib/ollama/nvtest/libnvtest.so" "$WORK/nv-src/nv.c"
tar --zstd -cf "$WORK/nv/SOURCES/ollama-linux-$hostarch-jetpack7.tar.zst" -C "$WORK/nv-src" lib
bash "$repo_root/scripts/build.sh" --no-fetch --topdir "$WORK/nv" 0.0.0 >/dev/null 2>&1 ||
  fail "supplement containing libnvfatbin failed to build"
nv_rpm=$(find "$WORK/nv/RPMS" -name 'ollama-jetpack7-0.0.0-*.rpm' -print -quit)
[ -n "$nv_rpm" ] || fail "jetpack7 test subpackage missing"
if has "$nv_rpm" 'nvfatbin'; then fail "supplement must not package libnvfatbin"; fi
has "$nv_rpm" 'nvtest/libnvtest.so' || fail "supplement lost its non-nvfatbin file"
ok "libnvfatbin excluded from supplement, other files kept"

echo "== supplement overwriting a base file must NOT pollute base =="
mkdir -p "$WORK/ow/SOURCES" "$WORK/ow-src/lib/ollama/overwriter"
cp "$WORK/src/"* "$WORK/ow/SOURCES/"
# Craft a supplement that re-ships a base file with DIFFERENT bytes, plus a new file.
echo 'int OVERWRITTEN_base(void){return 1;}' >"$WORK/ow-src/b.c"
gcc -shared -fPIC -o "$WORK/ow-src/lib/ollama/libggml-base.so" "$WORK/ow-src/b.c"
echo 'int overwriter_new(void){return 0;}' >"$WORK/ow-src/n.c"
gcc -shared -fPIC -o "$WORK/ow-src/lib/ollama/overwriter/libnew.so" "$WORK/ow-src/n.c"
tar --zstd -cf "$WORK/ow/SOURCES/ollama-linux-$hostarch-jetpack8.tar.zst" -C "$WORK/ow-src" lib
bash "$repo_root/scripts/build.sh" --no-fetch --topdir "$WORK/ow" 0.0.0 >/dev/null 2>&1 ||
  fail "overwrite build failed"
ow_base=$(find "$WORK/ow/RPMS" -name 'ollama-0.0.0-*.rpm' -print -quit)
mkdir -p "$WORK/ow-x"
(cd "$WORK/ow-x" && rpm2cpio "$ow_base" | cpio -idm --quiet)
# Byte-compare is unreliable (brp-strip rewrites the .so), so detect pollution by
# the supplement's unique symbol: base must NOT contain OVERWRITTEN_base.
if nm -D "$WORK/ow-x/usr/lib/ollama/libggml-base.so" 2>/dev/null | grep -q 'OVERWRITTEN_base'; then
  fail "base libggml-base.so was polluted by the supplement"
fi
ok "base content stays pure despite supplement overwrite"
ow_rpm=$(find "$WORK/ow/RPMS" -name 'ollama-jetpack8-*.rpm' -print -quit)
[ -n "$ow_rpm" ] || fail "jetpack8 test subpackage missing"
if has "$ow_rpm" 'libggml-base.so'; then fail "supplement must not re-ship a base-owned file"; fi
has "$ow_rpm" 'overwriter/libnew.so' || fail "supplement new file missing"
ok "supplement ships only its new file, no base-file conflict"

# Source the library to unit-test the cache helpers offline.
# shellcheck source=../scripts/lib.sh disable=SC1091
source "$repo_root/scripts/lib.sh"

echo "== version-aware cache invalidation (S1) =="
mkdir -p "$WORK/cache"
printf 'old' >"$WORK/cache/ollama-linux-amd64.tar.zst"
printf 'old-license' >"$WORK/cache/LICENSE"
printf '1.1.1' >"$WORK/cache/.ollama-source-version"
invalidate_stale_sources "$WORK/cache" "2.2.2"
[ ! -e "$WORK/cache/ollama-linux-amd64.tar.zst" ] || fail "version change must drop stale tarball"
[ ! -e "$WORK/cache/LICENSE" ] || fail "version change must drop stale LICENSE"
[ "$(cat "$WORK/cache/.ollama-source-version")" = "2.2.2" ] || fail "stamp must update"
printf 'new' >"$WORK/cache/ollama-linux-amd64.tar.zst"
invalidate_stale_sources "$WORK/cache" "2.2.2"
[ -e "$WORK/cache/ollama-linux-amd64.tar.zst" ] || fail "same version must keep cache"
ok "cache invalidated on version change, kept on same version"

echo "== failed download never becomes a cache (H2) =="
rm -f "$WORK/dl.bin" "$WORK/dl.bin.part"
if fetch_file "file:///nonexistent-ollama-src-$$" "$WORK/dl.bin" 2>/dev/null; then
  fail "fetch_file should fail for a missing source"
fi
[ ! -e "$WORK/dl.bin" ] || fail "failed download must not create the cache file"
ok "failed download leaves no usable cache (.part kept only for resume)"

echo "== fetch-sources rejects unknown variants =="
mkdir -p "$WORK/fakebin" "$WORK/fetch"
cat >"$WORK/fakebin/curl" <<'FAKECURL'
#!/bin/sh
cat <<'JSON'
{"assets":[{"name":"ollama-linux-amd64.tar.zst"},{"name":"ollama-linux-amd64-rocm.tar.zst"}]}
JSON
FAKECURL
chmod +x "$WORK/fakebin/curl"
if PATH="$WORK/fakebin:$PATH" bash "$repo_root/scripts/fetch-sources.sh" 9.9.9 "$WORK/fetch" amd64 nonexistent >"$WORK/fetch.out" 2>"$WORK/fetch.err"; then
  fail "fetch-sources accepted an unknown variant"
fi
grep -q "variant 'nonexistent' is not available" "$WORK/fetch.err" ||
  fail "fetch-sources did not reject an unknown variant clearly"
ok "fetch-sources rejects unknown variants before download"

echo "== release notes content =="
notes="$(bash "$repo_root/scripts/release-notes.sh" 0.0.0)"
grep -qF 'ollama-0.0.0-1.x86_64.rpm' <<<"$notes" ||
  fail "release notes do not name the generic x86_64 RPM"
grep -qF "sha256sum -c SHA256SUMS-\$(uname -m).txt" <<<"$notes" ||
  fail "release notes do not show checksum verification"
if grep -qE 'Enterprise Linux 9 and 10|SHA256SUMS-el|built natively in CI|validated against' <<<"$notes"; then
  fail "release notes still contain stale per-distro/build claims"
fi
base_license="$(awk -F': *' '/^License:/{print $2; exit}' "$repo_root/ollama.spec.in")"
[ -n "$base_license" ] || fail "could not read base license from spec"
grep -qF "$base_license" <<<"$notes" ||
  fail "release notes do not contain the spec's base license expression"
while IFS=$'\t' read -r pattern license _files; do
  case "$pattern" in "" | "#"*) continue ;; esac
  grep -qF "$license" <<<"$notes" ||
    fail "release notes do not contain manifest license for '$pattern'"
done <"$repo_root/variants.conf"
ok "release notes use generic package names and current install instructions"

echo "== checksum verification (sha256) =="
mkdir -p "$WORK/sum"
printf 'hello-ollama' >"$WORK/sum/ollama-linux-amd64.tar.zst"
h=$(sha256sum "$WORK/sum/ollama-linux-amd64.tar.zst" | awk '{print $1}')
printf '%s  ./ollama-linux-amd64.tar.zst\n' "$h" >"$WORK/sum/sha256sum.txt"
verify_checksum "$WORK/sum" "ollama-linux-amd64.tar.zst" || fail "valid checksum rejected"
printf 'corrupted' >"$WORK/sum/ollama-linux-amd64.tar.zst"
if verify_checksum "$WORK/sum" "ollama-linux-amd64.tar.zst"; then fail "corrupt file passed checksum"; fi
ok "checksum accepts good file, rejects corrupt"

echo "== persistent RPM changelog =="
cl="$WORK/changelog-test"
bash "$repo_root/scripts/record-changelog.sh" 9.9.9 "$cl" >/dev/null 2>&1 ||
  fail "record-changelog failed"
grep -qF -- ' - 9.9.9-1' "$cl" || fail "changelog entry missing version"
grep -qF -- 'github-actions[bot] <41898282+github-actions[bot]@users.noreply.github.com> - 9.9.9-1' \
  "$cl" || fail "changelog bot identity is wrong"
grep -qxF -- '- Build with Ollama v9.9.9' "$cl" || fail "changelog wording is wrong"
[ "$(stat -c '%a' "$cl")" = 644 ] || fail "changelog mode is not 0644"
before="$(sha256sum "$cl")"
bash "$repo_root/scripts/record-changelog.sh" 9.9.9 "$cl" >/dev/null 2>&1 ||
  fail "record-changelog retry failed"
[ "$before" = "$(sha256sum "$cl")" ] || fail "changelog rewrite is not idempotent"
bash "$repo_root/scripts/record-changelog.sh" 9.9.10 "$cl" >/dev/null 2>&1 ||
  fail "record-changelog prepend failed"
grep -qF -- ' - 9.9.10-1' "$cl" || fail "new changelog entry missing"
[ "$(head -1 "$cl")" = "$(grep -F -- ' - 9.9.10-1' "$cl")" ] ||
  fail "newest changelog entry is not first"
ok "changelog keeps history, prepends newest, and is idempotent"

echo
echo "ALL TESTS PASSED"
