FROM quay.io/fedora/fedora:43

COPY packages /run/packages

# Core system dependencies required by OpenShell runtime
RUN dnf -y install \
        ca-certificates \
        curl \
        iproute \
        iptables-nft \
        iputils \
        net-tools \
        nmap-ncat \
        openssh-server \
        procps-ng \
        traceroute \
    && dnf -y install 'dnf5-command(copr)' \
    && dnf -y copr enable atim/lazygit \
    && xargs dnf -y install < /run/packages \
    && dnf clean all \
    && rm /run/packages

# Create supervisor and sandbox users (required by OpenShell)
RUN groupadd -r supervisor && useradd -r -g supervisor -s /usr/sbin/nologin supervisor && \
    groupadd -r sandbox && useradd -r -g sandbox -d /sandbox -s /bin/bash sandbox

# Install Claude Code system-wide
RUN curl -fsSL https://claude.ai/install.sh | bash && \
    cp /root/.local/bin/claude /usr/local/bin/claude && \
    chmod 755 /usr/local/bin/claude

# Set up sandbox user home directory
RUN mkdir -p /sandbox && \
    printf 'export PATH="/usr/local/bin:/usr/bin:/bin"\nexport PS1="\\u@\\h:\\w\\$ "\n' \
        > /sandbox/.bashrc && \
    printf '[ -f ~/.bashrc ] && . ~/.bashrc\n' > /sandbox/.profile && \
    chown -R sandbox:sandbox /sandbox

USER sandbox
WORKDIR /sandbox

ENTRYPOINT ["/bin/bash"]
