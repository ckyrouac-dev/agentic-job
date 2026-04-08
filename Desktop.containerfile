ARG BASE_IMAGE=ghcr.io/ckyrouac/dotfiles/bootc-base:latest
FROM ${BASE_IMAGE}

# Add NFC Web as a logically bound container image
COPY ./bootc/usr/share/containers/systemd/nfc-web.container /usr/share/containers/systemd/nfc-web.container
RUN mkdir -p /usr/lib/bootc/bound-images.d && ln -s /usr/share/containers/systemd/nfc-web.container /usr/lib/bootc/bound-images.d/nfc-web.container

RUN <<EOF
    set -euxo pipefail

    # nvidia
    dnf -y install kmod-nvidia kernel-devel xorg-x11-drv-nvidia-cuda nvidia-container-toolkit openscad
    KERNEL_VERSION=$(rpm -q "kernel" --queryformat '%{VERSION}-%{RELEASE}.%{ARCH}')
    akmods --force --kernels "$KERNEL_VERSION" --kmod "nvidia"
    systemctl disable akmods.service
    systemctl disable akmods-shutdown.service
    rm /usr/lib/systemd/system/akmods.service
    rm /usr/lib/systemd/system/akmods-shutdown.service

    # docker (for openshell)
    dnf config-manager addrepo --from-repofile=https://download.docker.com/linux/fedora/docker-ce.repo
    dnf install docker-ce docker-ce-cli containerd.io docker-buildx-plugin
    systemctl enable docker

    dnf clean all
EOF
