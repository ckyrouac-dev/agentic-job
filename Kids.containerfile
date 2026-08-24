ARG BASE_IMAGE=ghcr.io/ckyrouac/dotfiles/bootc-base:latest
FROM ${BASE_IMAGE}

# Preflight: refuse to build at all if the base image already has a
# corrupted sqlite rpmdb (an intermittent dnf5/rpm-6 build bug has produced
# such images before; podman resolves FROM against the local image store,
# so a locally cached bad base is used even when the registry copy is
# healthy). Without this check the failure only surfaces minutes later as a
# bare "[RPM] INSERT ... database disk image is malformed" during the first
# dnf transaction, which says nothing about where the problem actually is.
RUN <<EOF
    set -euxo pipefail
    python3 -c 'import sqlite3, sys
result = sqlite3.connect("file:/usr/share/rpm/rpmdb.sqlite?mode=ro", uri=True).execute("PRAGMA quick_check").fetchone()[0]
print("rpmdb preflight:", result)
sys.exit(0 if result == "ok" else 1)' || {
        echo "FATAL: the base image has a corrupted /usr/share/rpm/rpmdb.sqlite." >&2
        echo "Rebuild or repair bootc-base first; do not build kids images on top of it." >&2
        exit 1
    }
EOF

COPY ./bootc/Kids/usr /usr
COPY ./bootc/Kids/etc /etc

# Parental controls (malcontent) and kid-friendly educational applications.
# Family-safe DNS filtering is configured via NetworkManager's global-dns
# override (see /etc/NetworkManager/conf.d/global-dns.conf) rather than a
# local dnsmasq instance, since NetworkManager still leaks DHCP-provided DNS
# servers into a plain dnsmasq.d override, letting them race the filtered
# servers.
RUN <<EOF
    set -euxo pipefail
    dnf install -y \
        malcontent \
        malcontent-control \
        malcontent-pam \
        malcontent-tools \
        tuxpaint \
        tuxpaint-stamps \
        tuxmath \
        tuxtype2
    dnf clean all
    # Fail fast if this transaction corrupted the rpmdb (intermittent
    # dnf5/rpm-6 bug) instead of baking the poison into a layer.
    python3 -c 'import sqlite3, sys
result = sqlite3.connect("file:/usr/share/rpm/rpmdb.sqlite?mode=ro", uri=True).execute("PRAGMA quick_check").fetchone()[0]
print("rpmdb check:", result)
sys.exit(0 if result == "ok" else 1)' || {
        echo "FATAL: rpmdb.sqlite corrupted after installing kids apps." >&2
        exit 1
    }
EOF

# Remove web browsers, terminal emulators, launchers, and Flatpak so the
# zoey account has no way to open a shell, browse without going through the
# DNS filter, or sideload arbitrary applications (Flatpak user installs
# don't require root and would otherwise bypass the restrictions here).
# Browsers are removed because their built-in DNS-over-HTTPS support would
# otherwise bypass the DNS filtering and the port-853 DoT block below. The
# base image is read-only (bootc), so none of this can be reinstalled
# without an admin rebasing the system.
RUN <<EOF
    set -euxo pipefail
    for pkg in firefox google-chrome-stable google-chrome-beta \
        alacritty kitty fuzzel rofi-wayland xterm gnome-terminal \
        gnome-console flatpak; do
        if rpm -q "$pkg" >/dev/null 2>&1; then
            dnf remove -y "$pkg"
        fi
    done
    dnf clean all
    # See the check in the kids-apps step above: fail fast on corruption.
    python3 -c 'import sqlite3, sys
result = sqlite3.connect("file:/usr/share/rpm/rpmdb.sqlite?mode=ro", uri=True).execute("PRAGMA quick_check").fetchone()[0]
print("rpmdb check:", result)
sys.exit(0 if result == "ok" else 1)' || {
        echo "FATAL: rpmdb.sqlite corrupted after removing browsers." >&2
        exit 1
    }
EOF

# Block DNS-over-TLS (port 853) so the family-safe DNS filtering above
# can't be trivially bypassed by an app using encrypted DNS. DNS-over-HTTPS
# (443) can't be blocked without also breaking normal HTTPS, but web
# browsers (the main DoH vector) are removed above.
RUN <<EOF
    set -euxo pipefail
    firewall-offline-cmd --direct --add-rule ipv4 filter OUTPUT 0 -p tcp --dport 853 -j REJECT
    firewall-offline-cmd --direct --add-rule ipv6 filter OUTPUT 0 -p tcp --dport 853 -j REJECT
    systemctl enable firewalld
EOF

# Restricted "zoey" account: a real login shell is required for GDM/
# gnome-session to start a graphical session (/sbin/nologin would kill the
# session immediately after login). Terminal emulators are removed above,
# and /etc/profile.d/99-zoey-tty-lockdown.sh drops straight to nologin if
# the account is ever used from a plain text virtual console instead of the
# graphical desktop. The account is not added to `wheel` or any admin
# group, a polkit rule denies it all administrative actions (see
# /usr/share/polkit-1/rules.d/50-deny-zoey-admin.rules), and SSH login is
# denied (see /etc/ssh/sshd_config.d/10-deny-zoey.conf). Its home directory
# is only readable/writable by itself.
RUN <<EOF
    set -euxo pipefail
    useradd -m -s /bin/bash zoey
    chmod 700 /home/zoey
EOF
