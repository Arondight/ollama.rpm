# ollama.rpm

Build Ollama RPM packages for **Enterprise Linux 9 and 10** on **x86_64** and **aarch64**. You can use the scripts for local builds, or install the RPMs published on the GitHub Releases page.

## Install a released package

Download the RPMs and the matching `SHA256SUMS-<dist>-<arch>.txt` from the latest GitHub Release, verify the checksums, then install the base package:

```sh
sha256sum -c SHA256SUMS-el10-x86_64.txt
sudo dnf install ./ollama-<version>-1.el10.x86_64.rpm
```

Optional GPU-backend supplements are separate packages and require the base package:

```sh
sudo dnf install ./ollama-rocm-<version>-1.el10.x86_64.rpm
sudo dnf install ./ollama-mlx-<version>-1.el10.x86_64.rpm
sudo dnf install ./ollama-jetpack6-<version>-1.el10.aarch64.rpm
```

Use `el9` packages on Enterprise Linux 9 and `el10` packages on Enterprise Linux 10. Choose `x86_64` or `aarch64` according to the target machine, and replace `<version>` with the release version.

### Which package should I install?

- **`ollama`** is the required base package. On amd64 it includes the CPU, CUDA 12/13, and Vulkan runtime; on arm64 it includes the CPU and CUDA 12/13 runtime. Upstream does not publish a CPU-only base package.
- **`ollama-rocm`** is for AMD GPUs with the ROCm v7 driver. Install it alongside `ollama` when upstream publishes a ROCm asset for your architecture; current releases provide it for amd64 only. It bundles the ROCm runtime, not the driver.
- **`ollama-mlx`** adds the optional MLX engine for safetensor-based models. Install it alongside `ollama` when upstream publishes an MLX asset for your architecture; current releases provide it for amd64 with CUDA 13. Upstream `install.sh` does not install it automatically, and the MLX libraries under `/usr/lib/ollama/mlx_*` are detected automatically by `ollama`.
- **`ollama-jetpack6`** is for NVIDIA Jetson systems running JetPack 6 / L4T R36. Install it alongside `ollama` on arm64; it adds the CUDA 12.6 `cuda_jetpack6` backend.
- **`ollama-jetpack5`** is for older Jetson systems and is only available when upstream still publishes a JetPack5 asset.

The base package includes CUDA runtime libraries but not the NVIDIA driver, so install the driver separately. Vulkan on amd64 also needs the system Vulkan loader and a Vulkan-capable driver.

The upstream `install.sh` installs the base package, then adds the ROCm asset on AMD systems or the JetPack6 asset on Jetson R36. It does not install MLX automatically.

## Build locally

You need `rpmbuild`, `zstd`, `tar`, `curl`, `jq`, `gawk`, `coreutils`, `findutils`, `grep`, and `sed`. On RHEL/Fedora, install them with `dnf install rpm-build zstd curl jq gawk coreutils findutils grep sed`. On minimal CentOS container images, `coreutils-single` and `curl-minimal` already provide the required commands; installing the full `coreutils`/`curl` packages there would force a conflicting replacement.

```sh
scripts/build.sh                        # latest version, host architecture, all variants
scripts/build.sh <version>              # a specific version
scripts/build.sh --base-only            # base tarball only
scripts/build.sh --variants rocm,mlx    # selected supplements
scripts/build.sh --arch arm64           # on an aarch64 host
scripts/build.sh --no-fetch <version>   # reuse sources already downloaded
scripts/build.sh --dist .el9            # force an el9 dist tag
scripts/build.sh --help                 # full option reference
```

The RPMs are written under `~/rpmbuild/RPMS/`, or under the directory passed with `--topdir`. The build script prints the resulting paths when it finishes. The dist tag comes from the host RPM macros; use `--dist` to override it, for example `--dist .el9`.

Only the sources needed for the selected architecture and variants are downloaded. `--arch` selects `amd64`, `arm64`, or `all`; `--variants` selects supplements; `--base-only` uses only the base tarball.

`--base-only` is not a CPU-only build. The upstream base tarball still contains the GPU runtime (CUDA, plus Vulkan on amd64), and upstream does not publish a CPU-only variant.

`--no-fetch` never touches the network. When `<version>` is omitted, it reads the version stamp in `SOURCES`.

### SRPM workflow

```sh
# One SRPM with every source (all architectures and variants):
scripts/build.sh --arch all --srpm-only <version>

# Rebuild it on any target distro or architecture:
scripts/build.sh --rebuild ~/rpmbuild/SRPMS/ollama-<version>-1.*.src.rpm
scripts/build.sh --rebuild ollama-<version>-1.src.rpm --dist .el9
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
sudo systemctl enable --now ollama
```

The service runs as **root** by default, but keeps mutable state out of `/root`. `StateDirectory=ollama` creates `/var/lib/ollama` with mode `0750`; `HOME` points to `/var/lib/ollama`; and `OLLAMA_MODELS` points to `/var/lib/ollama/.ollama/models`.

On upgrade, a running service is restarted onto the new binary, while your enablement choice and drop-ins under `/etc/systemd/system/ollama.service.d/` are preserved. On removal, the service is stopped and disabled, while `/var/lib/ollama` and the drop-ins are preserved.

## Licensing

This is an **unofficial** community package, not affiliated with or endorsed by Ollama, Inc., NVIDIA Corporation, or Advanced Micro Devices, Inc.

Ollama itself is MIT-licensed. The packages also bundle proprietary NVIDIA CUDA/cuDNN libraries and third-party ROCm/MLX/Go components under their own licenses. See `licenses/NOTICE` and the other files under `licenses/`; after installation, license texts are under `/usr/share/licenses/ollama*/` and the NOTICE is under `/usr/share/doc/ollama/NOTICE`.

If any license identification or notice is incomplete or inconsistent, the applicable upstream terms control; please report the discrepancy so the package metadata can be corrected. This is not legal advice.

The RPMs are not GPG-signed; the attached `SHA256SUMS-*.txt` files provide integrity checking only.
