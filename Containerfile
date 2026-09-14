# Build stage for bootc (disabled to save CI disk space)
# FROM quay.io/fedora/fedora-bootc:43 AS bootc-builder
# RUN dnf install -y git rust cargo dnf5-command\(builddep\) && \
#     git clone --depth 1 https://github.com/bootc-dev/bootc.git /bootc-src && \
#     cd /bootc-src && ./ci/installdeps.sh && \
#     dnf clean all
# WORKDIR /bootc-src
# ENV CARGO_HOME=/tmp/cargo
# RUN cargo build --release

FROM quay.io/fedora/fedora-bootc:44

# Optional ALSA card number, for example: --build-arg FCP_CARD_NUMBER=1.
ARG FCP_CARD_NUMBER=""

# COPY --from=bootc-builder /bootc-src/target/release/bootc /usr/bin/bootc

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
    # Google's published signing key (dl.google.com/linux/linux_signing_key.pub)
    # is one certificate carrying every subkey it has ever rotated through,
    # several of which are long expired. dnf5's OpenPGP verification rejects
    # the whole certificate if any subkey is expired, even though the
    # packages are actually signed with one of the still-valid subkeys, so
    # gpgcheck must be disabled for this repo specifically until that dnf5
    # behavior changes or Google trims the key. Packages still come over
    # HTTPS directly from dl.google.com, so this only drops RPM-level
    # signature verification, not transport authenticity.
    dnf config-manager setopt google-chrome.gpgcheck=0
    dnf config-manager addrepo --from-repofile=https://download.docker.com/linux/fedora/docker-ce.repo
    dnf -y copr enable atim/lazygit
    dnf -y group install gnome-desktop
    mapfile -t extra_packages < <(grep -v '^$' /usr/share/dotfiles/bootc/extra-packages)
    dnf install -y --skip-unavailable "${extra_packages[@]}"
    dnf clean all
EOF

RUN <<EOF
    set -euxo pipefail
    NVIM_VERSION=0.12.3
    curl -fsSL "https://github.com/neovim/neovim/releases/download/v${NVIM_VERSION}/nvim-linux-x86_64.tar.gz" \
        -o /tmp/nvim.tar.gz
    tar -C /usr/local --strip-components=1 -xzf /tmp/nvim.tar.gz
    rm /tmp/nvim.tar.gz
EOF

RUN <<EOF
    set -euxo pipefail
    curl -o insync.rpm https://cdn.insynchq.com/builds/linux/3.9.11.60043/insync-3.9.11.60043-fc44.x86_64.rpm
    dnf install -y --nogpgcheck ./insync.rpm
    rm insync.rpm

    curl -o keymapp.tar.gz https://oryx.nyc3.cdn.digitaloceanspaces.com/keymapp/keymapp-latest.tar.gz
    tar -xvf keymapp.tar.gz
    rm keymapp.tar.gz
    mv keymapp /usr/bin/keymapp
    mv icon.png /usr/share/icons/keymapp.png

    fc-cache /usr/share/fonts

EOF

# # Brother MFC-7860DW printer drivers
# RUN <<EOF
#     set -euxo pipefail
#     dnf install -y cups ghostscript glibc.i686
#     curl -o mfc7860dwlpr.rpm https://download.brother.com/pub/com/linux/linux/dlf/mfc7860dwlpr-2.1.0-1.i386.rpm
#     curl -o cupswrapperMFC7860DW.rpm https://download.brother.com/pub/com/linux/linux/dlf/cupswrapperMFC7860DW-2.0.4-2.i386.rpm
#     rpm -ihv --nodeps --nodigest ./mfc7860dwlpr.rpm
#     rpm -ihv --nodeps --nodigest ./cupswrapperMFC7860DW.rpm
#     # Run cupswrapper setup to generate PPD and CUPS filter files.
#     # The script's post-install runs backgrounded and gets killed before finishing.
#     # Run it directly here, ignoring errors from lpadmin/service restart (no CUPS in build).
#     bash /usr/local/Brother/Printer/MFC7860DW/cupswrapper/cupswrapperMFC7860DW-2.0.4 || true
#     rm mfc7860dwlpr.rpm cupswrapperMFC7860DW.rpm
#     dnf clean all
# EOF
#
RUN <<EOF
    set -euxo pipefail
    KERNEL_VERSION=$(rpm -q "kernel" --queryformat '%{VERSION}-%{RELEASE}.%{ARCH}')
    dnf -y install "kernel-devel-${KERNEL_VERSION}" kmod-nvidia xorg-x11-drv-nvidia-cuda nvidia-container-toolkit
    akmods --force --kernels "$KERNEL_VERSION" --kmod "nvidia"
    systemctl disable akmods.service
    systemctl disable akmods-shutdown.service
    rm /usr/lib/systemd/system/akmods.service
    rm /usr/lib/systemd/system/akmods-shutdown.service
    dnf clean all
EOF

RUN <<EOF
    set -euxo pipefail
    systemctl enable sshd lm_sensors libvirtd.socket libvirtd.service rasdaemon kdump
    systemctl set-default graphical.target
    rm /usr/lib/systemd/system/bootc-fetch-apply-updates.service
    rm /usr/lib/systemd/system/bootc-fetch-apply-updates.timer
    rm /usr/lib/systemd/system/default.target.wants/bootc-fetch-apply-updates.timer
EOF

RUN <<EOF
    set -euxo pipefail
    dnf install --setopt=tsflags=noscripts -y netbird netbird-ui gtk4 webkitgtk6.0 xdg-utils gnome-shell-extension-appindicator
EOF

RUN <<EOF
    set -euxo pipefail
    dnf -y install https://github.com/geoffreybennett/fcp-support/releases/download/1.0beta1/fcp-support-1.0beta1.x86_64.rpm
    dnf -y install https://github.com/geoffreybennett/alsa-scarlett-gui/releases/download/1.0beta9/alsa-scarlett-gui-1.0beta9.x86_64.rpm
EOF

RUN <<EOF
    set -euxo pipefail
    if [ -n "${FCP_CARD_NUMBER}" ]; then
        case "${FCP_CARD_NUMBER}" in
            *[!0-9]*)
                echo "FCP_CARD_NUMBER must be a non-negative integer" >&2
                exit 1
                ;;
        esac

        # fcp-server@.service has no [Install] section, so wire its instance
        # directly to the ALSA device unit instead of using systemctl enable.
        wants_dir="/etc/systemd/system/dev-snd-controlC${FCP_CARD_NUMBER}.device.wants"
        mkdir -p "${wants_dir}"
        ln -s \
            /usr/lib/systemd/system/fcp-server@.service \
            "${wants_dir}/fcp-server@${FCP_CARD_NUMBER}.service"
    fi
EOF
