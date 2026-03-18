ARG BASE_IMAGE=quay.io/fedora/fedora:43
FROM ${BASE_IMAGE}

COPY claude-sandbox-packages /run/claude-sandbox-packages

# System packages: dev tools + neovim deps + tmux deps
RUN <<EOF
    dnf -y copr enable atim/lazygit

    # Install packages in batches of 5 to avoid RPM database corruption
    packages=()
    while IFS= read -r pkg; do
        if [ -n "$pkg" ]; then
            packages+=("$pkg")
            if [ ${#packages[@]} -eq 5 ]; then
                dnf install -y "${packages[@]}"
                dnf clean all
                packages=()
            fi
        fi
    done < /run/claude-sandbox-packages
    if [ ${#packages[@]} -gt 0 ]; then
        dnf install -y "${packages[@]}"
        dnf clean all
    fi

    dnf clean all
EOF

RUN useradd -m -s /bin/zsh claude

# Copy dotfiles repo into image
COPY --chown=claude:claude . /home/claude/dotfiles

# Install dotfiles: nvim, misc (no gnome, no terminal, no langs)
USER claude
WORKDIR /home/claude
RUN <<EOF
    mkdir -p ~/.config
    dotfiles/setup.sh -v -m
EOF

# Install zsh/prezto config and plugins
RUN /bin/zsh -c ' \
    set -e && \
    git clone --recursive https://github.com/sorin-ionescu/prezto.git ~/.zprezto && \
    setopt EXTENDED_GLOB && \
    for rcfile in ~/.zprezto/runcoms/^README.md(.N); do \
        ln -s "$rcfile" ~/.${rcfile:t}; \
    done && \
    rm -f ~/.zshrc ~/.zpreztorc ~/.bashrc && \
    ln -s ~/dotfiles/zshrc ~/.zshrc && \
    ln -s ~/dotfiles/zpreztorc ~/.zpreztorc && \
    ln -s ~/dotfiles/p10k.zsh ~/.p10k.zsh && \
    ln -s ~/dotfiles/bashrc ~/.bashrc && \
    touch ~/.local.rc'

# Pre-install neovim plugins from lock file
RUN nvim --headless "+Lazy! restore" +qa

# Install Claude Code
RUN curl -fsSL https://claude.ai/install.sh | bash
RUN echo 'export PATH="$HOME/.local/bin:$PATH"' >> $HOME/.local.rc

CMD ["sleep", "infinity"]
