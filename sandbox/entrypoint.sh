#!/bin/sh

# OpenShell writes credentials as a flat file at /sandbox/.credentials,
# but Claude Code expects /sandbox/.credentials/adc.json
if [ -f /sandbox/.credentials ]; then
    mv /sandbox/.credentials /tmp/.credentials.tmp
    mkdir -p /sandbox/.credentials
    mv /tmp/.credentials.tmp /sandbox/.credentials/adc.json
fi

exec "$@"
