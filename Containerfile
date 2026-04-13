# Build stage for bootc
FROM quay.io/fedora/fedora-bootc:43 AS bootc-builder
# Combine dnf steps into single layer to avoid RPM database corruption across overlay layers
RUN dnf install -y git rust cargo dnf5-command\(builddep\) && \
    git clone --depth 1 https://github.com/bootc-dev/bootc.git /bootc-src && \
    cd /bootc-src && ./ci/installdeps.sh && \
    dnf clean all
WORKDIR /bootc-src
ENV CARGO_HOME=/tmp/cargo
RUN cargo build --release

# Main stage
FROM quay.io/fedora/fedora-bootc:43

# # Copy bootc binary built from main branch
COPY --from=bootc-builder /bootc-src/target/release/bootc /usr/bin/bootc

COPY ./fonts/UbuntuMono /usr/share/fonts
COPY ./fonts/JetBrainsMonoNerdFont /usr/share/fonts

COPY ./bootc/etc /etc
COPY ./bootc/usr /usr

COPY . /usr/share/dotfiles

RUN <<EOF
    set -euxo pipefail
    dnf install -y https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-$(rpm -E %fedora).noarch.rpm
    dnf -y install fedora-workstation-repositories 'dnf5-command(config-manager)'
    dnf config-manager setopt google-chrome.enabled=1
    dnf config-manager addrepo --from-repofile=https://download.docker.com/linux/fedora/docker-ce.repo
    dnf -y group install gnome-desktop
    dnf clean all
    dnf -y copr enable atim/lazygit

    # Install all extra packages in a single transaction to avoid RPM database corruption
    mapfile -t packages < <(grep -v '^$' /usr/share/dotfiles/bootc/extra-packages)
    dnf install -y "${packages[@]}"
    dnf clean all

    curl -o insync.rpm https://cdn.insynchq.com/builds/linux/3.9.5.60024/insync-3.9.5.60024-fc42.x86_64.rpm
    dnf install -y --nogpgcheck ./insync.rpm
    rm insync.rpm
    curl -o slack.rpm https://downloads.slack-edge.com/desktop-releases/linux/x64/4.43.51/slack-4.43.51-0.1.el8.x86_64.rpm
    dnf install -y --nogpgcheck ./slack.rpm
    rm slack.rpm
    curl -o keymapp.tar.gz https://oryx.nyc3.cdn.digitaloceanspaces.com/keymapp/keymapp-latest.tar.gz
    tar -xvf keymapp.tar.gz
    rm keymapp.tar.gz
    mv keymapp /usr/bin/keymapp
    mv icon.png /usr/share/icons/keymapp.png
    fc-cache /usr/share/fonts
    # nvidia
    KERNEL_VERSION=$(rpm -q "kernel" --queryformat '%{VERSION}-%{RELEASE}.%{ARCH}')
    dnf -y install "kernel-devel-${KERNEL_VERSION}" kmod-nvidia xorg-x11-drv-nvidia-cuda nvidia-container-toolkit
    akmods --force --kernels "$KERNEL_VERSION" --kmod "nvidia"
    systemctl disable akmods.service
    systemctl disable akmods-shutdown.service
    rm /usr/lib/systemd/system/akmods.service
    rm /usr/lib/systemd/system/akmods-shutdown.service

    systemctl enable sshd lm_sensors libvirtd.socket libvirtd.service
    systemctl set-default graphical.target
    rm /usr/lib/systemd/system/bootc-fetch-apply-updates.service
    rm /usr/lib/systemd/system/bootc-fetch-apply-updates.timer
    rm /usr/lib/systemd/system/default.target.wants/bootc-fetch-apply-updates.timer
    dnf clean all

    sudo systemctl enable docker
EOF
