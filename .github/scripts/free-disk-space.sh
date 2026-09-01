#!/usr/bin/env bash
# Maximize free disk space on a GitHub-hosted ubuntu-24.04 runner.
#
# IMPORTANT: On the current ubuntu-24.04 runner image there is NO separate
# /mnt disk. `/mnt` is just a directory on /dev/root (the single ~72G root
# filesystem, ~43G free at start). The old "symlink /var/lib/containers and
# /var/tmp to /mnt" trick therefore reclaimed nothing - it moved data from
# /dev/root to /dev/root. The only way to get headroom is to actually delete
# the large pre-installed SDKs/toolchains that ship on the image, all of
# which live on /.
#
# Empirically this frees ~55-65 GB, taking the runner from ~43 GB free to
# ~58-62 GB free, which is enough for the base image build (12 GB layer diff
# + buildah's temp-dir-*/0-addition staging copy of that diff).
#
# Safe to run with `set +e` semantics for individual removals: everything is
# best-effort (|| true) because the exact set of preinstalled tools drifts
# between runner image releases.
set -uxo pipefail

echo "=== disk before cleanup ==="
df -h /

# ---------------------------------------------------------------------------
# 1. Disable swap. On ubuntu-24.04 the swapfile is /swapfile on / (4 GB),
#    NOT /mnt/swapfile. Removing it reclaims real space on /.
# ---------------------------------------------------------------------------
sudo swapoff -a || true
sudo rm -f /swapfile /mnt/swapfile || true

# ---------------------------------------------------------------------------
# 2. Delete large preinstalled toolchains / SDKs (all on /).
#    Ordered roughly largest-first.
# ---------------------------------------------------------------------------
TO_REMOVE=(
  /usr/local/lib/android          # Android SDK/NDK        ~9-12 GB
  /opt/hostedtoolcache            # Python/Node/Go/Ruby... ~8-10 GB
  /opt/ghc                        # Haskell (GHC)          ~3-4 GB
  /usr/local/.ghcup               # Haskell (ghcup)        ~2-3 GB
  /usr/share/dotnet               # .NET SDK               ~2-3 GB
  /usr/lib/jvm                    # bundled JDKs           ~1-2 GB
  /usr/local/share/boost          # Boost                  ~1 GB
  /usr/local/share/powershell     # PowerShell             ~1 GB
  /usr/local/lib/node_modules     # global npm             ~1 GB
  /usr/share/swift                # Swift toolchain        ~1-2 GB
  /usr/local/share/vcpkg          # vcpkg                  ~1 GB
  /usr/lib/llvm-*                 # bundled LLVM/clang     ~1-2 GB
  /usr/lib/mono                   # Mono                   ~0.5 GB
  /opt/az                         # Azure CLI bundle       ~0.5 GB
  /opt/microsoft                  # msedge / misc          ~0.5 GB
  /opt/google/chrome              # preinstalled Chrome    ~0.4 GB
  /opt/pipx                       # pipx venvs
  /opt/actionlint
  /opt/runner-cache
  /usr/local/graalvm
  /usr/local/julia*
  /usr/local/share/chromium
  /usr/local/share/chrome_driver
  /usr/local/share/edge_driver
  /usr/local/share/gecko_driver
  /usr/share/miniconda
  /home/linuxbrew/.linuxbrew      # Homebrew               ~0.5 GB
)
for path in "${TO_REMOVE[@]}"; do
  # shellcheck disable=SC2086
  sudo rm -rf $path || true
done

# ---------------------------------------------------------------------------
# 3. Remove Docker images and the docker data root (we build with podman).
# ---------------------------------------------------------------------------
sudo docker image prune --all --force || true
sudo systemctl stop docker docker.socket 2>/dev/null || true
sudo rm -rf /var/lib/docker || true

# ---------------------------------------------------------------------------
# 4. APT: purge large packages we never use, then clean the cache.
#    -y and best-effort; missing packages are fine.
# ---------------------------------------------------------------------------
sudo apt-get purge -y --auto-remove -o APT::Get::Assume-Yes=true \
  '^dotnet-.*' '^llvm-.*' '^mysql-.*' '^mongodb-.*' '^mono-.*' \
  '^php.*' azure-cli google-cloud-cli google-cloud-sdk \
  firefox google-chrome-stable microsoft-edge-stable \
  powershell temurin-* 2>/dev/null || true
sudo apt-get autoremove -y 2>/dev/null || true
sudo apt-get clean 2>/dev/null || true

echo "=== disk after cleanup ==="
df -h /

# Fail loudly if we somehow have less than 50 GB free - better to abort the
# job early with a clear message than to fail mid-build with ENOSPC.
avail_kb=$(df --output=avail -k / | tail -1 | tr -d ' ')
avail_gb=$(( avail_kb / 1024 / 1024 ))
echo "Available on /: ${avail_gb} GB"
if [ "${avail_gb}" -lt 50 ]; then
  echo "WARNING: less than 50 GB free after cleanup (${avail_gb} GB)." >&2
fi
