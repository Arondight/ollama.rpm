# ollama.rpm

Build Ollama RPM packages (base + GPU-backend supplements) for **Enterprise Linux 9 and 10** on **x86_64** and **aarch64**. The same scripts work standalone for local builds; released RPMs are also available from the GitHub Releases page.

## Install from a release

Download the RPMs and the matching `SHA256SUMS-<dist>-<arch>.txt` from the latest GitHub Release, verify the checksums, then install the base package:

```sh
sha256sum -c SHA256SUMS-el10-x86_64.txt
sudo dnf install ./ollama-X.Y.Z-1.el10.x86_64.rpm
```

Optional GPU-backend supplements are separate packages and require the base package:

```sh
sudo dnf install ./ollama-rocm-X.Y.Z-1.el10.x86_64.rpm
sudo dnf install ./ollama-mlx-X.Y.Z-1.el10.x86_64.rpm
sudo dnf install ./ollama-jetpack6-X.Y.Z-1.el10.x86_64.rpm
```

Use the `el9` packages on Enterprise Linux 9 and the `el10` packages on Enterprise Linux 10. Use `x86_64` or `aarch64` according to the target machine.

## Build locally

Requires `rpmbuild`, `zstd`, `tar`, `curl`, `jq`, `gawk`, `coreutils`, `findutils`, `grep`, and `sed` (RHEL/Fedora: `dnf install rpm-build zstd curl jq gawk coreutils findutils grep sed`). On minimal CentOS container images, `coreutils-single` and `curl-minimal` already provide the required commands; installing the full `coreutils`/`curl` packages there would force a conflicting replacement.

```sh
scripts/build.sh --help                 # full option reference
scripts/build.sh                        # latest version, host arch, all variants
scripts/build.sh 0.40.19                # a specific version
scripts/build.sh --base-only            # CPU/base package only (no GPU extras)
scripts/build.sh --variants rocm,mlx    # selected supplements
scripts/build.sh --arch arm64           # on an aarch64 host
scripts/build.sh --no-fetch 0.40.19     # reuse sources already downloaded
scripts/build.sh --dist .el9            # force an el9 dist tag
```

The resulting RPMs are written under `~/rpmbuild/RPMS/` (or the directory passed via `--topdir`). The build script prints the generated paths when it finishes. The dist tag comes from the host RPM macros; use `--dist` to override it, for example `--dist .el9`.

Only the sources needed for the selected architecture and variants are downloaded. `--arch` selects `amd64`, `arm64`, or `all`; `--variants` selects supplements, and `--base-only` fetches only the base tarball. `--no-fetch` never touches the network and, when `VERSION` is omitted, reads the version stamp in `SOURCES`.

### SRPM workflow

```sh
# One SRPM with every source (all arches + variants):
scripts/build.sh --arch all --srpm-only 0.40.19

# Rebuild it on any target distro/arch:
scripts/build.sh --rebuild ~/rpmbuild/SRPMS/ollama-0.40.19-1.*.src.rpm
scripts/build.sh --rebuild ollama-0.40.19-1.src.rpm --dist .el9
```

## Packages

- **`ollama`** contains `bin/ollama`, the CPU/CUDA/Vulkan runtime under `/usr/lib/ollama`, the systemd unit, and the license/doc files.
- **`ollama-rocm`**, **`ollama-mlx`**, **`ollama-jetpack5`**, and **`ollama-jetpack6`** are GPU-backend supplements. They add files under `/usr/lib/ollama` and require the base package.
- A supplement is unpacked into its own staging directory and only its new files are added; the base package always keeps its original content.
- `libnvfatbin` is excluded from the base package and every supplement because it is not redistributable under the NVIDIA CUDA EULA.
- Downloading verifies the upstream `sha256sum.txt` when it is available. A checksum mismatch is re-downloaded; if upstream omits the checksum file, a warning is printed and the build continues.
- rpmbuild's strip/comment-note post-processing is disabled so the bundled proprietary libraries are not rewritten. The upstream prebuilt binaries are otherwise unchanged apart from documented RUNPATH normalization.

## systemd service

The package installs `/usr/lib/systemd/system/ollama.service`. It is **not enabled or started by default**; you manage it:

```sh
sudo systemctl enable --now ollama
```

The service runs as **root** by default but keeps mutable state out of `/root`: `StateDirectory=ollama` creates `/var/lib/ollama` with mode `0750`, `HOME` points to `/var/lib/ollama`, and `OLLAMA_MODELS` points to `/var/lib/ollama/.ollama/models`.

On upgrade, a running service is restarted onto the new binary and your enablement and `/etc/systemd/system/ollama.service.d/` drop-ins are preserved. On removal the service is stopped and disabled, while `/var/lib/ollama` and the drop-ins are preserved.

## Licensing

This is an **unofficial** community package, not affiliated with or endorsed by Ollama, Inc., NVIDIA Corporation, or Advanced Micro Devices, Inc.

Ollama itself is MIT-licensed. The packages also bundle proprietary NVIDIA CUDA/cuDNN libraries and third-party ROCm/MLX/Go components under their own licenses. See `licenses/NOTICE` and the other files under `licenses/`; after installation, license texts are under `/usr/share/licenses/ollama*/` and the NOTICE is under `/usr/share/doc/ollama/NOTICE`.

If any license identification or notice is incomplete or inconsistent, the applicable upstream terms control; please report the discrepancy so the package metadata can be corrected. This is not legal advice.

The RPMs are not GPG-signed; the attached `SHA256SUMS-*.txt` files provide integrity checking only.
