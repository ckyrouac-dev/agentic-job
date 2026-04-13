ARG BASE_IMAGE=ghcr.io/ckyrouac/dotfiles/bootc-base:latest
FROM ${BASE_IMAGE}

# Add NFC Web as a logically bound container image
COPY ./bootc/usr/share/containers/systemd/nfc-web.container /usr/share/containers/systemd/nfc-web.container
RUN mkdir -p /usr/lib/bootc/bound-images.d && ln -s /usr/share/containers/systemd/nfc-web.container /usr/lib/bootc/bound-images.d/nfc-web.container
