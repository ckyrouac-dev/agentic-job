#!/bin/bash
set -euo pipefail

REGISTRY="ghcr.io/ckyrouac/dotfiles"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FCP_CARD_NUMBER="${FCP_CARD_NUMBER:-}"

if [ -n "${FCP_CARD_NUMBER}" ] && [[ ! "${FCP_CARD_NUMBER}" =~ ^[0-9]+$ ]]; then
    echo "FCP_CARD_NUMBER must be a non-negative integer" >&2
    exit 1
fi

build_base() {
    echo "Pulling base image..."
    podman pull "${REGISTRY}/bootc-base:latest"
    echo "Building base image..."
    podman build -t "${REGISTRY}/bootc-base:latest" \
        --build-arg "FCP_CARD_NUMBER=${FCP_CARD_NUMBER}" "${SCRIPT_DIR}"
    echo "Pushing base image..."
    podman push "${REGISTRY}/bootc-base:latest"
}

build_desktop() {
    echo "Pulling desktop image..."
    podman pull "${REGISTRY}/bootc-desktop:latest"
    echo "Building desktop image..."
    podman build -t "${REGISTRY}/bootc-desktop:latest" -f Desktop.containerfile "${SCRIPT_DIR}"
    echo "Pushing desktop image..."
    podman push "${REGISTRY}/bootc-desktop:latest"
}

rechunk_desktop() {
    echo "Pulling chunked desktop image..."
    podman pull "${REGISTRY}/bootc-desktop:chunked"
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
    echo
    echo "Set FCP_CARD_NUMBER to enable fcp-server for an ALSA card, e.g.:"
    echo "  FCP_CARD_NUMBER=1 $0 base"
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
