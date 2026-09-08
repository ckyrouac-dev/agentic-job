ARG BASE_IMAGE=ghcr.io/ckyrouac/dotfiles/bootc-base:latest
FROM ${BASE_IMAGE}

COPY ./bootc/Thinkpad/usr /usr

RUN <<EOF
    set -euxo pipefail
    dnf -y install iwlwifi-mvm-firmware iwlwifi-dvm-firmware alsa-sof-firmware intel-audio-firmware alsa-ucm
    dnf clean all
    mkdir -p /usr/lib/systemd/user/default.target.wants
    ln -sf /usr/lib/systemd/user/alsa-unmute-sof.service /usr/lib/systemd/user/default.target.wants/alsa-unmute-sof.service
EOF
