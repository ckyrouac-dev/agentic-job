# Build from repo root: podman build -t quay.io/ckyrouac/sandbox:latest -f sandbox/Dockerfile .

# Build bcvk from source.
# The upstream Fedora repo ships 0.16.0 which predates the --restrict-network
# flag; clone the fork and build until the changes land upstream.
# TODO: switch back to `dnf -y install bcvk` once 0.17+ is in the Fedora repo.
FROM quay.io/fedora/fedora:44 AS bcvk-builder
RUN dnf -y install cargo gcc git openssl-devel && dnf clean all
RUN git clone https://github.com/ckyrouac/bcvk.git /bcvk && \
    cargo build --release --manifest-path /bcvk/Cargo.toml && \
    strip /bcvk/target/release/bcvk

FROM quay.io/fedora/fedora:44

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
    && dnf -y copr enable dejan/lazygit \
    && xargs dnf -y install < /run/packages \
    && dnf clean all \
    && rm /run/packages

# Create supervisor and sandbox users (required by OpenShell)
RUN groupadd -r supervisor && useradd -r -g supervisor -s /usr/sbin/nologin supervisor && \
    groupadd --gid 1000 sandbox && useradd --uid 1000 --gid 1000 --create-home --home-dir /sandbox -s /bin/zsh sandbox && \
    usermod -aG libvirt,kvm sandbox && \
    echo "sandbox:100000:65536" >> /etc/subuid && \
    echo "sandbox:100000:65536" >> /etc/subgid && \
    echo 'sandbox ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/sandbox

# Install cargo-vendor-filterer for RPM builds
RUN cargo install cargo-vendor-filterer && \
    cp /root/.cargo/bin/cargo-vendor-filterer /usr/local/bin/ && \
    chmod 755 /usr/local/bin/cargo-vendor-filterer

# Install Claude Code system-wide
RUN curl -fsSL https://claude.ai/install.sh | bash && \
    cp /root/.local/bin/claude /usr/local/bin/claude && \
    chmod 755 /usr/local/bin/claude

# Install OpenCode system-wide
RUN curl -fsSL https://opencode.ai/v2/install | bash && \
    cp /root/.opencode/bin/opencode /usr/local/bin/opencode && \
    chmod 755 /usr/local/bin/opencode

# Install CodeGraph system-wide.
# The install script bundles a vendored Node runtime inside CODEGRAPH_INSTALL_DIR;
# the launcher in CODEGRAPH_BIN_DIR is a symlink into that bundle, so both must
# live in permanent system paths rather than being copied out of /root.
RUN export CODEGRAPH_INSTALL_DIR=/usr/local/lib/codegraph && \
    export CODEGRAPH_BIN_DIR=/usr/local/bin && \
    curl -fsSL https://raw.githubusercontent.com/colbymchenry/codegraph/main/install.sh | sh

# Configure git for sandbox user
COPY --chown=sandbox:sandbox sandbox/gitconfig /sandbox/.gitconfig

# MCP server configuration for Claude Code (service-gator on host)
COPY --chown=sandbox:sandbox sandbox/mcp.json /sandbox/.mcp.json

# Install Neovim 0.12 from upstream release tarball (Fedora 43 repos only carry 0.11.x)
RUN NVIM_VERSION=0.12.3 && \
    curl -fsSL "https://github.com/neovim/neovim/releases/download/v${NVIM_VERSION}/nvim-linux-x86_64.tar.gz" \
        -o /tmp/nvim.tar.gz && \
    tar -C /usr/local --strip-components=1 -xzf /tmp/nvim.tar.gz && \
    rm /tmp/nvim.tar.gz

# Install Neovim configuration and pre-install plugins
COPY --chown=sandbox:sandbox nvim /sandbox/.config/nvim
RUN mkdir -p /sandbox/.local/share/nvim /sandbox/.local/state/nvim /sandbox/.cache/nvim && \
    chown -R sandbox:sandbox /sandbox/.local /sandbox/.cache
RUN HOME=/sandbox su -s /bin/bash sandbox -c \
    'nvim --headless "+Lazy! sync" +qa && \
     cd /sandbox/.local/share/nvim/lazy/nvim-treesitter && \
     nvim -l scripts/install-parsers.lua --update all'

# Pre-install Mason language servers (avoids runtime downloads blocked by sandbox network policy)
# GOTOOLCHAIN=auto lets Go download the toolchain version required by gopls.
# gopls/goimports/delve are built via `go install`, which leaves the Go build
# cache and module cache behind under $HOME; the compiled binaries land in
# Mason's own bin dir, so these caches aren't needed at runtime. They're
# removed in this same layer (~2.5GB, ~90k files) to keep the image's
# /sandbox content small — OpenShell copies this into a fresh volume on a
# sandbox's first start, and a bloated /sandbox makes that copy slow enough
# to trip client-side start timeouts.
RUN su -s /bin/bash -l sandbox -c \
    'export GOTOOLCHAIN=auto && nvim --headless \
      -c "lua vim.defer_fn(function() vim.cmd([[quitall]]) end, 90000)" \
      -c "MasonInstall lua-language-server stylua gopls goimports delve jq clangd yaml-language-server pyright"' && \
    rm -rf /sandbox/go/pkg /sandbox/.cache/go-build

# Setup zsh for sandbox user
COPY --chown=sandbox:sandbox . /sandbox/dotfiles/
RUN HOME=/sandbox su -s /bin/bash sandbox -c '\
    git clone --recursive https://github.com/sorin-ionescu/prezto.git /sandbox/.zprezto && \
    ln -s /sandbox/.zprezto/runcoms/zshenv /sandbox/.zshenv && \
    ln -sf /sandbox/.zprezto/runcoms/zprofile /sandbox/.zprofile && \
    ln -s /sandbox/.zprezto/runcoms/zlogin /sandbox/.zlogin && \
    ln -s /sandbox/.zprezto/runcoms/zlogout /sandbox/.zlogout && \
    ln -sf /sandbox/dotfiles/zshrc /sandbox/.zshrc && \
    ln -s /sandbox/dotfiles/p10k.zsh /sandbox/.p10k.zsh && \
    ln -s /sandbox/dotfiles/zpreztorc /sandbox/.zpreztorc && \
    touch /sandbox/.local.rc'

# Pre-install gitstatusd for powerlevel10k (avoids runtime download blocked by sandbox network)
RUN mkdir -p /sandbox/.cache/gitstatus && \
    curl -fsSL https://github.com/romkatv/gitstatus/releases/download/v1.5.4/gitstatusd-linux-x86_64.tar.gz | \
    tar -xz -C /sandbox/.cache/gitstatus && \
    chown -R sandbox:sandbox /sandbox/.cache/gitstatus

RUN dnf -y install podman fuse-overlayfs slirp4netns passt crun && \
    chmod u+s /usr/bin/newuidmap /usr/bin/newgidmap

# Install the OpenShift CLI (oc). Not packaged in Fedora repos, so pull the
# official static binary tarball (same pattern as the Neovim install below).
RUN curl -fsSL "https://mirror.openshift.com/pub/openshift-v4/x86_64/clients/ocp/stable/openshift-client-linux.tar.gz" \
        -o /tmp/oc.tar.gz && \
    tar -C /usr/local/bin -xzf /tmp/oc.tar.gz oc kubectl && \
    rm /tmp/oc.tar.gz && \
    chmod 755 /usr/local/bin/oc /usr/local/bin/kubectl

# Configure podman for rootless operation inside sandbox
RUN mkdir -p /sandbox/.config/containers && \
    echo '[storage]' > /sandbox/.config/containers/storage.conf && \
    echo 'driver = "overlay"' >> /sandbox/.config/containers/storage.conf && \
    echo 'graphroot = "/sandbox/.local/share/containers/storage"' >> /sandbox/.config/containers/storage.conf && \
    echo 'runroot = "/tmp/containers-user"' >> /sandbox/.config/containers/storage.conf && \
    echo '[storage.options.overlay]' >> /sandbox/.config/containers/storage.conf && \
    echo 'mount_program = "/usr/bin/fuse-overlayfs"' >> /sandbox/.config/containers/storage.conf && \
    chown -R sandbox:sandbox /sandbox/.config/containers

# The launcher bind-mounts only the host user-session libvirt socket here.
RUN mkdir -p /sandbox/.local/run/libvirt && \
    touch /sandbox/.local/run/libvirt/session.sock && \
    chown -R sandbox:sandbox /sandbox/.local/run && \
    chmod 700 /sandbox/.local/run

# Install bcvk built from source in the builder stage above.
COPY --from=bcvk-builder --chmod=755 /bcvk/target/release/bcvk /usr/bin/bcvk

# OpenCode configuration (rewritten at sandbox creation by tmux-sandbox to
# route through inference.local and auto-approve permissions).
COPY --chown=sandbox:sandbox dotconfig/opencode/opencode.json /sandbox/.config/opencode/opencode.json

# Wire CodeGraph into the sandbox agents (opencode, claude).
# Runs after /sandbox and ~/.config/opencode/ exist so agent auto-detection works.
# Note: opencode.json is overwritten at sandbox creation time by tmux-sandbox;
# rewrite_config_for_sandbox in agent/opencode.rs preserves the mcp entry.
RUN HOME=/sandbox su -s /bin/bash sandbox -c \
    '/usr/local/bin/codegraph install --yes'

# Install uv (fast Python package/tool manager) system-wide.
RUN curl -fsSL https://astral.sh/uv/install.sh | env UV_INSTALL_DIR=/usr/local/bin sh

# Install the Testing Farm CLI (tft-cli, provides the `testing-farm` command)
# as a uv tool for the sandbox user. Lands in /sandbox/.local/bin/testing-farm.
RUN HOME=/sandbox su -s /bin/bash sandbox -c \
    'uv tool install tft-cli'

# Install headroom-ai (context compression proxy) as a uv tool for the sandbox user.
# [proxy] extra is sufficient for running `headroom proxy --port 8787`.
RUN HOME=/sandbox su -s /bin/bash sandbox -c \
    'uv tool install --python 3.13 "headroom-ai[proxy]"'

# Exec zsh as default interactive shell (OpenShell overrides login shell to bash).
# Use a wrapper bashrc (not a symlink) that sources the dotfiles bashrc and execs zsh.
# This covers both login shells (.bash_profile sources .bashrc) and non-login shells.
COPY --chown=sandbox:sandbox sandbox/bash_profile /sandbox/.bash_profile
COPY --chown=sandbox:sandbox sandbox/bashrc /sandbox/.bashrc

COPY --chmod=755 sandbox/entrypoint.sh /entrypoint.sh

COPY --from=infisical/agent-vault:latest /usr/local/bin/agent-vault /usr/local/bin/agent-vault

ENV HOME=/sandbox USER=sandbox SHELL=/bin/zsh
WORKDIR /sandbox
USER sandbox

ENTRYPOINT ["/entrypoint.sh"]
CMD ["sleep", "infinity"]
