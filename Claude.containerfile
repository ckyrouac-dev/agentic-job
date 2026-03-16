ARG BASE_IMAGE=quay.io/fedora/fedora:43
FROM ${BASE_IMAGE}

# System packages: dev tools + neovim deps + tmux deps
RUN dnf install -y \
    git curl findutils \
    neovim python3-neovim \
    tmux zsh \
    ripgrep fd-find fzf \
    tig diff-so-fancy shellcheck lazygit \
    gcc gcc-c++ make automake \
    && dnf clean all

RUN useradd -m -s /bin/bash claude

# Copy dotfiles repo into image
COPY --chown=claude:claude . /home/claude/dotfiles

# Install dotfiles: nvim, tmux, misc (no gnome, no terminal, no langs)
USER claude
WORKDIR /home/claude
RUN dotfiles/setup.sh -v -x -m

# Install Claude Code
RUN curl -fsSL https://claude.ai/install.sh | bash
RUN echo 'export PATH="$HOME/.local/bin:$PATH"' >> $HOME/.bashrc

CMD ["sleep", "infinity"]
