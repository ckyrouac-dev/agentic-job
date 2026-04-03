#!/bin/bash
set -euo pipefail

REGISTRY="ghcr.io/ckyrouac/dotfiles"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

build_base() {
    echo "Pulling base image..."
    podman pull "${REGISTRY}/bootc-base:latest" || true
    echo "Building base image..."
    podman build -t "${REGISTRY}/bootc-base:latest" "${SCRIPT_DIR}"
    echo "Pushing base image..."
    podman push "${REGISTRY}/bootc-base:latest"
}

build_desktop() {
    echo "Pulling desktop image..."
    podman pull "${REGISTRY}/bootc-desktop:latest" || true
    echo "Building desktop image..."
    podman build -t "${REGISTRY}/bootc-desktop:latest" -f Desktop.containerfile "${SCRIPT_DIR}"
    echo "Pushing desktop image..."
    podman push "${REGISTRY}/bootc-desktop:latest"
}

rechunk_desktop() {
    echo "Pulling chunked desktop image..."
    podman pull "${REGISTRY}/bootc-desktop:chunked" || true
    echo "Rechunking desktop image..."
    podman run --rm --privileged \
        -v /var/tmp:/var/tmp \
        -v /var/lib/containers/storage:/var/lib/containers/storage \
        "${REGISTRY}/bootc-desktop:latest" \
        sh -c "rpm-ostree compose build-chunked-oci --bootc --from=${REGISTRY}/bootc-desktop:latest --output=containers-storage:${REGISTRY}/bootc-desktop:chunked --format-version=2"
    echo "Pushing chunked desktop image..."
    podman push "${REGISTRY}/bootc-desktop:chunked"
    # push a second time to preserve layer annotations
    podman push "${REGISTRY}/bootc-desktop:chunked"
}

usage() {
    echo "Usage: $0 [base|desktop|all]"
    echo "  base    - Build base image only"
    echo "  desktop - Build desktop image only (requires base)"
    echo "  all     - Build base then desktop (default)"
    exit 1
}

TARGET="${1:-all}"

case "${TARGET}" in
    base)
        build_base
        ;;
    desktop)
        build_desktop
        rechunk_desktop
        ;;
    all)
        build_base
        build_desktop
        rechunk_desktop
        ;;
    *)
        usage
        ;;
esac

echo "Done."
