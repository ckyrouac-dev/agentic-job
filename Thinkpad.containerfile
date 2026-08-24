FROM ghcr.io/ckyrouac/dotfiles/bootc-base:latest

COPY ./bootc/Thinkpad/usr /usr

RUN <<EOF
    set -euxo pipefail
    dnf -y install iwlwifi-mvm-firmware iwlwifi-dvm-firmware alsa-sof-firmware intel-audio-firmware alsa-ucm
    dnf clean all
    # Fail fast on the intermittent dnf5/rpm-6 rpmdb corruption bug instead
    # of baking a poisoned db into this layer (see Containerfile for detail).
    python3 -c 'import sqlite3, sys
result = sqlite3.connect("file:/usr/share/rpm/rpmdb.sqlite?mode=ro", uri=True).execute("PRAGMA quick_check").fetchone()[0]
print("rpmdb check:", result)
sys.exit(0 if result == "ok" else 1)' || {
        echo "FATAL: rpmdb.sqlite corrupted after installing thinkpad firmware." >&2
        exit 1
    }
    mkdir -p /usr/lib/systemd/user/default.target.wants
    ln -sf /usr/lib/systemd/user/alsa-unmute-sof.service /usr/lib/systemd/user/default.target.wants/alsa-unmute-sof.service
EOF
