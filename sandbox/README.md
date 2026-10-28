# sandbox image

`Dockerfile` here defines the container image run by `bin/ai-sandbox.sh`.

Build (from repo root):

    podman build -t quay.io/ckyrouac/sandbox:latest -f sandbox/Dockerfile .

Push to Quay re-tagged as `quay.io/ckyrouac/ai-sandbox:latest` — the name the
launcher pulls (`SANDBOX_IMAGE` in `bin/ai-sandbox.sh`). No file in this repo
contains the `ai-sandbox` tag; it exists only as a registry tag.

## Launcher contract

`bin/ai-sandbox.sh` depends on specifics of this image:

- `sandbox` user, uid/gid 1000, home `/sandbox`; container runs as it
- `/sandbox/.local/run/libvirt/session.sock` — when a safe host user-session
  libvirt socket is available, it is bind-mounted here read-only and selected
  with `LIBVIRT_DEFAULT_URI`. Libvirt is optional; without a safe socket, the
  launcher creates and sets up the sandbox without the URI or mount.
- `/sandbox/AGENTS.md` — created during preparation of a new container by the
  launcher, with the selected `/sandbox/<project>` checkout paths in picker
  order. It is written as the `sandbox` user via a temporary file and atomic
  rename; an error creating it fails container preparation. Reusing an existing
  container does not rewrite this file.
- `/usr/local/bin/agent-vault` — talks to `AGENT_VAULT_ADDR` on the host
- GitHub SSH-style remotes (`git@github.com:` and `ssh://git@github.com/`) are
  rewritten to `https://github.com/` through container-only `GIT_CONFIG_*`
  environment variables. These settings contain no credentials; the launcher
  does not pass a GitHub token, credential, or HTTP proxy environment variable.
- nested rootless Podman: fuse-overlayfs storage, setuid newuidmap/newgidmap
- `ENTRYPOINT /entrypoint.sh`, `CMD sleep infinity`
