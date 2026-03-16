ARG BASE_IMAGE=quay.io/fedora/fedora:43
FROM ${BASE_IMAGE}

RUN mkdir -p /root && dnf install -y git curl findutils && dnf clean all
RUN useradd -m -s /bin/bash claude

USER claude
RUN curl -fsSL https://claude.ai/install.sh | bash
RUN echo 'export PATH="$HOME/.local/bin:$PATH"' >> $HOME/.bashrc

# Copy claude binary to a path that won't be shadowed when
# ~/.claude is bind-mounted from the host at runtime
USER root
RUN cp /home/claude/.claude/local/bin/claude /usr/local/bin/claude

CMD ["sleep", "infinity"]
