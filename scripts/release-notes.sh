#!/usr/bin/env bash
# release-notes.sh — generate the GitHub Release body (Markdown) for a version.
# Kept out of the workflow so it can be run/reviewed standalone. Prints to
# stdout; redirect to a file and pass it to `gh release create --notes-file`.
# The release attaches RPM packages and checksum files only; official tarballs are linked.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
# shellcheck source=lib.sh disable=SC1091
source "$SCRIPT_DIR/lib.sh"

usage() {
  cat <<'EOF'
usage: release-notes.sh VERSION
Print the Markdown release body for VERSION to stdout.
EOF
}

base_license() {
  local spec
  spec="$(repo_root)/ollama.spec.in"
  [ -f "$spec" ] || die "missing spec template: $spec"
  awk -F': *' '/^License:/{print $2; exit}' "$spec"
}

supplement_license_list() {
  local manifest pattern license files
  manifest="$(repo_root)/variants.conf"
  [ -f "$manifest" ] || die "missing variant manifest: $manifest"
  while IFS=$'\t' read -r pattern license files; do
    case "$pattern" in "" | "#"*) continue ;; esac
    [ -n "$license" ] || die "empty License for pattern '$pattern'"
    [ -n "$files" ] || die "empty license file list for pattern '$pattern'"
    printf -- "  - \`%s\`: \`%s\`; ships: %s.\n" "$pattern" "$license" "$files"
  done <"$manifest"
}

main() {
  if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
    usage
    return 0
  fi
  [ "$#" -ge 1 ] || {
    usage >&2
    return 1
  }
  local version="${1#v}"
  valid_version "$version" || die "bad version: $version"
  local upstream="https://github.com/$UPSTREAM_REPO/releases/tag/v$version"
  local base_lic
  base_lic="$(base_license)"
  [ -n "$base_lic" ] || die "could not read base package License from ollama.spec.in"

  cat <<EOF
## Ollama v$version — RPM packages

Automatically built from the official [Ollama v$version]($upstream) release.

> **Unofficial** community packages — not affiliated with, endorsed by, or sponsored by Ollama, Inc. or NVIDIA Corporation.

### RPM packages (x86_64 and aarch64)

Generic binary RPM packages, not tied to a particular distribution release:

- \`ollama-$version-1.x86_64.rpm\` / \`ollama-$version-1.aarch64.rpm\`

The RPM packages target glibc 2.28+ RPM-based distributions and install with \`dnf\` or \`zypper\`.

GPU-backend supplements are packaged as subpackages that require the base package (e.g. \`ollama-rocm\`, \`ollama-mlx\`, \`ollama-jetpack6\`), where the corresponding official tarball exists for that architecture.

Checksums for every attached RPM are provided in \`SHA256SUMS-x86_64.txt\` and \`SHA256SUMS-aarch64.txt\`. Verify the download, then install the base package:

\`\`\`sh
sha256sum -c SHA256SUMS-\$(uname -m).txt
sudo dnf install ./ollama-$version-1.\$(uname -m).rpm
# openSUSE: sudo zypper install --allow-unsigned-rpm ./ollama-$version-1.\$(uname -m).rpm
\`\`\`

The RPM packages are unsigned. \`dnf\` accepts them with the default \`localpkg_gpgcheck=0\`; add \`--setopt=localpkg_gpgcheck=0\` if you have enabled local package GPG checking. \`zypper\` requires \`--allow-unsigned-rpm\` for unsigned local RPM packages.

For DEB-based distributions, see [ollama.deb](https://github.com/Arondight/ollama.deb).

Optional GPU-backend supplements (\`ollama-rocm\`, \`ollama-mlx\`, \`ollama-jetpack6\`) are separate packages; install the one matching your hardware with the same options.

### systemd service

The package ships \`/usr/lib/systemd/system/ollama.service\`. It is **not enabled or started automatically** — you manage it. The service runs as **root** by default but keeps mutable state in \`/var/lib/ollama\` (\`StateDirectory=ollama\`): models under \`/var/lib/ollama/.ollama/models\`, and Ollama's key/history/cache under \`/var/lib/ollama/.ollama\`. Use a drop-in to change \`User=\`/\`Environment=\` if desired:

\`\`\`sh
sudo systemctl enable --now ollama.service
\`\`\`

Drop-in overrides under \`/etc/systemd/system/ollama.service.d/\` are preserved across upgrades. If the service is running during an upgrade it is restarted onto the new binary; its enablement and your settings are never changed.

### Official binaries

This release attaches the **RPM packages and checksum files only**. The \`v$version\` tag points at the prepared changelog commit used to build these RPM packages. The official \`ollama-linux-*\` tarballs (base, ROCm, MLX and JetPack variants) are available from the upstream release linked above.

### Licensing / compliance notes

- Base package license expression: \`$base_lic\`. The bundled NVIDIA CUDA runtime libraries are proprietary and governed by the NVIDIA CUDA EULA (shipped as a license file inside the RPM); the Apache/BSD/ISC/GPL components retain their own terms.
- Supplement licenses (patterns from \`variants.conf\`):
$(supplement_license_list)
- cuDNN is not covered by the CUDA Toolkit EULA; see \`NOTICE\` for component-level details.
- \`libnvfatbin\` is excluded from the base package and every supplement: it is not listed as redistributable in the NVIDIA CUDA EULA (Attachment A).
- NVIDIA's libraries are left byte-for-byte unmodified. The usual rpmbuild strip and comment-note post-processing is disabled for this package so it cannot rewrite the bundled proprietary libraries; only the llama.cpp/ROCm build-host RUNPATH entries are normalized when present.
- **License precedence:** this is an unofficial redistribution of upstream Ollama binaries and their bundled third-party components. The authoritative terms are those published by the upstream Ollama project for its own code and by each bundled component's copyright holder for that component. If any identification or notice here is incomplete or inconsistent, the applicable upstream license terms control; please report discrepancies so the package metadata can be corrected. This does not transfer, limit, or waive any license obligations.
- See the \`NOTICE\` file in the package for full details.

EOF
}

main "$@"
