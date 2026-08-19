ARG BASE_IMAGE=ghcr.io/ckyrouac/dotfiles/bootc-base:latest
FROM ${BASE_IMAGE}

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
        gcompris-qt \
        gcompris-qt-activities \
        tuxpaint \
        tuxpaint-stamps \
        tuxmath \
        tuxtype2 \
        ktuberling
    dnf clean all
EOF

# Remove web browsers, terminal emulators, launchers, and Flatpak so the
# kids account has no way to open a shell, browse without going through the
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

# Restricted "kids" account: a real login shell is required for GDM/
# gnome-session to start a graphical session (/sbin/nologin would kill the
# session immediately after login). Terminal emulators are removed above,
# and /etc/profile.d/99-kids-tty-lockdown.sh drops straight to nologin if
# the account is ever used from a plain text virtual console instead of the
# graphical desktop. The account is not added to `wheel` or any admin
# group, a polkit rule denies it all administrative actions (see
# /usr/share/polkit-1/rules.d/50-deny-kids-admin.rules), and SSH login is
# denied (see /etc/ssh/sshd_config.d/10-deny-kids.conf). Its home directory
# is only readable/writable by itself.
RUN <<EOF
    set -euxo pipefail
    useradd -m -s /bin/bash kids
    chmod 700 /home/kids
EOF
