# Switching the opencode/Claude Vertex AI Project

How the Google Cloud Vertex AI project ID and credentials flow through
opencode, Claude Code, OpenShell, and tmux-sandbox, and what to change to
point everything at a different Vertex project.

## How it's wired today

- **Host/toolbox** (they share `$HOME`, so one edit covers both): `~/.zshrc`
  -> `~/.bashrc` -> sources `~/.local.rc`, which exports all the Vertex env
  vars used directly by opencode/Claude Code.
- **tmux-sandbox containers**: never talk to Vertex AI directly.
  `src/sandbox/agent/opencode.rs` rewrites `opencode.json` inside the sandbox
  to point at `https://inference.local` (the OpenShell gateway), so Vertex
  credentials/project live in **OpenShell's `vertex-local` provider**, not in
  the sandbox or in the tmux-sandbox repo.

## Files/commands to change

### 1. `~/.local.rc`

Not tracked in this dotfiles repo (personal secrets file), but shared by the
host and all toolboxes since `$HOME` is shared.

```sh
export ANTHROPIC_VERTEX_PROJECT_ID=<new-project>
export GOOGLE_CLOUD_PROJECT=<new-project>
export vertex_project=<new-project>
# also update if the new project needs a different region:
export CLOUD_ML_REGION=global
export VERTEX_LOCATION=global
# only change if switching GCP account/identity, not just project:
export GOOGLE_APPLICATION_CREDENTIALS=/var/home/chris/.config/gcloud/legacy_credentials/<account>/adc.json
```

Re-source (`source ~/.local.rc`) or open a new shell for this to take
effect. This is what makes `opencode` (running directly on host/toolbox with
`google-vertex-anthropic/...` models) and Claude Code use the new project.

### 2. gcloud config (only if credentials/account also need to change)

- `gcloud config set project <new-project>` - updates
  `~/.config/gcloud/configurations/config_default`
- `gcloud auth application-default login` - regenerates
  `~/.config/gcloud/application_default_credentials.json` if switching to a
  different GCP identity that isn't already authorized for the new project.
  If it's the same account and it already has access to the new project,
  this can be skipped.

### 3. OpenShell's `vertex-local` provider

This is the one that matters for **tmux-sandbox**, since sandboxes route
through it. It's stored server-side in
`~/.config/openshell/gateway/openshell.db` (sqlite), not a plain config
file, so it must be updated via CLI, not by hand-editing a file:

```sh
openshell provider delete vertex-local
openshell provider create --name vertex-local --type google-vertex-ai \
  --from-gcloud-adc \
  --config VERTEX_AI_PROJECT_ID="${vertex_project}" \
  --config VERTEX_AI_REGION=global
```

Do this after steps 1/2 so `$vertex_project` and ADC already reflect the new
project.

### 4. `~/.config/opencode/opencode.json`

No changes needed. The `google-vertex-anthropic/...` / `google-vertex/...`
model strings don't embed a project ID; the project comes from the env vars
in `~/.local.rc`.

### 5. tmux-sandbox repo

No changes needed. `src/sandbox/agent/opencode.rs` and
`src/sandbox/credentials.rs` never reference a GCP project ID or Vertex
credentials - sandboxes only need `https://inference.local` /
`localhost:8787` reachable, and OpenShell (step 3) handles the actual Vertex
auth on their behalf.

## Sanity check

After making the changes:

```sh
openshell sandbox create --name project-switch-test --provider vertex-local
openshell sandbox connect project-switch-test   # confirm inference works, then delete
openshell sandbox delete project-switch-test --purge
```
