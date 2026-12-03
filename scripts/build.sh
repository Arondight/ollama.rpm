#!/usr/bin/env bash
# build.sh — single entry point for building Ollama RPMs locally (any distro
# that has rpmbuild) or from CI. It discovers/fetches only the sources needed
# for the chosen architecture and variants, renders a spec, and runs rpmbuild.
#
# The spec uses a generic Release (no dist tag), so the resulting RPM is not
# tied to the distro that built it; any distro with rpmbuild can build it.
# --rebuild can rebuild an SRPM in another environment when needed.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
# shellcheck source=lib.sh disable=SC1091
source "$SCRIPT_DIR/lib.sh"

usage() {
  cat <<'EOF'
build.sh — build Ollama RPMs (base + optional GPU-backend supplements).

USAGE
  build.sh [OPTIONS] [VERSION]
  build.sh --rebuild <SRPM> [OPTIONS]

  VERSION is the upstream Ollama version, with or without a leading "v".
  If omitted, the latest upstream release is used. Not needed with --rebuild.

OPTIONS
  -a, --arch ARCH      Source architecture to build: amd64, arm64, or all.
                       Default: auto-detected from the host (x86_64 -> amd64,
                       aarch64 -> arm64). Use "all" to reference every arch's
                       sources (the "one SRPM builds everything" mode); pair it
                       with --srpm-only to produce a portable SRPM.
  -V, --variants LIST  Which GPU supplements to include: a comma-separated list
                       (e.g. rocm,mlx), "none" for base only, or "all" (default)
                       for every supplement available for the chosen arch.
      --base-only      Shorthand for --variants none (base tarball only; it
                       still includes the upstream GPU runtime because there is
                       no CPU-only tarball).
  -t, --topdir DIR     rpmbuild top directory (default: ~/rpmbuild).
      --srpm-only      Only build the source RPM (rpmbuild -bs).
      --rpm-only       Only build binary RPMs (rpmbuild -bb).
      --rebuild SRPM   Rebuild binary RPMs from an existing SRPM instead of
                       fetching/generating. Useful for rebuilding the same SRPM
                       on another architecture. The target arch is the host's;
                       --arch/--variants are ignored.
      --no-fetch       Do not download anything; use sources already present.
  -h, --help           Show this help.

REQUIREMENTS
  rpmbuild, systemd-rpm-macros, zstd, tar, curl, jq, gawk, coreutils, findutils, grep, sed
  (RHEL/Fedora: dnf install rpm-build systemd-rpm-macros zstd curl jq gawk coreutils findutils grep sed)

EXAMPLES
  build.sh                                   # latest version, host arch, all variants
  build.sh <version>                         # a specific version
  build.sh --base-only <version>             # base tarball only (still includes GPU runtime)
  build.sh --variants rocm <version>         # base + ROCm supplement
  build.sh --arch arm64 <version>            # on an aarch64 host
  build.sh --arch all --srpm-only <version>  # full SRPM with every source
  build.sh --rebuild ollama-<version>-1.src.rpm
  build.sh --no-fetch <version>              # reuse sources already downloaded

NOTES
  * --base-only selects the upstream base tarball only. The base tarball still
    contains CPU and GPU runtime (CUDA; Vulkan on amd64); upstream does not
    publish a CPU-only tarball.
  * Only the tarballs for the selected arch/variants are downloaded, so you do
    not fetch architectures you do not need.
  * Supplement subpackages (ollama-rocm, ollama-mlx, ollama-jetpack6, ...) add
    optional vendor backends on top of the base ollama package and Require it.
    The base already contains CPU/CUDA/Vulkan where upstream ships it; --base-only
    is not a CPU-only build.
  * The package is unofficial and bundles proprietary GPU runtime libraries;
    see the NOTICE and NVIDIA EULA shipped with it.
EOF
}

# Fail fast when an explicitly requested supplement does not exist for the
# selected architecture(s), instead of silently building base only. "all",
# "none" and the empty default select everything/nothing and need no check.
validate_requested_variants() { # srcdir arch variants
  local srcdir="$1" arch="$2" variants="$3"
  case "$variants" in "" | all | none) return 0 ;; esac

  local archlist a bn v avail="," available=""
  if [ "$arch" = all ]; then archlist="amd64 arm64"; else archlist="$arch"; fi
  for a in $archlist; do
    while IFS= read -r bn; do
      v="${bn#ollama-linux-"$a"-}"
      v="${v%.tar.zst}"
      v="${v%.tgz}"
      case "$avail" in
        *",$v,"*) ;;
        *)
          avail+="$v,"
          available+=" $v"
          ;;
      esac
    done < <(SRCDIR="$srcdir" VARIANT_FILTER=all list_supps "$a")
  done

  local -a req
  IFS=',' read -ra req <<<"$variants"
  for v in "${req[@]}"; do
    [ -n "$v" ] || continue
    case "$avail" in
      *",$v,"*) ;;
      *) die "unknown variant '$v' for arch=$arch (available:${available:- none})" ;;
    esac
  done
}

main() {
  local arch=auto variants=all topdir="$HOME/rpmbuild" mode=ba
  local rebuild="" no_fetch=0 version=""

  # Normalize --opt=value into --opt value.
  local a args=()
  for a in "$@"; do
    case "$a" in
      --*=*) args+=("${a%%=*}" "${a#*=}") ;;
      *) args+=("$a") ;;
    esac
  done
  set -- "${args[@]}"

  while [ "$#" -gt 0 ]; do
    case "$1" in
      -a | --arch)
        arch="${2:?missing value for $1}"
        shift 2
        ;;
      -V | --variants)
        variants="${2:?missing value for $1}"
        shift 2
        ;;
      --base-only)
        variants=none
        shift
        ;;
      -t | --topdir)
        topdir="${2:?missing value for $1}"
        shift 2
        ;;
      --srpm-only)
        mode=bs
        shift
        ;;
      --rpm-only)
        mode=bb
        shift
        ;;
      --rebuild)
        rebuild="${2:?missing value for $1}"
        shift 2
        ;;
      --no-fetch)
        no_fetch=1
        shift
        ;;
      -h | --help)
        usage
        return 0
        ;;
      -*) die "unknown option: $1 (see --help)" ;;
      *)
        version="$1"
        shift
        ;;
    esac
  done

  need_cmd rpmbuild

  # --- rebuild an existing SRPM -------------------------------------------
  if [ -n "$rebuild" ]; then
    [ -f "$rebuild" ] || die "no such SRPM: $rebuild"
    info "Rebuilding $rebuild (topdir=$topdir)"
    rpmbuild --define "_topdir $topdir" --rebuild "$rebuild"
    info "Done"
    find "$topdir/RPMS" -name '*.rpm' -print
    return 0
  fi

  # --- resolve version and arch -------------------------------------------
  # --no-fetch promises not to touch the network, so do not ask GitHub for the
  # latest release: use the cache stamp written by fetch-sources.sh instead.
  if [ -z "$version" ] && [ "$no_fetch" = 1 ]; then
    local stamp="$topdir/SOURCES/.ollama-source-version"
    if [ -f "$stamp" ]; then
      version="$(cat "$stamp")"
      info "--no-fetch: using cached source version $version"
    else
      die "--no-fetch requires VERSION (no cache stamp in $topdir/SOURCES)"
    fi
  fi
  if [ -z "$version" ]; then
    need_cmd curl
    need_cmd jq
    version="$(latest_version)"
  fi
  version="${version#v}"
  valid_version "$version" || die "bad version: '$version' (expected digits and dots)"

  if [ "$arch" = auto ]; then
    arch="$(host_srcarch)" || die "unsupported host arch $(uname -m); specify --arch"
  fi
  is_archmode "$arch" || die "bad --arch: $arch"

  local srcdir="$topdir/SOURCES" spec="$topdir/SPECS/ollama.spec"
  mkdir -p "$srcdir" "$topdir/SPECS"

  info "version=$version arch=$arch variants=$variants mode=$mode topdir=$topdir"

  if [ "$no_fetch" = 0 ]; then
    "$SCRIPT_DIR/fetch-sources.sh" "$version" "$srcdir" "$arch" "$variants"
  else
    info "--no-fetch: using existing sources in $srcdir"
  fi

  validate_requested_variants "$srcdir" "$arch" "$variants"

  "$SCRIPT_DIR/gen-spec.sh" "$version" "$srcdir" "$spec" "$arch" "$variants"

  info "Running rpmbuild -$mode"
  rpmbuild --define "_topdir $topdir" "-$mode" "$spec"

  info "Done"
  if [ "$mode" != bs ]; then
    find "$topdir/RPMS" -name '*.rpm' -print
  fi
  if [ "$mode" != bb ]; then
    find "$topdir/SRPMS" -name '*.rpm' -print
  fi
}

main "$@"
