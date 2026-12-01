#!/usr/bin/env bash
# gen-spec.sh — render a concrete ollama.spec from the source tarballs that are
# actually present in SOURCEDIR. Builds a base package plus one subpackage per
# GPU-backend supplement (rocm / mlx / jetpack*). File ownership is partitioned
# by diffing each supplement's file list against the base, so it works without
# hard-coding any backend directory names. Variant licenses and %license files
# come from licenses/variants.conf; unknown variants are rejected.
#
# ARCHMODE selects which architecture's sources are referenced (and therefore
# which tarballs must be present):
#   amd64 -> x86_64 only   arm64 -> aarch64 only   all -> both, %ifarch-gated
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh disable=SC1091
source "$SCRIPT_DIR/lib.sh"

usage() {
  cat <<'EOF'
usage: gen-spec.sh VERSION SOURCEDIR OUTPUT [ARCHMODE] [VARIANTS]
  VERSION    upstream version, e.g. 0.40.19
  SOURCEDIR  tarballs + LICENSE/README/EULA/NOTICE + license/service files
  OUTPUT     path of the spec file to write
  ARCHMODE   amd64 | arm64 | all   (default: all)
  VARIANTS   comma-separated supplements, "none", or empty/"all" (default: all)
EOF
}

# Supplement licenses and %license files are data-driven from
# licenses/variants.conf. Unknown variants are rejected: silently assuming the
# NVIDIA EULA for a new backend would produce incorrect package metadata.
variant_manifest() { # variant -> License<TAB>license files
  local variant="$1" pattern license files
  [ -n "${MANIFEST:-}" ] || die "variant manifest path is not set"
  while IFS=$'\t' read -r pattern license files; do
    case "$pattern" in "" | "#"*) continue ;; esac
    # Intentional glob from the manifest.
    # shellcheck disable=SC2254
    case "$variant" in
      $pattern)
        [ -n "$license" ] || die "empty License for variant pattern '$pattern'"
        [ -n "$files" ] || die "empty license file list for variant pattern '$pattern'"
        printf '%s\t%s\n' "$license" "$files"
        return 0
        ;;
    esac
  done <"$MANIFEST"
  return 1
}

manifest_license_files() {
  local pattern license files f
  while IFS=$'\t' read -r pattern license files; do
    case "$pattern" in "" | "#"*) continue ;; esac
    for f in $files; do printf '%s\n' "$f"; done
  done <"$MANIFEST" | sort -u
}

# Turn a file list (stdin) into the sorted directories containing those files,
# stopping at the package's top-level lib/ollama directory (owned explicitly).
parent_dirs() {
  awk -F/ '
    {
      p = $0
      sub(/\/[^\/]+$/, "", p)
      while (p != "lib/ollama" && p != "lib" && p != "") {
        print p
        sub(/\/[^\/]+$/, "", p)
      }
    }
  '
}

# Emit the dynamic spec blocks into $work, then inject them into the template.
generate() { # version out archmode
  local version="$1" out="$2" archmode="$3"
  local template arches multi arch b s variant n bn f license license_files manifest_line
  local -a aux_files=(
    LICENSE README.md NVIDIA-CUDA-EULA.pdf NVIDIA-cuDNN-SLA.txt NOTICE
    GPL-3.0.txt GCC-RUNTIME-LIBRARY-EXCEPTION.txt
    ROCM-LICENSES.txt MLX-LICENSES.txt ollama.service
  )
  local -a manifest_files=()
  local -A aux_seen=()
  template="$(repo_root)/ollama.spec.in"
  [ -f "$template" ] || die "missing template: $template"
  MANIFEST="$(repo_root)/licenses/variants.conf"
  [ -f "$MANIFEST" ] || die "missing variant manifest: $MANIFEST"

  if [ "$archmode" = "all" ]; then
    arches="amd64 arm64"
    multi=1
  else
    arches="$archmode"
    multi=0
  fi

  local work
  work="$(mktemp -d)"
  # Clean on any exit (including die), not just a normal return.
  # shellcheck disable=SC2064
  trap "rm -rf '$work'" EXIT

  # Merge manifest-referenced license files into the source list so a new
  # variant only needs a manifest line plus the vendored license text.
  while IFS= read -r f; do
    if [ -n "$f" ]; then manifest_files+=("$f"); fi
  done < <(manifest_license_files)
  for f in "${aux_files[@]}"; do aux_seen["$f"]=1; done
  for f in "${manifest_files[@]}"; do
    if [ -z "${aux_seen[$f]:-}" ]; then
      aux_files+=("$f")
      aux_seen["$f"]=1
    fi
  done
  : >"$work/copy-licenses"
  for f in "${manifest_files[@]}"; do
    printf 'cp -p %%{_sourcedir}/%s %s\n' "$f" "$f" >>"$work/copy-licenses"
  done

  # --- discover tarballs and assign Source numbers -------------------------
  declare -A srcnum=()
  declare -a tarballs=()
  n=0
  for arch in $arches; do
    b="$(base_name "$arch")"
    [ -f "$SRCDIR/$b" ] || die "missing base tarball for $arch in $SRCDIR"
    srcnum["$b"]=$n
    n=$((n + 1))
    tarballs+=("$b")
    while IFS= read -r s; do
      srcnum["$s"]=$n
      n=$((n + 1))
      tarballs+=("$s")
    done < <(list_supps "$arch")
  done
  for f in "${aux_files[@]}"; do
    [ -f "$SRCDIR/$f" ] || die "missing source file: $SRCDIR/$f"
    srcnum["$f"]=$n
    n=$((n + 1))
  done

  # --- Source lines --------------------------------------------------------
  : >"$work/sources"
  for bn in "${tarballs[@]}"; do
    printf 'Source%d:        %s\n' "${srcnum[$bn]}" "$bn" >>"$work/sources"
  done
  for f in "${aux_files[@]}"; do
    printf 'Source%d:        %s\n' "${srcnum[$f]}" "$f" >>"$work/sources"
  done

  # --- base file lists + directories per arch ------------------------------
  # rpm does not implicitly own parent directories, so list every directory
  # that holds a packaged file (the top-level lib/ollama is handled below).
  for arch in $arches; do
    b="$(base_name "$arch")"
    list_tar "$SRCDIR/$b" | grep '^lib/ollama' | grep -v '/$' | sort -u >"$work/base-$arch.paths"
    parent_dirs <"$work/base-$arch.paths" | sort -u >"$work/base-$arch.dirs"
  done

  # --- %prep extraction ----------------------------------------------------
  # Base extracts into the build tree; each supplement into its own supp-<variant>/
  # staging dir so it can never overwrite base content.
  : >"$work/prep"
  for arch in $arches; do
    if [ "$multi" = 1 ]; then echo "%ifarch $(rpmarch_of "$arch")" >>"$work/prep"; fi
    b="$(base_name "$arch")"
    extract_cmd "${srcnum[$b]}" "$b" >>"$work/prep"
    while IFS= read -r s; do
      variant="${s#ollama-linux-"$arch"-}"
      variant="${variant%.tar.zst}"
      variant="${variant%.tgz}"
      valid_variant "$variant" || die "unsafe supplement name: $variant"
      extract_supp_cmd "${srcnum[$s]}" "$s" "$variant" >>"$work/prep"
    done < <(list_supps "$arch")
    if [ "$multi" = 1 ]; then echo "%endif" >>"$work/prep"; fi
  done

  # --- main %files (base ownership) ---------------------------------------
  : >"$work/files"
  echo '%{_bindir}/ollama' >>"$work/files"
  for arch in $arches; do
    if [ "$multi" = 1 ]; then echo "%ifarch $(rpmarch_of "$arch")" >>"$work/files"; fi
    echo '%dir %{_prefix}/lib/ollama' >>"$work/files"
    if [ -s "$work/base-$arch.dirs" ]; then
      sed 's|^|%dir %{_prefix}/|' "$work/base-$arch.dirs" >>"$work/files"
    fi
    grep '^lib/ollama/' "$work/base-$arch.paths" |
      grep -v '/libnvfatbin\.so' |
      sed 's|^lib/ollama/|%{_prefix}/lib/ollama/|' >>"$work/files"
    if [ "$multi" = 1 ]; then echo "%endif" >>"$work/files"; fi
  done

  # --- supplement subpackages ---------------------------------------------
  : >"$work/subpkgs"
  : >"$work/install-supps"
  for arch in $arches; do
    while IFS= read -r s; do
      variant="${s#ollama-linux-"$arch"-}"
      variant="${variant%.tar.zst}"
      variant="${variant%.tgz}"
      valid_variant "$variant" || die "unsafe supplement name: $variant"
      list_tar "$SRCDIR/$s" | grep '^lib/ollama' | grep -v '/$' | sort -u >"$work/supp.paths"
      # Files this supplement adds beyond the base. `|| true` guards pipefail
      # when the diff is empty (a redundant supplement adds nothing). Apply the
      # same libnvfatbin compliance exclusion as the base: %install deletes the
      # file, so it must never appear in a subpackage %files list.
      comm -23 "$work/supp.paths" "$work/base-$arch.paths" |
        grep '^lib/ollama/' |
        grep -v '/libnvfatbin\.so' >"$work/added.paths" || true
      if [ ! -s "$work/added.paths" ]; then
        warn "supplement '$variant' adds no new files; skipping its subpackage"
        continue
      fi
      # Directories introduced by this supplement, excluding ones the base owns.
      parent_dirs <"$work/added.paths" | sort -u >"$work/added.dirs"
      comm -23 "$work/added.dirs" "$work/base-$arch.dirs" >"$work/supp.dirs" || true
      # %install: copy ONLY this supplement's new files from its own staging dir.
      # Shared paths stay base-owned with base content, so base is never polluted
      # and no two packages claim the same file.
      if [ "$multi" = 1 ]; then echo "%ifarch $(rpmarch_of "$arch")" >>"$work/install-supps"; fi
      # $PWD is emitted literally so the rpm scriptlet expands it at build time.
      # shellcheck disable=SC2016
      {
        echo "cat > $variant.newfiles <<'NEWFILES'"
        cat "$work/added.paths"
        echo "NEWFILES"
        printf 'tar -C supp-%s -cf "$PWD/%s.supp.tar" -T "$PWD/%s.newfiles"\n' "$variant" "$variant" "$variant"
        printf 'tar -C %%{buildroot}%%{_prefix} -xf "$PWD/%s.supp.tar"\n' "$variant"
      } >>"$work/install-supps"
      if [ "$multi" = 1 ]; then echo "%endif" >>"$work/install-supps"; fi
      if [ "$multi" = 1 ]; then echo "%ifarch $(rpmarch_of "$arch")" >>"$work/subpkgs"; fi
      if ! manifest_line="$(variant_manifest "$variant")"; then
        die "unknown supplement variant '$variant': add it to licenses/variants.conf"
      fi
      license="${manifest_line%%$'\t'*}"
      license_files="${manifest_line#*$'\t'}"
      {
        echo "%package $variant"
        echo "Summary: $variant GPU backend supplement for Ollama"
        echo "License: $license"
        echo "Requires: %{name} = %{version}-%{release}"
        echo "%description $variant"
        echo "$variant GPU backend supplement for Ollama. Adds the $variant runtime"
        echo "libraries under %{_prefix}/lib/ollama. Requires the base ollama package."
        echo "%files $variant"
        echo "%license $license_files"
      } >>"$work/subpkgs"
      if [ -s "$work/supp.dirs" ]; then
        sed 's|^|%dir %{_prefix}/|' "$work/supp.dirs" >>"$work/subpkgs"
      fi
      sed 's|^lib/ollama/|%{_prefix}/lib/ollama/|' "$work/added.paths" >>"$work/subpkgs"
      if [ "$multi" = 1 ]; then echo "%endif" >>"$work/subpkgs"; fi
    done < <(list_supps "$arch")
  done

  # --- changelog (persistent history; add current entry if missing) -------
  local changelog_src
  changelog_src="$(repo_root)/changelog"
  if changelog_has_version "$changelog_src" "$version"; then
    cp "$changelog_src" "$work/changelog"
  else
    {
      changelog_entry "$version"
      echo
      if [ -f "$changelog_src" ]; then cat "$changelog_src"; fi
    } >"$work/changelog"
  fi

  # --- ExclusiveArch -------------------------------------------------------
  local ea
  case "$archmode" in
    amd64) ea="x86_64" ;;
    arm64) ea="aarch64" ;;
    all) ea="x86_64 aarch64" ;;
  esac

  # --- inject dynamic blocks into the template ----------------------------
  awk -v work="$work" -v version="$version" -v ea="$ea" '
    function inject(f,   line) {
      while ((getline line < f) > 0) print line
      close(f)
    }
    /@SOURCES@/      { inject(work "/sources"); next }
    /@PREP_EXTRACT@/ { inject(work "/prep"); next }
    /@COPY_LICENSES@/ { inject(work "/copy-licenses"); next }
    /@INSTALL_SUPPS@/ { inject(work "/install-supps"); next }
    /@FILES@/        { inject(work "/files"); next }
    /@SUBPACKAGES@/  { inject(work "/subpkgs"); next }
    /@CHANGELOG@/    { inject(work "/changelog"); next }
    { gsub(/@VERSION@/, version); gsub(/@EXCLUSIVEARCH@/, ea); print }
  ' "$template" >"$out"

  info "wrote $out (archmode=$archmode, $n sources)"
}

main() {
  if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
    usage
    return 0
  fi
  [ "$#" -ge 3 ] || {
    usage >&2
    return 1
  }
  local version="$1" out="$3" archmode="${4:-all}"
  SRCDIR="$2"
  # Interface global consumed by lib.sh (variant_allowed).
  export VARIANT_FILTER="${5:-}"

  [[ "$version" =~ ^[0-9]+(\.[0-9]+)*$ ]] || die "bad version: $version"
  [ -d "$SRCDIR" ] || die "no such SOURCEDIR: $SRCDIR"
  is_archmode "$archmode" || die "bad ARCHMODE: $archmode"
  need_cmd tar
  need_cmd zstd

  generate "$version" "$out" "$archmode"
}

main "$@"
