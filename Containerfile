# Build stage for bootc (disabled to save CI disk space)
# FROM quay.io/fedora/fedora-bootc:43 AS bootc-builder
# RUN dnf install -y git rust cargo dnf5-command\(builddep\) && \
#     git clone --depth 1 https://github.com/bootc-dev/bootc.git /bootc-src && \
#     cd /bootc-src && ./ci/installdeps.sh && \
#     dnf clean all
# WORKDIR /bootc-src
# ENV CARGO_HOME=/tmp/cargo
# RUN cargo build --release

FROM quay.io/fedora/fedora-bootc:44

# COPY --from=bootc-builder /bootc-src/target/release/bootc /usr/bin/bootc

COPY ./fonts/UbuntuMono /usr/share/fonts
COPY ./fonts/JetBrainsMonoNerdFont /usr/share/fonts

COPY ./bootc/etc /etc
COPY ./bootc/usr /usr

COPY . /usr/share/dotfiles

RUN <<EOF
    set -euxo pipefail
    dnf install -y https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-$(rpm -E %fedora).noarch.rpm
    dnf -y install fedora-workstation-repositories 'dnf5-command(config-manager)'
    dnf config-manager setopt google-chrome.enabled=1
    # Google's published signing key (dl.google.com/linux/linux_signing_key.pub)
    # is one certificate carrying every subkey it has ever rotated through,
    # several of which are long expired. dnf5's OpenPGP verification rejects
    # the whole certificate if any subkey is expired, even though the
    # packages are actually signed with one of the still-valid subkeys, so
    # gpgcheck must be disabled for this repo specifically until that dnf5
    # behavior changes or Google trims the key. Packages still come over
    # HTTPS directly from dl.google.com, so this only drops RPM-level
    # signature verification, not transport authenticity.
    dnf config-manager setopt google-chrome.gpgcheck=0
    dnf config-manager addrepo --from-repofile=https://download.docker.com/linux/fedora/docker-ce.repo
    dnf -y group install gnome-desktop
    dnf clean all
    # Confirmed via a same-container check (rpm -qa succeeded right here,
    # before this layer was committed) that the rpmdb is fine at this
    # point, yet reads as corrupted ("database disk image is malformed")
    # in the very next layer. That means the corruption is introduced by
    # podman/buildah's layer commit itself after a transaction this large
    # (2.3GB), not by anything in the dnf transaction - almost certainly
    # dirty pages (rpm's sqlite rpmdb is mmap'd) not fully flushed to disk
    # before the layer is snapshotted. Force a sync so the on-disk bytes
    # buildah reads to build the layer are guaranteed consistent.
    sync
    # Detection half of the fix (sync is prevention): quick_check walks
    # every btree, catching damage in tables like Dirnames/Sha1header that
    # plain reads (rpm -qa) sail straight past. Read-only open so a missing
    # db file cannot silently pass as ok. Aborting here keeps a corrupted
    # image from ever being tagged or pushed.
    python3 -c 'import sqlite3, sys
result = sqlite3.connect("file:/usr/share/rpm/rpmdb.sqlite?mode=ro", uri=True).execute("PRAGMA quick_check").fetchone()[0]
print("rpmdb check:", result)
sys.exit(0 if result == "ok" else 1)' || {
        echo "FATAL: rpmdb.sqlite is corrupted; aborting so a broken image is never tagged." >&2
        exit 1
    }
EOF

RUN <<EOF
    set -euxo pipefail
    dnf -y copr enable atim/lazygit

    # Install in batches of 5 (same workaround as Claude.containerfile).
    # extra-packages mixes several repos (Fedora, RPM Fusion, Google Chrome,
    # Docker CE, the lazygit copr) into one list; a single giant transaction
    # that also has to fetch and import a new repo's GPG key partway through
    # (e.g. the lazygit copr key, fetched from a remote URL late in a
    # 1600+ package transaction) can corrupt the sqlite-backed rpmdb
    # ("database disk image is malformed"). Small batches keep each
    # transaction short enough that a mid-transaction key import doesn't
    # hit this.
    #
    # Batches alone proved insufficient though: a bootc-base built with them
    # still shipped a corrupted db (Dirnames/Sha1header btrees, 2026-08-21),
    # which then poisoned every downstream containerfile build. So verify
    # integrity after every transaction and die at the exact offending batch.
    check_rpmdb() {
        python3 -c 'import sqlite3, sys
result = sqlite3.connect("file:/usr/share/rpm/rpmdb.sqlite?mode=ro", uri=True).execute("PRAGMA quick_check").fetchone()[0]
print("rpmdb check:", result)
sys.exit(0 if result == "ok" else 1)' || {
            echo "FATAL: rpmdb.sqlite corrupted after installing: ${1:-<unknown>}" >&2
            exit 1
        }
    }
    packages=()
    while IFS= read -r pkg; do
        if [ -n "$pkg" ]; then
            packages+=("$pkg")
            if [ ${#packages[@]} -eq 5 ]; then
                dnf install -y "${packages[@]}"
                dnf clean all
                check_rpmdb "${packages[*]}"
                packages=()
            fi
        fi
    done < <(grep -v '^$' /usr/share/dotfiles/bootc/extra-packages)
    if [ ${#packages[@]} -gt 0 ]; then
        dnf install -y "${packages[@]}"
        dnf clean all
        check_rpmdb "${packages[*]}"
    fi

    # See the sync comment in the previous RUN block: flush before this
    # layer commits too.
    sync
EOF

RUN <<EOF
    set -euxo pipefail
    NVIM_VERSION=0.12.3
    curl -fsSL "https://github.com/neovim/neovim/releases/download/v${NVIM_VERSION}/nvim-linux-x86_64.tar.gz" \
        -o /tmp/nvim.tar.gz
    tar -C /usr/local --strip-components=1 -xzf /tmp/nvim.tar.gz
    rm /tmp/nvim.tar.gz
EOF

RUN <<EOF
    set -euxo pipefail
    curl -o insync.rpm https://cdn.insynchq.com/builds/linux/3.9.5.60024/insync-3.9.5.60024-fc42.x86_64.rpm
    dnf install -y --nogpgcheck ./insync.rpm
    rm insync.rpm

    # See the check_rpmdb comments above: fail fast on rpmdb corruption.
    python3 -c 'import sqlite3, sys
result = sqlite3.connect("file:/usr/share/rpm/rpmdb.sqlite?mode=ro", uri=True).execute("PRAGMA quick_check").fetchone()[0]
print("rpmdb check:", result)
sys.exit(0 if result == "ok" else 1)' || {
        echo "FATAL: rpmdb.sqlite corrupted after installing insync." >&2
        exit 1
    }

    curl -o keymapp.tar.gz https://oryx.nyc3.cdn.digitaloceanspaces.com/keymapp/keymapp-latest.tar.gz
    tar -xvf keymapp.tar.gz
    rm keymapp.tar.gz
    mv keymapp /usr/bin/keymapp
    mv icon.png /usr/share/icons/keymapp.png

    fc-cache /usr/share/fonts
EOF

# Brother MFC-7860DW printer drivers
RUN <<EOF
    set -euxo pipefail
    dnf install -y cups ghostscript glibc.i686
    curl -o mfc7860dwlpr.rpm https://download.brother.com/pub/com/linux/linux/dlf/mfc7860dwlpr-2.1.0-1.i386.rpm
    curl -o cupswrapperMFC7860DW.rpm https://download.brother.com/pub/com/linux/linux/dlf/cupswrapperMFC7860DW-2.0.4-2.i386.rpm
    rpm -ihv --nodeps --nodigest ./mfc7860dwlpr.rpm
    rpm -ihv --nodeps --nodigest ./cupswrapperMFC7860DW.rpm
    # Run cupswrapper setup to generate PPD and CUPS filter files.
    # The script's post-install runs backgrounded and gets killed before finishing.
    # Run it directly here, ignoring errors from lpadmin/service restart (no CUPS in build).
    bash /usr/local/Brother/Printer/MFC7860DW/cupswrapper/cupswrapperMFC7860DW-2.0.4 || true
    rm mfc7860dwlpr.rpm cupswrapperMFC7860DW.rpm
    dnf clean all

    # See the check_rpmdb comments above: fail fast on rpmdb corruption.
    python3 -c 'import sqlite3, sys
result = sqlite3.connect("file:/usr/share/rpm/rpmdb.sqlite?mode=ro", uri=True).execute("PRAGMA quick_check").fetchone()[0]
print("rpmdb check:", result)
sys.exit(0 if result == "ok" else 1)' || {
        echo "FATAL: rpmdb.sqlite corrupted after installing brother drivers." >&2
        exit 1
    }
EOF

RUN <<EOF
    set -euxo pipefail
    KERNEL_VERSION=$(rpm -q "kernel" --queryformat '%{VERSION}-%{RELEASE}.%{ARCH}')
    dnf -y install "kernel-devel-${KERNEL_VERSION}" kmod-nvidia xorg-x11-drv-nvidia-cuda nvidia-container-toolkit
    akmods --force --kernels "$KERNEL_VERSION" --kmod "nvidia"
    systemctl disable akmods.service
    systemctl disable akmods-shutdown.service
    rm /usr/lib/systemd/system/akmods.service
    rm /usr/lib/systemd/system/akmods-shutdown.service
    dnf clean all

    # See the check_rpmdb comments above: fail fast on rpmdb corruption.
    python3 -c 'import sqlite3, sys
result = sqlite3.connect("file:/usr/share/rpm/rpmdb.sqlite?mode=ro", uri=True).execute("PRAGMA quick_check").fetchone()[0]
print("rpmdb check:", result)
sys.exit(0 if result == "ok" else 1)' || {
        echo "FATAL: rpmdb.sqlite corrupted after installing nvidia/kmod packages." >&2
        exit 1
    }
EOF

# Final gate before tagging: no matter which transaction above corrupted
# the db (or whether it happened at layer-commit time, which an in-step
# check can miss), fail here so a poisoned image is never tagged or pushed.
# Downstream containerfiles inherit this db wholesale; corruption there
# surfaces much later as a confusing dnf failure - exactly what broke the
# bootc-kids build on 2026-08-21.
RUN <<EOF
    set -euxo pipefail
    python3 -c 'import sqlite3, sys
result = sqlite3.connect("file:/usr/share/rpm/rpmdb.sqlite?mode=ro", uri=True).execute("PRAGMA quick_check").fetchone()[0]
print("rpmdb final check:", result)
sys.exit(0 if result == "ok" else 1)' || {
        echo "FATAL: rpmdb.sqlite is corrupted; refusing to tag this image." >&2
        exit 1
    }
EOF

RUN <<EOF
    set -euxo pipefail
    systemctl enable sshd lm_sensors libvirtd.socket libvirtd.service docker setup-brother-printer rasdaemon kdump
    systemctl set-default graphical.target
    rm /usr/lib/systemd/system/bootc-fetch-apply-updates.service
    rm /usr/lib/systemd/system/bootc-fetch-apply-updates.timer
    rm /usr/lib/systemd/system/default.target.wants/bootc-fetch-apply-updates.timer
EOF
