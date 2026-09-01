#!/usr/bin/env bash
# Build a container image with podman, retrying with a full storage reset
# between attempts so ENOSPC / transient rpmdb-corruption failures do not
# poison subsequent attempts.
#
# Usage:
#   podman-build-retry.sh <image-ref> [attempts] [-- <extra podman build args>]
#
# Examples:
#   podman-build-retry.sh ghcr.io/foo/bootc-base:latest 3
#   podman-build-retry.sh ghcr.io/foo/bootc-desktop:latest 5 -- -f Desktop.containerfile .
#
# If no build context/-f is supplied after `--`, defaults to `.` (Containerfile).
#
# Why prune between attempts:
#   The base build commits a ~12 GB layer; buildah stages a full copy of that
#   diff under overlay-layers/tmp/temp-dir-*/0-addition during commit. A
#   failed attempt leaves partial layers, temp dirs, and the (now cached)
#   base image on disk. Without pruning, attempt N+1 starts with LESS free
#   space than attempt N and is even more likely to hit ENOSPC. We therefore
#   run `podman system prune -a --volumes --force` before the first attempt
#   (clean slate) and again before every retry, and we scrub any leftover
#   overlay staging temp dirs directly.
set -uxo pipefail

IMAGE="${1:?usage: podman-build-retry.sh <image-ref> [attempts] [-- <build args>]}"
shift || true

ATTEMPTS=3
if [[ "${1:-}" =~ ^[0-9]+$ ]]; then
  ATTEMPTS="$1"
  shift || true
fi

# Anything after `--` is passed straight to `podman build`.
if [ "${1:-}" = "--" ]; then
  shift
fi
BUILD_CTX_ARGS=("$@")
if [ "${#BUILD_CTX_ARGS[@]}" -eq 0 ]; then
  BUILD_CTX_ARGS=(".")
fi

reset_storage() {
  # Drop every image/container/volume and dangling build state.
  sudo podman system prune -a --volumes --force || true
  # buildah's per-commit staging dirs sometimes survive a crashed build.
  sudo rm -rf /var/lib/containers/storage/overlay-layers/tmp/temp-dir-* 2>/dev/null || true
  sudo rm -rf /var/tmp/buildah* /var/tmp/containers* 2>/dev/null || true
  echo "=== disk after storage reset ==="
  df -h /
}

for attempt in $(seq 1 "$ATTEMPTS"); do
  build_args=()
  if [ "$attempt" -eq 1 ]; then
    # Clean slate before the first attempt too: the runner may carry a
    # locally cached (possibly corrupt) base image from a previous job.
    reset_storage
  else
    echo "Build attempt ${attempt}/${ATTEMPTS}: pruning and retrying from scratch (--no-cache)" >&2
    reset_storage
    sleep 15
    build_args+=(--no-cache)
  fi

  if sudo podman build "${build_args[@]}" -t "${IMAGE}" "${BUILD_CTX_ARGS[@]}"; then
    exit 0
  fi

  if [ "$attempt" -eq "$ATTEMPTS" ]; then
    echo "podman build failed after ${ATTEMPTS} attempts" >&2
    exit 1
  fi
done
