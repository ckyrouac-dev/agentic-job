# Toolbox

Toolbox images built from this repository configure Podman to use the host
user's Podman service socket by default, so plain `podman` commands in those
containers operate on the host's containers. This default is scoped to the
Toolbox images; it does not change Podman behavior on the host.

After updating the image configuration, rebuild the relevant Toolbox image and
recreate containers from it for the setting to take effect. Existing containers
do not pick up the new image configuration automatically.
