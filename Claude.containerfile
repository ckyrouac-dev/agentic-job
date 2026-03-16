ARG BASE_IMAGE=quay.io/fedora/fedora-bootc:43
FROM ${BASE_IMAGE}

RUN rm -f /root && mkdir -p /root && dnf install -y nodejs npm git curl && dnf clean all

RUN npm install -g @anthropic-ai/claude-code

RUN useradd -m -s /bin/bash claude
WORKDIR /workspace
RUN chown claude:claude /workspace

USER claude

CMD ["sleep", "infinity"]
