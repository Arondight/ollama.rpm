# ollama.rpm

Unofficial Ollama RPM packages for **x86_64** and **aarch64**, built from the official upstream release binaries. Install the published RPM packages from the GitHub Releases page, or build locally with the scripts.

The packages require **glibc 2.28+** and **systemd**, and install with `dnf` or `zypper`. EL7 and non-glibc distributions are not supported.

For DEB-based distributions, see [ollama.deb](https://github.com/Arondight/ollama.deb).

## Install a released package

Download the RPM packages and the matching `SHA256SUMS-<arch>.txt` from the latest GitHub Release, verify the checksums, then install the base package:

```sh
sha256sum -c SHA256SUMS-<arch>.txt
sudo dnf install ./ollama-<version>-1.<arch>.rpm
```

On openSUSE, use `sudo zypper install --allow-unsigned-rpm` instead. `<arch>` is `x86_64` or `aarch64`.

The RPM packages are unsigned. `dnf` installs local unsigned RPM packages with the default `localpkg_gpgcheck=0`; add `--setopt=localpkg_gpgcheck=0` only if you have enabled local package GPG checking. `zypper` requires `--allow-unsigned-rpm` for unsigned local RPM packages.

Optional GPU-backend supplements require the base package:

```sh
sudo dnf install ./ollama-rocm-<version>-1.x86_64.rpm
sudo dnf install ./ollama-mlx-<version>-1.x86_64.rpm
sudo dnf install ./ollama-jetpack6-<version>-1.aarch64.rpm
```

### Which package should I install?

- **`ollama`** — required base package: CPU plus the upstream GPU runtime (CUDA 12/13, and Vulkan on amd64). There is no CPU-only build.
- **`ollama-rocm`** — AMD GPUs with the ROCm v7 driver (amd64). Bundles the ROCm runtime, not the driver.
- **`ollama-mlx`** — optional MLX engine for safetensor models (amd64, CUDA 13), detected automatically by `ollama`.
- **`ollama-jetpack6`** — NVIDIA Jetson on JetPack 6 / L4T R36 (arm64).
- **`ollama-jetpack5`** — older Jetson, only when upstream still publishes a JetPack5 asset.

Install the NVIDIA driver separately; the packages bundle the CUDA runtime but not the driver. Vulkan on amd64 also needs the system Vulkan loader and a Vulkan-capable driver.

## Build locally

Requirements: `rpmbuild`, `systemd-rpm-macros`, `zstd`, `tar`, `curl`, `jq`, `gawk`, `coreutils`, `findutils`, `grep`, `sed`. On RHEL/Fedora:

```sh
dnf install rpm-build systemd-rpm-macros zstd curl jq gawk coreutils findutils grep sed
```

```sh
scripts/build.sh                        # latest version, host architecture, all variants
scripts/build.sh <version>              # a specific version
scripts/build.sh --base-only            # base tarball only (still includes the GPU runtime)
scripts/build.sh --variants rocm,mlx    # selected supplements
scripts/build.sh --arch arm64           # on an aarch64 host
scripts/build.sh --no-fetch <version>   # reuse sources already downloaded
scripts/build.sh --help                 # full option reference
```

RPM packages are written under `~/rpmbuild/RPMS/` (or the directory passed with `--topdir`). Only the sources for the selected architecture and variants are downloaded. `--no-fetch` never touches the network; with no `<version>` it reads the cached version stamp.

### Source package workflow

```sh
# One SRPM with every source (all architectures and variants):
scripts/build.sh --arch all --srpm-only <version>

# Rebuild it on any target architecture:
scripts/build.sh --rebuild ollama-<version>-1.src.rpm
```

## Packages

- **`ollama`** ships `bin/ollama`, the CPU/GPU runtime under `/usr/lib/ollama`, the systemd unit, and the license and documentation files.
- **`ollama-rocm`**, **`ollama-mlx`**, **`ollama-jetpack5`**, and **`ollama-jetpack6`** are optional supplements that add files under `/usr/lib/ollama` and require the base package.
- `libnvfatbin` is excluded from every package (not redistributable under the NVIDIA CUDA EULA).
- Upstream binaries are shipped unchanged apart from RUNPATH normalization; the build verifies the upstream `sha256sum.txt` when it is available.

## systemd service

The package installs `/usr/lib/systemd/system/ollama.service`, **not enabled or started by default**:

```sh
sudo systemctl enable --now ollama.service
```

It runs as **root** and keeps its state under `/var/lib/ollama` (`HOME` and `OLLAMA_MODELS` point there). On upgrade a running service is restarted onto the new binary; your enablement choice and drop-ins under `/etc/systemd/system/ollama.service.d/` are preserved. On removal the service is stopped and disabled, while `/var/lib/ollama` and the drop-ins are kept.

## Testing

The offline test suite builds fake-source packages and checks the packaging invariants. Run it on a host with the build tools above plus `gcc`, `cpio`, and `binutils`:

```sh
bash tests/run.sh
```

## Licensing

This is an **unofficial** community package, not affiliated with or endorsed by Ollama, Inc., NVIDIA Corporation, or Advanced Micro Devices, Inc.

Ollama itself is MIT-licensed. The packages also bundle proprietary NVIDIA CUDA/cuDNN libraries and third-party ROCm/MLX/Go components under their own licenses. See `licenses/NOTICE` and the other files under `licenses/`; after installation, license texts are under `/usr/share/licenses/ollama*/` and the NOTICE is under `/usr/share/doc/ollama/NOTICE`.

If any license identification or notice is incomplete or inconsistent, the applicable upstream terms control; please report the discrepancy so the package metadata can be corrected. This is not legal advice.

The RPM packages are not GPG-signed; the attached `SHA256SUMS-*.txt` files provide integrity checking only.
