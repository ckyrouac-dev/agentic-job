#!/bin/bash
set -euo pipefail

REGISTRY="ghcr.io/ckyrouac/dotfiles"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

build_base() {
    echo "Building base image..."
    sudo podman build -t "${REGISTRY}/bootc-base:latest" "${SCRIPT_DIR}"
}

build_desktop() {
    echo "Building desktop image..."
    sudo podman build -t "${REGISTRY}/bootc-desktop:latest" -f Desktop.containerfile "${SCRIPT_DIR}"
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
        ;;
    all)
        build_base
        build_desktop
        ;;
    *)
        usage
        ;;
esac

echo "Done."
