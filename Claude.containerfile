ARG BASE_IMAGE=quay.io/fedora/fedora:43
FROM ${BASE_IMAGE}

RUN mkdir -p /root && dnf install -y nodejs npm git curl findutils && dnf clean all

RUN npm install -g @anthropic-ai/claude-code

RUN useradd -m -s /bin/bash claude

USER claude

CMD ["sleep", "infinity"]
