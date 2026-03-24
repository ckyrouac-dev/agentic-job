FROM quay.io/fedora/fedora:43

COPY packages /run/packages

RUN dnf -y install 'dnf5-command(copr)' && \
    dnf -y copr enable atim/lazygit && \
    xargs dnf -y install < /run/packages && \
    dnf clean all && \
    rm /run/packages

# Install Claude Code system-wide.
# OpenShell creates the sandbox user and mounts /sandbox at runtime,
# so we install as root to /usr/local/bin and avoid touching /sandbox.
RUN curl -fsSL https://claude.ai/install.sh | bash && \
    mv /root/.claude/local/bin/claude /usr/local/bin/claude || \
    mv /root/.local/bin/claude /usr/local/bin/claude

CMD ["sleep", "infinity"]
