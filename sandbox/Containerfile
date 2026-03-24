FROM quay.io/fedora/fedora:43

COPY packages /run/packages

RUN dnf -y install 'dnf5-command(copr)' && \
    dnf -y copr enable atim/lazygit && \
    xargs dnf -y install < /run/packages && \
    dnf clean all && \
    rm /run/packages

# Create sandbox user (matches OpenShell policy run_as_user)
RUN useradd -m -d /sandbox -s /bin/bash sandbox && \
    echo 'sandbox ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/sandbox

USER sandbox
WORKDIR /sandbox

# Install Claude Code and pre-install marketplace extensions
RUN curl -fsSL https://claude.ai/install.sh | bash && \
    /sandbox/.local/bin/claude --version && \
    /sandbox/.local/bin/claude mcp install-marketplace 2>/dev/null || true

ENV PATH="/sandbox/.local/bin:$PATH"

CMD ["sleep", "infinity"]
