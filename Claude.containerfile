ARG BASE_IMAGE=quay.io/fedora/fedora:43
FROM ${BASE_IMAGE}

COPY claude-sandbox-packages /run/claude-sandbox-packages
COPY bootc/usr/bin/rpmdb-settle /usr/bin/rpmdb-settle

RUN <<EOF
    set -euxo pipefail
    dnf -y copr enable atim/lazygit
    mapfile -t packages < <(grep -v '^$' /run/claude-sandbox-packages)
    dnf install -y "${packages[@]}"
    dnf clean all
    /usr/bin/rpmdb-settle
EOF

# Install Neovim 0.12 from the upstream release tarball (Fedora 43 repos only carry 0.11.x)
RUN <<EOF
    set -euxo pipefail
    NVIM_VERSION=0.12.3
    curl -fsSL "https://github.com/neovim/neovim/releases/download/v${NVIM_VERSION}/nvim-linux-x86_64.tar.gz" \
        -o /tmp/nvim.tar.gz
    tar -C /usr/local --strip-components=1 -xzf /tmp/nvim.tar.gz
    rm /tmp/nvim.tar.gz
EOF

RUN useradd -m -s /bin/zsh claude && \
    echo 'claude ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/claude

# Copy dotfiles repo into image
COPY --chown=claude:claude . /home/claude/dotfiles

# Install dotfiles: nvim, misc (no gnome, no terminal, no langs)
USER claude
WORKDIR /home/claude
RUN <<EOF
    mkdir -p ~/.config
    dotfiles/setup.sh -v -z
EOF

# Pre-install neovim plugins from lock file and compile treesitter parsers
RUN nvim --headless "+Lazy! restore" +qa && \
    cd /home/claude/.local/share/nvim/lazy/nvim-treesitter && \
    nvim -l scripts/install-parsers.lua --update all

# Install Claude Code
RUN curl -fsSL https://claude.ai/install.sh | bash
RUN echo 'export PATH="$HOME/.local/bin:$PATH"' >> $HOME/.bash.rc

CMD ["sleep", "infinity"]
