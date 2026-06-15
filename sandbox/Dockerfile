# Build from repo root: podman build -t quay.io/ckyrouac/sandbox:latest -f sandbox/Dockerfile .
FROM quay.io/fedora/fedora:43

COPY sandbox/packages /run/packages

# Core system dependencies required by OpenShell runtime
RUN dnf config-manager addrepo --from-repofile=https://acli.atlassian.com/linux/rpm/acli.repo \
    && dnf -y install \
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
    groupadd -r sandbox && useradd -r -g sandbox -d /sandbox -s /bin/zsh sandbox && \
    usermod -aG libvirt,kvm sandbox && \
    echo "sandbox:100000:65536" >> /etc/subuid && \
    echo "sandbox:100000:65536" >> /etc/subgid

# Install cargo-vendor-filterer for RPM builds
RUN cargo install cargo-vendor-filterer && \
    cp /root/.cargo/bin/cargo-vendor-filterer /usr/local/bin/ && \
    chmod 755 /usr/local/bin/cargo-vendor-filterer

# Install Claude Code system-wide
RUN curl -fsSL https://claude.ai/install.sh | bash && \
    cp /root/.local/bin/claude /usr/local/bin/claude && \
    chmod 755 /usr/local/bin/claude

# Install OpenCode system-wide
RUN curl -fsSL https://opencode.ai/install | bash && \
    cp /root/.opencode/bin/opencode /usr/local/bin/opencode && \
    chmod 755 /usr/local/bin/opencode

# Configure git for sandbox user
COPY --chown=sandbox:sandbox sandbox/gitconfig /sandbox/.gitconfig

# MCP server configuration for Claude Code (service-gator on host)
COPY --chown=sandbox:sandbox sandbox/mcp.json /sandbox/.mcp.json

# Install Neovim configuration and pre-install plugins
COPY --chown=sandbox:sandbox nvim /sandbox/.config/nvim
RUN mkdir -p /sandbox/.local/share/nvim /sandbox/.local/state/nvim /sandbox/.cache/nvim && \
    chown -R sandbox:sandbox /sandbox/.local /sandbox/.cache
RUN HOME=/sandbox su -s /bin/bash sandbox -c \
    'nvim --headless "+Lazy! sync" +qa && nvim --headless "+TSUpdateSync" +qa'

# Pre-install Mason language servers (avoids runtime downloads blocked by sandbox network policy)
# GOTOOLCHAIN=auto lets Go download the toolchain version required by gopls.
RUN su -s /bin/bash -l sandbox -c \
    'export GOTOOLCHAIN=auto && nvim --headless \
      -c "lua vim.defer_fn(function() vim.cmd([[quitall]]) end, 90000)" \
      -c "MasonInstall lua-language-server stylua gopls goimports delve jq"'

# Setup zsh for sandbox user
COPY --chown=sandbox:sandbox . /sandbox/dotfiles/
RUN HOME=/sandbox su -s /bin/bash sandbox -c '\
    git clone --recursive https://github.com/sorin-ionescu/prezto.git /sandbox/.zprezto && \
    ln -s /sandbox/.zprezto/runcoms/zshenv /sandbox/.zshenv && \
    ln -s /sandbox/.zprezto/runcoms/zprofile /sandbox/.zprofile && \
    ln -s /sandbox/.zprezto/runcoms/zlogin /sandbox/.zlogin && \
    ln -s /sandbox/.zprezto/runcoms/zlogout /sandbox/.zlogout && \
    ln -s /sandbox/dotfiles/zshrc /sandbox/.zshrc && \
    ln -s /sandbox/dotfiles/p10k.zsh /sandbox/.p10k.zsh && \
    ln -s /sandbox/dotfiles/zpreztorc /sandbox/.zpreztorc && \
    touch /sandbox/.local.rc'

# Pre-install gitstatusd for powerlevel10k (avoids runtime download blocked by sandbox network)
RUN mkdir -p /sandbox/.cache/gitstatus && \
    curl -fsSL https://github.com/romkatv/gitstatus/releases/download/v1.5.4/gitstatusd-linux-x86_64.tar.gz | \
    tar -xz -C /sandbox/.cache/gitstatus && \
    chown -R sandbox:sandbox /sandbox/.cache/gitstatus

RUN dnf -y install podman && \
    chmod u+s /usr/bin/newuidmap /usr/bin/newgidmap

# Configure podman for rootless operation inside sandbox
RUN mkdir -p /sandbox/.config/containers && \
    echo '[storage]' > /sandbox/.config/containers/storage.conf && \
    echo 'driver = "overlay"' >> /sandbox/.config/containers/storage.conf && \
    echo 'graphroot = "/sandbox/.local/share/containers/storage"' >> /sandbox/.config/containers/storage.conf && \
    echo 'runroot = "/tmp/containers-user"' >> /sandbox/.config/containers/storage.conf && \
    chown -R sandbox:sandbox /sandbox/.config/containers

RUN <<EOF
    dnf -y install bcvk
EOF

# Configure OpenCode to use inference.local proxy (gateway handles Vertex AI auth).
# baseURL must include /v1 because the Anthropic SDK appends /messages directly.
RUN mkdir -p /sandbox/.config/opencode && \
    printf '%s\n' \
      '{' \
      '  "$schema": "https://opencode.ai/config.json",' \
      '  "model": "anthropic/claude-opus-4-5-20251101",' \
      '  "autoupdate": false,' \
      '  "share": "disabled",' \
      '  "provider": {' \
      '    "anthropic": {' \
      '      "options": {' \
      '        "baseURL": "https://inference.local/v1"' \
      '      }' \
      '    }' \
      '  }' \
      '}' > /sandbox/.config/opencode/opencode.json && \
    chown -R sandbox:sandbox /sandbox/.config/opencode

# Exec zsh as default interactive shell (OpenShell overrides login shell to bash).
# Use a wrapper bashrc (not a symlink) that sources the dotfiles bashrc and execs zsh.
# This covers both login shells (.bash_profile sources .bashrc) and non-login shells.
COPY --chown=sandbox:sandbox sandbox/bash_profile /sandbox/.bash_profile
COPY --chown=sandbox:sandbox sandbox/bashrc /sandbox/.bashrc

COPY --chmod=755 sandbox/entrypoint.sh /entrypoint.sh
ENTRYPOINT ["/entrypoint.sh"]
CMD ["sleep", "infinity"]
