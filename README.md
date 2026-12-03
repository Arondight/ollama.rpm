# ollama.rpm

Build **generic Ollama RPM packages** for **x86_64** and **aarch64**. The published packages target glibc 2.28+ RPM-based distributions and can be installed with `dnf` or `zypper`. You can use the scripts for local builds, or install the RPMs published on the GitHub Releases page.

## Compatibility

The packages target glibc 2.28+ RPM-based distributions. Library dependencies are expressed as sonames rather than distro-specific package names, so the same RPM can be installed with `dnf` or `zypper` across glibc-based RPM distributions. Arm64 packages use the same spec.

## Install a released package

Download the RPMs and the matching `SHA256SUMS-<arch>.txt` from the latest GitHub Release, verify the checksums, then install the base package:

```sh
sha256sum -c SHA256SUMS-<arch>.txt
sudo dnf install --setopt=localpkg_gpgcheck=0 ./ollama-<version>-1.<arch>.rpm
```

Optional GPU-backend supplements are separate packages and require the base package:

```sh
sudo dnf install --setopt=localpkg_gpgcheck=0 ./ollama-rocm-<version>-1.x86_64.rpm
sudo dnf install --setopt=localpkg_gpgcheck=0 ./ollama-mlx-<version>-1.x86_64.rpm
sudo dnf install --setopt=localpkg_gpgcheck=0 ./ollama-jetpack6-<version>-1.aarch64.rpm
```

Here, `<arch>` means `x86_64` or `aarch64`. Replace each placeholder with the value for your target machine and release. On openSUSE, use `sudo zypper install --allow-unsigned-rpm` instead of `dnf install --setopt=localpkg_gpgcheck=0`.

The package uses a generic release (no distro suffix), and its library dependencies are expressed as sonames rather than distro-specific package names. The systemd unit still requires `systemd`. It does not support EL7 (glibc 2.17) or non-glibc distributions.

`localpkg_gpgcheck=0` is the setting that covers a local RPM file. On DNF 4, `--nogpgcheck` alone only covers repository packages.

### Which package should I install?

- **`ollama`** is the required base package. On amd64 it includes the CPU, CUDA 12/13, and Vulkan runtime; on arm64 it includes the CPU and CUDA 12/13 runtime. Upstream does not publish a CPU-only base package.
- **`ollama-rocm`** is for AMD GPUs with the ROCm v7 driver. Install it alongside `ollama` when upstream publishes a ROCm asset for your architecture; current releases provide it for amd64 only. It bundles the ROCm runtime, not the driver.
- **`ollama-mlx`** adds the optional MLX engine for safetensor-based models. Install it alongside `ollama` when upstream publishes an MLX asset for your architecture; current releases provide it for amd64 with CUDA 13. Upstream `install.sh` does not install it automatically, and the MLX libraries under `/usr/lib/ollama/mlx_*` are detected automatically by `ollama`.
- **`ollama-jetpack6`** is for NVIDIA Jetson systems running JetPack 6 / L4T R36. Install it alongside `ollama` on arm64; it adds the CUDA 12.6 `cuda_jetpack6` backend.
- **`ollama-jetpack5`** is for older Jetson systems and is only available when upstream still publishes a JetPack5 asset.

The base package includes CUDA runtime libraries but not the NVIDIA driver, so install the driver separately. Vulkan on amd64 also needs the system Vulkan loader and a Vulkan-capable driver.

The upstream `install.sh` installs the base package, then adds the ROCm asset on AMD systems or the JetPack6 asset on Jetson R36. It does not install MLX automatically.

## Build locally

You need `rpmbuild`, `systemd-rpm-macros`, `zstd`, `tar`, `curl`, `jq`, `gawk`, `coreutils`, `findutils`, `grep`, and `sed`. On RHEL/Fedora, install them with `dnf install rpm-build systemd-rpm-macros zstd curl jq gawk coreutils findutils grep sed`. On minimal CentOS container images, `coreutils-single` and a curl provider (`curl-minimal` on Stream 9, `curl` on Stream 10) already supply the needed commands; installing the full `coreutils` package there would force a conflicting replacement with `coreutils-single`.

```sh
scripts/build.sh                        # latest version, host architecture, all variants
scripts/build.sh <version>              # a specific version
scripts/build.sh --base-only            # base tarball only
scripts/build.sh --variants rocm,mlx    # selected supplements
scripts/build.sh --arch arm64           # on an aarch64 host
scripts/build.sh --no-fetch <version>   # reuse sources already downloaded
scripts/build.sh --help                 # full option reference
```

The RPMs are written under `~/rpmbuild/RPMS/`, or under the directory passed with `--topdir`. The build script prints the resulting paths when it finishes. Packages use the generic release `1` with no dist tag, regardless of the build host.

Only the sources needed for the selected architecture and variants are downloaded. `--arch` selects `amd64`, `arm64`, or `all`; `--variants` selects supplements; `--base-only` uses only the base tarball.

`--base-only` is not a CPU-only build. The upstream base tarball still contains the GPU runtime (CUDA, plus Vulkan on amd64), and upstream does not publish a CPU-only variant.

`--no-fetch` never touches the network. When `<version>` is omitted, it reads the version stamp in `SOURCES`.

### SRPM workflow

```sh
# One SRPM with every source (all architectures and variants):
scripts/build.sh --arch all --srpm-only <version>

# Rebuild it on any target architecture:
scripts/build.sh --rebuild ~/rpmbuild/SRPMS/ollama-<version>-1.*.src.rpm
scripts/build.sh --rebuild ollama-<version>-1.src.rpm
```

## Packages

- **`ollama`** is the required base package. It contains `bin/ollama`, the CPU and upstream GPU runtime under `/usr/lib/ollama` (CUDA; Vulkan on amd64), the systemd unit, and the license and documentation files.
- **`ollama-rocm`**, **`ollama-mlx`**, **`ollama-jetpack5`**, and **`ollama-jetpack6`** are optional GPU-backend supplements. They add files under `/usr/lib/ollama` and require the base package.
- Supplements are additive: they contribute only their own new files, and the base package keeps its original content.
- `libnvfatbin` is excluded from the base package and from every supplement because it is not redistributable under the NVIDIA CUDA EULA.
- The build verifies the upstream `sha256sum.txt` when it is available. A mismatch triggers a fresh download; if upstream omits the checksum file, the build prints a warning and continues.
- rpmbuild's strip and comment-note post-processing is disabled so the bundled proprietary libraries are not rewritten. The upstream prebuilt binaries are otherwise unchanged, apart from the documented RUNPATH normalization.

## systemd service

The package installs `/usr/lib/systemd/system/ollama.service`. It is **not enabled or started by default**; you manage it:

```sh
sudo systemctl enable --now ollama.service
```

The service runs as **root** by default and keeps its state under `/var/lib/ollama`. `StateDirectory=ollama` creates `/var/lib/ollama` with mode `0750`; `HOME` points to `/var/lib/ollama`; and `OLLAMA_MODELS` points to `/var/lib/ollama/.ollama/models`.

On upgrade, a running service is restarted onto the new binary, while your enablement choice and drop-ins under `/etc/systemd/system/ollama.service.d/` are preserved. On removal, the service is stopped and disabled, while `/var/lib/ollama` and the drop-ins are preserved.

## Licensing

This is an **unofficial** community package, not affiliated with or endorsed by Ollama, Inc., NVIDIA Corporation, or Advanced Micro Devices, Inc.

Ollama itself is MIT-licensed. The packages also bundle proprietary NVIDIA CUDA/cuDNN libraries and third-party ROCm/MLX/Go components under their own licenses. See `licenses/NOTICE` and the other files under `licenses/`; after installation, license texts are under `/usr/share/licenses/ollama*/` and the NOTICE is under `/usr/share/doc/ollama/NOTICE`.

If any license identification or notice is incomplete or inconsistent, the applicable upstream terms control; please report the discrepancy so the package metadata can be corrected. This is not legal advice.

The RPMs are not GPG-signed; the attached `SHA256SUMS-*.txt` files provide integrity checking only.
