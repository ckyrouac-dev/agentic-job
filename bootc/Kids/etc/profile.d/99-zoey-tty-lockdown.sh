# The "zoey" account needs a real login shell (/bin/bash) for GDM/
# gnome-session to start a graphical session, but that same shell would
# otherwise give a full unrestricted terminal if someone switched to a
# plain text virtual console (e.g. Ctrl+Alt+F3) and logged in there.
#
# Graphical sessions have $DISPLAY or $WAYLAND_DISPLAY set before a user
# shell starts; a bare tty login has neither. Bail out to nologin in that
# case so the "zoey" account can only ever be used from the graphical
# desktop.
if [ "$(id -un 2>/dev/null)" = "zoey" ] && [ -z "$DISPLAY" ] && [ -z "$WAYLAND_DISPLAY" ]; then
    exec /sbin/nologin
fi
