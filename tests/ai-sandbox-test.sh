#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(cd -- "$SCRIPT_DIR/.." && pwd)
SANDBOX_SCRIPT="$REPO_DIR/bin/ai-sandbox.sh"
TEST_LAUNCHER="$SANDBOX_SCRIPT"

# Session-name validation must happen before resolving HOME or invoking Podman.
OVERLONG_TEST_ROOT=$(mktemp -d)
REALPATH_BIN=$(command -v realpath)
mkdir -p "$OVERLONG_TEST_ROOT/mock-bin"
cat > "$OVERLONG_TEST_ROOT/mock-bin/realpath" <<'MOCK'
#!/usr/bin/env bash
printf 'realpath\n' >> "$FILESYSTEM_LOG"
exec "$REALPATH_BIN" "$@"
MOCK
cat > "$OVERLONG_TEST_ROOT/mock-bin/podman" <<'MOCK'
#!/usr/bin/env bash
printf 'podman\n' >> "$PODMAN_LOG"
MOCK
chmod +x "$OVERLONG_TEST_ROOT/mock-bin/realpath" "$OVERLONG_TEST_ROOT/mock-bin/podman"
overlong_name=$(printf '%065d' 0)
set +e
output=$(env HOME="$OVERLONG_TEST_ROOT" PATH="$OVERLONG_TEST_ROOT/mock-bin:$PATH" \
   REALPATH_BIN="$REALPATH_BIN" FILESYSTEM_LOG="$OVERLONG_TEST_ROOT/filesystem.log" \
   PODMAN_LOG="$OVERLONG_TEST_ROOT/podman.log" "$SANDBOX_SCRIPT" "$overlong_name" \
   --session-id 11111111111111111111111111111111 --workspace-id test \
   --worktree project /unused/checkout /unused/source /unused/marker 2>&1)
rc=$?
set -e
if [[ $rc -eq 0 || $output != *'maximum length is 64 characters'* ]]; then
   echo 'overlong session name was not rejected as expected' >&2
   printf '%s\n' "$output" >&2
   rm -rf -- "$OVERLONG_TEST_ROOT"
   exit 1
fi
if [[ -e $OVERLONG_TEST_ROOT/filesystem.log || -e $OVERLONG_TEST_ROOT/podman.log ]]; then
   echo 'filesystem or Podman operation occurred before rejecting an overlong session name' >&2
   rm -rf -- "$OVERLONG_TEST_ROOT"
   exit 1
fi
rm -rf -- "$OVERLONG_TEST_ROOT"

# Keep the legacy helper's ownership guard covered even when the integration
# tests below skip on hosts without accessible /dev/fuse.
bash "$SCRIPT_DIR/worktree-sessionizer-guard-test.sh"

# Check mount-labeling policy before the /dev/fuse integration-test skip.
# These fixed-string checks cover the source contract even on hosts where
# Podman cannot run the bind-mount integration assertions below.
assert_sandbox_script_contains() {
   local expected=$1 description=$2
   if ! grep -Fq -- "$expected" "$SANDBOX_SCRIPT"; then
      echo "ai-sandbox script is missing expected $description" >&2
      exit 1
   fi
}

assert_sandbox_script_contains \
   "PODMAN_ARGS+=(--mount \"type=bind,src=\${WORKTREE_PATHS[\$i]},dst=/sandbox/\${WORKTREE_PROJECTS[\$i]},rw=true,relabel=shared\")" \
   'shared relabeling for exact checkout mounts'
assert_sandbox_script_contains \
   "PODMAN_ARGS+=(--mount \"type=bind,src=\$gitdir,dst=\$gitdir,rw=true,relabel=shared\")" \
   'shared relabeling for exact Git metadata mounts'
assert_sandbox_script_contains \
   "--mount \"type=bind,src=\$LIBVIRT_SOCKET,dst=\$LIBVIRT_CONTAINER_SOCKET,ro=true\"" \
   'read-only libvirt mount without relabeling'
assert_sandbox_script_contains \
   "if [[ \$SANDBOX_IMAGE_ID =~ ^(sha256:)?([a-f0-9]{64})\$ ]]; then" \
   'bare or prefixed immutable image ID validation'
assert_sandbox_script_contains \
   "SANDBOX_IMAGE_ID=\${BASH_REMATCH[2]}" \
   'normalization of immutable image IDs to bare hexadecimal'
assert_sandbox_script_contains \
   "if [[ \$SANDBOX_UID =~ ^0+\$ || \$SANDBOX_GID =~ ^0+\$ ]]; then" \
   'rejection of root sandbox UID and GID before container creation'
assert_sandbox_script_contains \
   "-c \"printf '%s:%s\\\\n' \\\"\\\$(id -u sandbox)\\\" \\\"\\\$(id -g sandbox)\\\"\"); then" \
   'compact sandbox UID:GID identity preflight'
if grep -Fq -- 'label=disable' "$SANDBOX_SCRIPT" || \
   grep -Fq -- 'relabel=private' "$SANDBOX_SCRIPT"; then
   echo 'ai-sandbox script must not disable SELinux labels or use private relabeling' >&2
   exit 1
fi

# OpenShell may override the passwd shell, so the image also advertises zsh
# through SHELL.
if ! grep -Fq -- 'ENV HOME=/sandbox USER=sandbox SHELL=/bin/zsh' \
   "$REPO_DIR/sandbox/Dockerfile"; then
   echo 'sandbox image must advertise zsh through SHELL' >&2
   exit 1
fi
SHELL_TEST_ROOT=$(mktemp -d)
trap 'rm -rf -- "$SHELL_TEST_ROOT"' EXIT
mkdir -p "$SHELL_TEST_ROOT/mock-bin" "$SHELL_TEST_ROOT/workdir"
cat > "$SHELL_TEST_ROOT/mock-bin/zsh" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$MOCK_ZSH_LOG"
MOCK
chmod +x "$SHELL_TEST_ROOT/mock-bin/zsh"
cat > "$SHELL_TEST_ROOT/source-stub" <<'STUB'
printf 'sourced\n' >> "$SHELL_TEST_SOURCE_LOG"
STUB
# Replace only the image-specific source and working-directory paths so this
# test can exercise the checked-in startup logic on the host. Keep the source
# command in place and point it at a temporary stub to exercise the full flow.
sed \
   -e 's|^source /sandbox/dotfiles/bashrc$|source "$SHELL_TEST_SOURCE"|' \
   -e 's|cd /sandbox|cd "$SHELL_TEST_WORKDIR"|' \
   "$REPO_DIR/sandbox/bashrc" > "$SHELL_TEST_ROOT/bashrc"
if ! env PATH="$SHELL_TEST_ROOT/mock-bin:$PATH" \
   MOCK_ZSH_LOG="$SHELL_TEST_ROOT/zsh.log" \
   SHELL_TEST_SOURCE="$SHELL_TEST_ROOT/source-stub" \
   SHELL_TEST_SOURCE_LOG="$SHELL_TEST_ROOT/source.log" \
   SHELL_TEST_WORKDIR="$SHELL_TEST_ROOT/workdir" \
   bash --noprofile --rcfile "$SHELL_TEST_ROOT/bashrc" -i -c true \
   >"$SHELL_TEST_ROOT/interactive.stdout" \
   2>"$SHELL_TEST_ROOT/interactive.stderr"; then
   echo 'interactive bash startup failed' >&2
   cat "$SHELL_TEST_ROOT/interactive.stderr" >&2
   exit 1
fi
if [[ ! -f $SHELL_TEST_ROOT/zsh.log ]] || \
   [[ $(<"$SHELL_TEST_ROOT/zsh.log") != '-l -i' ]]; then
   echo 'interactive bash without a PTY did not hand off to interactive zsh' >&2
   exit 1
fi
if [[ $(<"$SHELL_TEST_ROOT/source.log") != sourced ]]; then
   echo 'interactive bash startup did not source the configured startup file' >&2
   exit 1
fi
rm -rf -- "$SHELL_TEST_ROOT"
trap - EXIT

TEST_ROOT=$(mktemp -d)
trap 'rm -rf -- "$TEST_ROOT"' EXIT
if [[ ${AI_SANDBOX_TEST_FORCE_NO_FUSE:-} == 1 || \
   ! -c /dev/fuse || ! -r /dev/fuse || ! -w /dev/fuse ]]; then
   # The mocked Podman tests do not require FUSE. Change only the launcher's
   # precondition in this private copy; preserve its --device /dev/fuse args.
   TEST_LAUNCHER="$TEST_ROOT/ai-sandbox-test-launcher.sh"
   python3 - "$SANDBOX_SCRIPT" "$TEST_LAUNCHER" <<'PY'
import pathlib
import sys

source = pathlib.Path(sys.argv[1]).read_text()
precondition = "if [[ ! -c /dev/fuse || ! -r /dev/fuse || ! -w /dev/fuse ]]; then"
if source.count(precondition) != 1:
    raise SystemExit("could not locate the launcher's unique /dev/fuse precondition")
test_precondition = precondition.replace("/dev/fuse", "/dev/null")
if test_precondition.count("/dev/null") != 3:
    raise SystemExit("could not replace every /dev/fuse check in the precondition")
pathlib.Path(sys.argv[2]).write_text(
    source.replace(precondition, test_precondition, 1)
)
PY
   chmod +x "$TEST_LAUNCHER"
fi

HOME_TEST="$TEST_ROOT/home with space"
MOCK_BIN="$TEST_ROOT/mock-bin"
PODMAN_LOG="$TEST_ROOT/podman.log"
SESSION_NAME=feature
SESSION_ID=11111111111111111111111111111111
WORKSPACE_ID='ws:primary/alpha+beta'
SOURCE_REPO="$HOME_TEST/projects/repo"
PRIMARY_WORKTREE="$HOME_TEST/worktrees/$SESSION_NAME/primary"
SIBLING_WORKTREE="$HOME_TEST/worktrees/$SESSION_NAME/sibling"
mkdir -p "$SOURCE_REPO" "$HOME_TEST/worktrees/$SESSION_NAME" \
   "$TEST_ROOT/runtime/libvirt" "$MOCK_BIN"

cat > "$MOCK_BIN/podman" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
if [[ -n ${AGENT_VAULT_TOKEN:-} ]]; then
   echo 'unexpected Agent Vault token in Podman environment' >&2
   exit 90
fi
printf '%s\n' "$*" >> "$PODMAN_LOG"
if [[ $1 == image && $2 == exists ]]; then
   if [[ ${MOCK_IMAGE_PRESENT:-true} == true ]]; then
      exit 0
   fi
   exit 1
fi
if [[ $1 == image && $2 == inspect ]]; then
   printf '%s\n' "${MOCK_IMAGE_ID:-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa}"
   exit
fi
if [[ $1 == pull ]]; then
   exit
fi
if [[ $1 == run && " $* " == *' --entrypoint '* ]]; then
   printf '%s:%s\n' "${MOCK_SANDBOX_UID:-1000}" "${MOCK_SANDBOX_GID:-1000}"
fi
if [[ $1 == exec && ${2:-} == --user && ${3:-} == sandbox && ${4:-} == -i ]]; then
   if [[ ${MOCK_AGENTS_FAIL:-false} == true ]]; then
      exit 1
   fi
   cat > "${AGENTS_INPUT_LOG:-/dev/null}"
fi
MOCK
chmod +x "$MOCK_BIN/podman"

git -C "$SOURCE_REPO" init -q
git -C "$SOURCE_REPO" config user.name Test
git -C "$SOURCE_REPO" config user.email test@example.invalid
printf 'seed\n' > "$SOURCE_REPO/seed"
git -C "$SOURCE_REPO" add seed
git -C "$SOURCE_REPO" commit -qm seed
git -C "$SOURCE_REPO" remote add github-scp git@github.com:example/scp.git
git -C "$SOURCE_REPO" remote add github-ssh ssh://git@github.com/example/ssh.git
git -C "$SOURCE_REPO" worktree add -qb feature-primary "$PRIMARY_WORKTREE"
git -C "$SOURCE_REPO" worktree add -qb feature-sibling "$SIBLING_WORKTREE"

COMMON_GITDIR=$(realpath -e -- "$(git -C "$PRIMARY_WORKTREE" rev-parse --git-common-dir)")
PRIMARY_GITDIR=$(realpath -e -- "$(git -C "$PRIMARY_WORKTREE" rev-parse --absolute-git-dir)")
SIBLING_GITDIR=$(realpath -e -- "$(git -C "$SIBLING_WORKTREE" rev-parse --absolute-git-dir)")
PRIMARY_MARKER="$PRIMARY_GITDIR/.herdr-sessionizer-owner"
SIBLING_MARKER="$SIBLING_GITDIR/.herdr-sessionizer-owner"
printf '%s\n' "$SESSION_ID" > "$PRIMARY_MARKER"
printf '%s\n' "$SESSION_ID" > "$SIBLING_MARKER"

python3 - "$TEST_ROOT/runtime/libvirt/virtqemud-sock" <<'PY'
import socket
import sys

sock = socket.socket(socket.AF_UNIX)
sock.bind(sys.argv[1])
sock.close()
PY

TOKEN_SENTINEL='test-agent-vault-token-must-not-leak-9f47c2'
MOCK_IMAGE_ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
output=$(env -u AI_SANDBOX_WORKTREE_ROOT AGENT_VAULT_TOKEN="$TOKEN_SENTINEL" \
   HOME="$HOME_TEST" XDG_RUNTIME_DIR="$TEST_ROOT/runtime" \
   PATH="$MOCK_BIN:$PATH" PODMAN_LOG="$PODMAN_LOG" \
   AGENTS_INPUT_LOG="$TEST_ROOT/agents-multiple.md" \
   MOCK_IMAGE_ID="$MOCK_IMAGE_ID" MOCK_SANDBOX_UID=985 MOCK_SANDBOX_GID=985 \
   "$TEST_LAUNCHER" "$SESSION_NAME" \
   --session-id "$SESSION_ID" --workspace-id "$WORKSPACE_ID" \
   --worktree primary "$PRIMARY_WORKTREE" "$SOURCE_REPO" "$PRIMARY_MARKER" \
   --worktree sibling "$SIBLING_WORKTREE" "$SOURCE_REPO" "$SIBLING_MARKER" 2>&1)

cat > "$TEST_ROOT/agents-multiple.expected" <<'EXPECTED'
# Sandbox projects

Selected project checkouts:

- `/sandbox/primary`
- `/sandbox/sibling`
EXPECTED
if ! cmp -s -- "$TEST_ROOT/agents-multiple.expected" "$TEST_ROOT/agents-multiple.md"; then
   echo 'generated AGENTS.md did not list all selected projects in picker order' >&2
   cat "$TEST_ROOT/agents-multiple.md" >&2
   exit 1
fi

grep -Fq -- "src=$PRIMARY_WORKTREE,dst=/sandbox/primary,rw=true,relabel=shared" "$PODMAN_LOG"
grep -Fq -- "src=$SIBLING_WORKTREE,dst=/sandbox/sibling,rw=true,relabel=shared" "$PODMAN_LOG"
grep -Fq -- '--workdir /sandbox' "$PODMAN_LOG"
grep -Fq -- "src=$PRIMARY_GITDIR,dst=$PRIMARY_GITDIR,rw=true,relabel=shared" "$PODMAN_LOG"
grep -Fq -- "src=$SIBLING_GITDIR,dst=$SIBLING_GITDIR,rw=true,relabel=shared" "$PODMAN_LOG"
grep -Fq -- "src=$COMMON_GITDIR,dst=$COMMON_GITDIR,rw=true,relabel=shared" "$PODMAN_LOG"
grep -Fq -- "--userns=keep-id:uid=985,gid=985" "$PODMAN_LOG"
grep -Fq -- "chown -R 985:985 /sandbox/.config/opencode" "$PODMAN_LOG"
grep -Fq -- "run --rm --entrypoint /bin/sh $MOCK_IMAGE_ID -c printf '%s:%s\\n' \"\$(id -u sandbox)\" \"\$(id -g sandbox)\"" "$PODMAN_LOG"
container_run=$(grep -F -- 'run -d ' "$PODMAN_LOG")
for expected in \
   '--env GIT_CONFIG_COUNT=2' \
   '--env GIT_CONFIG_KEY_0=url.https://github.com/.insteadOf' \
   '--env GIT_CONFIG_VALUE_0=git@github.com:' \
   '--env GIT_CONFIG_KEY_1=url.https://github.com/.insteadOf' \
   '--env GIT_CONFIG_VALUE_1=ssh://git@github.com/'; do
   if ! grep -Fq -- "$expected" <<<"$container_run"; then
      echo "container did not receive the expected non-secret Git URL rewrite config: $expected" >&2
      exit 1
   fi
done
if grep -Eq -- '--env (GITHUB_TOKEN|GH_TOKEN|HTTP_PROXY|HTTPS_PROXY|ALL_PROXY)(=| )' <<<"$container_run"; then
   echo 'sandbox container must not receive a GitHub credential or proxy environment variable' >&2
   exit 1
fi
git_with_github_url_rewrites() {
   env \
      GIT_CONFIG_COUNT=2 \
      GIT_CONFIG_KEY_0=url.https://github.com/.insteadOf \
      GIT_CONFIG_VALUE_0=git@github.com: \
      GIT_CONFIG_KEY_1=url.https://github.com/.insteadOf \
      GIT_CONFIG_VALUE_1=ssh://git@github.com/ \
      git -C "$SOURCE_REPO" "$@"
}
if [[ $(git_with_github_url_rewrites remote get-url github-scp) != \
   'https://github.com/example/scp.git' || \
   $(git_with_github_url_rewrites remote get-url github-ssh) != \
   'https://github.com/example/ssh.git' ]]; then
   echo 'Git did not rewrite both GitHub SSH URL forms to HTTPS' >&2
   exit 1
fi
if ! grep -F -- 'run -d ' "$PODMAN_LOG" | grep -Fq -- "$MOCK_IMAGE_ID"; then
   echo 'main sandbox container did not use the resolved immutable image ID' >&2
   exit 1
fi
if grep -Eq -- 'keep-id:uid=1000,gid=1000|chown -R 1000:1000' "$PODMAN_LOG"; then
   echo 'sandbox UID/GID unexpectedly fell back to 1000' >&2
   exit 1
fi
if grep -Fq -- 'pull quay.io/ckyrouac/ai-sandbox:latest' "$PODMAN_LOG"; then
   echo 'sandbox image was pulled despite already being present locally' >&2
   exit 1
fi
grep -Fq -- 'io.herdr-sessionizer.owner=herdr-sessionizer' "$PODMAN_LOG"
grep -Fq -- 'io.herdr-sessionizer.schema=v2' "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.session-id=$SESSION_ID" "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.workspace-id=$WORKSPACE_ID" "$PODMAN_LOG"
grep -Fq -- 'io.herdr-sessionizer.worktree-count=2' "$PODMAN_LOG"
grep -Fq -- "--env LIBVIRT_DEFAULT_URI=qemu+unix:///session?socket=/sandbox/.local/run/libvirt/session.sock" "$PODMAN_LOG"
grep -Fq -- "--mount type=bind,src=$TEST_ROOT/runtime/libvirt/virtqemud-sock,dst=/sandbox/.local/run/libvirt/session.sock,ro=true" "$PODMAN_LOG"
grep -Fq -- 'io.herdr-sessionizer.worktree.0.project-name=primary' "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.0.checkout-path=$PRIMARY_WORKTREE" "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.0.source-repo-root=$SOURCE_REPO" "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.0.git-dir=$PRIMARY_GITDIR" "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.0.git-common-dir=$COMMON_GITDIR" "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.0.owner-marker-path=$PRIMARY_MARKER" "$PODMAN_LOG"
grep -Fq -- 'io.herdr-sessionizer.worktree.1.project-name=sibling' "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.1.checkout-path=$SIBLING_WORKTREE" "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.1.source-repo-root=$SOURCE_REPO" "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.1.git-dir=$SIBLING_GITDIR" "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.1.git-common-dir=$COMMON_GITDIR" "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.1.owner-marker-path=$SIBLING_MARKER" "$PODMAN_LOG"

if grep -Eq -- 'label=disable|relabel=private' "$PODMAN_LOG"; then
   echo 'Podman mounts must retain SELinux labeling and use shared relabeling only' >&2
   exit 1
fi

# The checkout mounts are the only project data mounts: never expose the
# source checkout, a repository/home parent, or the full home directory.
for forbidden in \
   "src=$HOME_TEST,dst=$HOME_TEST" \
   "src=$HOME_TEST/projects,dst=$HOME_TEST/projects" \
   "src=$SOURCE_REPO,dst=$SOURCE_REPO" \
   "src=$HOME_TEST/worktrees,dst=$HOME_TEST/worktrees"; do
   if grep -Fq -- "$forbidden" "$PODMAN_LOG"; then
      echo "unexpected broad mount: $forbidden" >&2
      exit 1
   fi
done
if grep -Fq -- 'agent-vault vault run' "$PODMAN_LOG"; then
   echo 'prepare-only launcher unexpectedly started the agent' >&2
   exit 1
fi
if grep -Fq -- 'AGENT_VAULT_TOKEN' "$PODMAN_LOG"; then
   echo 'prepare-only launcher unexpectedly passed the token to Podman' >&2
   exit 1
fi
if [[ $output == *"$TOKEN_SENTINEL"* ]] || grep -Fq -- "$TOKEN_SENTINEL" "$PODMAN_LOG"; then
   echo 'prepare-only launcher exposed the inherited token value' >&2
   exit 1
fi

# Podman may also report the same image ID with a sha256: prefix. It must be
# normalized to the same immutable bare ID before either run invocation.
PREFIXED_MOCK_IMAGE_ID="sha256:$MOCK_IMAGE_ID"
prefix_log_start=$(wc -l < "$PODMAN_LOG")
output=$(env -u AI_SANDBOX_WORKTREE_ROOT AGENT_VAULT_TOKEN="$TOKEN_SENTINEL" \
   HOME="$HOME_TEST" XDG_RUNTIME_DIR="$TEST_ROOT/runtime" \
   PATH="$MOCK_BIN:$PATH" PODMAN_LOG="$PODMAN_LOG" \
   AGENTS_INPUT_LOG="$TEST_ROOT/agents-single.md" \
   MOCK_IMAGE_ID="$PREFIXED_MOCK_IMAGE_ID" MOCK_SANDBOX_UID=985 MOCK_SANDBOX_GID=985 \
   "$TEST_LAUNCHER" "$SESSION_NAME" \
   --session-id "$SESSION_ID" --workspace-id "$WORKSPACE_ID" \
   --worktree primary "$PRIMARY_WORKTREE" "$SOURCE_REPO" "$PRIMARY_MARKER" 2>&1)
cat > "$TEST_ROOT/agents-single.expected" <<'EXPECTED'
# Sandbox projects

Selected project checkouts:

- `/sandbox/primary`
EXPECTED
if ! cmp -s -- "$TEST_ROOT/agents-single.expected" "$TEST_ROOT/agents-single.md"; then
   echo 'generated AGENTS.md did not restrict paths to the one selected project' >&2
   cat "$TEST_ROOT/agents-single.md" >&2
   exit 1
fi

set +e
failure_output=$(env -u AGENT_VAULT_TOKEN HOME="$HOME_TEST" \
   XDG_RUNTIME_DIR="$TEST_ROOT/runtime" PATH="$MOCK_BIN:$PATH" \
   PODMAN_LOG="$PODMAN_LOG" AGENTS_INPUT_LOG=/dev/null \
   MOCK_IMAGE_ID="$MOCK_IMAGE_ID" MOCK_SANDBOX_UID=985 MOCK_SANDBOX_GID=985 \
   MOCK_AGENTS_FAIL=true "$TEST_LAUNCHER" "$SESSION_NAME" \
   --session-id "$SESSION_ID" --workspace-id "$WORKSPACE_ID" \
   --worktree primary "$PRIMARY_WORKTREE" "$SOURCE_REPO" "$PRIMARY_MARKER" 2>&1)
failure_rc=$?
set -e
if [[ $failure_rc -eq 0 || $failure_output != *'Failed to create /sandbox/AGENTS.md'* ]]; then
   echo 'failure to create AGENTS.md was not reported during container preparation' >&2
   printf '%s\n' "$failure_output" >&2
   exit 1
fi

prefix_log=$(tail -n "+$((prefix_log_start + 1))" "$PODMAN_LOG")
if ! grep -F -- 'run --rm --entrypoint /bin/sh ' <<<"$prefix_log" | \
   grep -Fq -- " $MOCK_IMAGE_ID -c printf '%s:%s\\n' \"\$(id -u sandbox)\" \"\$(id -g sandbox)\""; then
   echo 'prefixed Podman image ID was not normalized before identity preflight' >&2
   exit 1
fi
if ! grep -F -- 'run -d ' <<<"$prefix_log" | grep -Fq -- "$MOCK_IMAGE_ID"; then
   echo 'prefixed Podman image ID was not normalized before container creation' >&2
   exit 1
fi
if [[ $output == *"$TOKEN_SENTINEL"* ]] || grep -Fq -- "$TOKEN_SENTINEL" "$PODMAN_LOG"; then
   echo 'prepare-only launcher exposed the inherited token value' >&2
   exit 1
fi

# An invalid identity discovered from the exact image must stop before the
# long-running sandbox container is created.
containers_before=$(grep -c '^run -d ' "$PODMAN_LOG" || true)
set +e
output=$(env -u AGENT_VAULT_TOKEN HOME="$HOME_TEST" \
   XDG_RUNTIME_DIR="$TEST_ROOT/runtime" PATH="$MOCK_BIN:$PATH" \
   PODMAN_LOG="$PODMAN_LOG" MOCK_IMAGE_ID="$MOCK_IMAGE_ID" MOCK_IMAGE_PRESENT=false \
   MOCK_SANDBOX_UID=985x MOCK_SANDBOX_GID=985 \
   "$TEST_LAUNCHER" "$SESSION_NAME" \
   --session-id "$SESSION_ID" --workspace-id "$WORKSPACE_ID" \
   --worktree primary "$PRIMARY_WORKTREE" "$SOURCE_REPO" "$PRIMARY_MARKER" 2>&1)
rc=$?
set -e
if [[ $rc -eq 0 || $output != *'invalid numeric sandbox UID:GID'* ]]; then
   echo 'invalid image sandbox identity was not rejected' >&2
   printf '%s\n' "$output" >&2
   exit 1
fi
grep -Fq -- 'pull quay.io/ckyrouac/ai-sandbox:latest' "$PODMAN_LOG"
containers_after=$(grep -c '^run -d ' "$PODMAN_LOG" || true)
if [[ $containers_before != "$containers_after" ]]; then
   echo 'sandbox container was created before rejecting invalid image identity' >&2
   exit 1
fi

assert_root_identity_rejected() {
   local uid=$1 gid=$2 before after output rc
   before=$(grep -c '^run -d ' "$PODMAN_LOG" || true)
   set +e
   output=$(env -u AGENT_VAULT_TOKEN HOME="$HOME_TEST" \
      XDG_RUNTIME_DIR="$TEST_ROOT/runtime" PATH="$MOCK_BIN:$PATH" \
      PODMAN_LOG="$PODMAN_LOG" MOCK_IMAGE_ID="$MOCK_IMAGE_ID" \
      MOCK_SANDBOX_UID="$uid" MOCK_SANDBOX_GID="$gid" \
      "$TEST_LAUNCHER" "$SESSION_NAME" \
      --session-id "$SESSION_ID" --workspace-id "$WORKSPACE_ID" \
      --worktree primary "$PRIMARY_WORKTREE" "$SOURCE_REPO" "$PRIMARY_MARKER" 2>&1)
   rc=$?
   set -e
   if [[ $rc -eq 0 || $output != *'UID and GID must both be non-root'* ]]; then
      echo "root sandbox identity was not rejected (uid=$uid gid=$gid)" >&2
      printf '%s\n' "$output" >&2
      exit 1
   fi
   after=$(grep -c '^run -d ' "$PODMAN_LOG" || true)
   if [[ $before != "$after" ]]; then
      echo 'sandbox container was created before rejecting a root identity' >&2
      exit 1
   fi
}

assert_root_identity_rejected 0 985
assert_root_identity_rejected 985 0

# Mimic Podman's checkout bind mount at a different path. The linked-worktree
# .git pointer still resolves because the admin/common directories are mounted
# at their original absolute paths; git status must work from the remapped tree.
REMAPPED_CHECKOUT="$TEST_ROOT/remapped/primary"
mkdir -p "$(dirname -- "$REMAPPED_CHECKOUT")"
cp -a "$PRIMARY_WORKTREE/." "$REMAPPED_CHECKOUT/"
printf 'changed in remapped checkout\n' >> "$REMAPPED_CHECKOUT/seed"
git_status=$(git -C "$REMAPPED_CHECKOUT" status --short)
[[ $git_status == *' M seed'* ]] || {
   echo "git status failed from remapped checkout: $git_status" >&2
   exit 1
}

assert_rejected_without_podman() {
   local expected=$1
   shift
   local before output rc after
   before=$(wc -l < "$PODMAN_LOG")
   set +e
   output=$(env -u AGENT_VAULT_TOKEN HOME="$HOME_TEST" \
      XDG_RUNTIME_DIR="$TEST_ROOT/runtime" PATH="$MOCK_BIN:$PATH" \
      PODMAN_LOG="$PODMAN_LOG" "$TEST_LAUNCHER" "$@" 2>&1)
   rc=$?
   set -e
   if [[ $rc -eq 0 || $output != *"$expected"* ]]; then
      echo "unsafe input was not rejected as expected: $expected" >&2
      printf '%s\n' "$output" >&2
      exit 1
   fi
   after=$(wc -l < "$PODMAN_LOG")
   if [[ $before != "$after" ]]; then
      echo 'Podman was invoked for rejected input' >&2
      exit 1
   fi
}

valid_record=(--session-id "$SESSION_ID" --workspace-id "$WORKSPACE_ID" \
   --worktree primary "$PRIMARY_WORKTREE" "$SOURCE_REPO" "$PRIMARY_MARKER")

assert_libvirt_optional() {
   local description=$1
   shift
   local before after scenario_log output
   before=$(wc -l < "$PODMAN_LOG")
   output=$(env -u AGENT_VAULT_TOKEN "$@" HOME="$HOME_TEST" \
      PATH="$MOCK_BIN:$PATH" PODMAN_LOG="$PODMAN_LOG" \
      MOCK_IMAGE_ID="$MOCK_IMAGE_ID" MOCK_SANDBOX_UID=985 MOCK_SANDBOX_GID=985 \
      "$TEST_LAUNCHER" "$SESSION_NAME" "${valid_record[@]}" 2>&1) || {
      echo "launcher failed without optional libvirt ($description)" >&2
      printf '%s\n' "$output" >&2
      exit 1
   }
   after=$(wc -l < "$PODMAN_LOG")
   scenario_log=$(tail -n "+$((before + 1))" "$PODMAN_LOG")
   if ! grep -Fq -- 'run -d ' <<<"$scenario_log" || \
      ! grep -Fq -- 'exec ai-sandbox-feature mkdir -p /tmp/runtime-sandbox /sandbox/.config' <<<"$scenario_log"; then
      echo "launcher did not reach container creation and setup without libvirt ($description)" >&2
      exit 1
   fi
   if grep -Fq -- 'LIBVIRT_DEFAULT_URI=' <<<"$scenario_log" || \
      grep -Fq -- 'dst=/sandbox/.local/run/libvirt/session.sock' <<<"$scenario_log"; then
      echo "launcher passed libvirt Podman args without a safe socket ($description)" >&2
      exit 1
   fi
}

NO_LIBVIRT_RUNTIME="$TEST_ROOT/runtime-without-libvirt"
mkdir -p "$NO_LIBVIRT_RUNTIME"
assert_libvirt_optional 'XDG_RUNTIME_DIR unset' env -u XDG_RUNTIME_DIR
assert_libvirt_optional 'socket missing' XDG_RUNTIME_DIR="$NO_LIBVIRT_RUNTIME"

# An otherwise-valid, owned socket is still optional when either directory
# that contains it is writable by group/others.
runtime_mode=$(stat -c '%a' -- "$TEST_ROOT/runtime")
chmod 0777 "$TEST_ROOT/runtime"
assert_libvirt_optional 'permissive XDG_RUNTIME_DIR' XDG_RUNTIME_DIR="$TEST_ROOT/runtime"
chmod "$runtime_mode" "$TEST_ROOT/runtime"

libvirt_mode=$(stat -c '%a' -- "$TEST_ROOT/runtime/libvirt")
chmod 0777 "$TEST_ROOT/runtime/libvirt"
assert_libvirt_optional 'permissive libvirt directory' XDG_RUNTIME_DIR="$TEST_ROOT/runtime"
chmod "$libvirt_mode" "$TEST_ROOT/runtime/libvirt"

assert_rejected_without_podman 'Invalid session name' 'bad/name' "${valid_record[@]}"
assert_rejected_without_podman 'exactly 32 lowercase hexadecimal' "$SESSION_NAME" \
   --session-id invalid --workspace-id "$WORKSPACE_ID" \
   --worktree primary "$PRIMARY_WORKTREE" "$SOURCE_REPO" "$PRIMARY_MARKER"
assert_rejected_without_podman 'non-empty Herdr workspace ID without control characters' "$SESSION_NAME" \
   --session-id "$SESSION_ID" --workspace-id '' \
   --worktree primary "$PRIMARY_WORKTREE" "$SOURCE_REPO" "$PRIMARY_MARKER"
assert_rejected_without_podman 'non-empty Herdr workspace ID without control characters' "$SESSION_NAME" \
   --session-id "$SESSION_ID" --workspace-id $'bad\nworkspace' \
   --worktree primary "$PRIMARY_WORKTREE" "$SOURCE_REPO" "$PRIMARY_MARKER"
assert_rejected_without_podman 'Invalid project name' "$SESSION_NAME" \
   --session-id "$SESSION_ID" --workspace-id "$WORKSPACE_ID" \
   --worktree '../primary' "$PRIMARY_WORKTREE" "$SOURCE_REPO" "$PRIMARY_MARKER"
assert_rejected_without_podman 'Reserved project name: AGENTS.md' "$SESSION_NAME" \
   --session-id "$SESSION_ID" --workspace-id "$WORKSPACE_ID" \
   --worktree 'AGENTS.md' "$PRIMARY_WORKTREE" "$SOURCE_REPO" "$PRIMARY_MARKER"
assert_rejected_without_podman 'Duplicate project name' "$SESSION_NAME" \
   --session-id "$SESSION_ID" --workspace-id "$WORKSPACE_ID" \
   --worktree primary "$PRIMARY_WORKTREE" "$SOURCE_REPO" "$PRIMARY_MARKER" \
   --worktree primary "$PRIMARY_WORKTREE" "$SOURCE_REPO" "$PRIMARY_MARKER"
assert_rejected_without_podman 'canonical linked worktree' "$SESSION_NAME" \
   --session-id "$SESSION_ID" --workspace-id "$WORKSPACE_ID" \
   --worktree primary "$SOURCE_REPO" "$SOURCE_REPO" "$PRIMARY_MARKER"
assert_rejected_without_podman 'exact linked-worktree Git administrative directory' "$SESSION_NAME" \
   --session-id "$SESSION_ID" --workspace-id "$WORKSPACE_ID" \
   --worktree primary "$PRIMARY_WORKTREE" "$SOURCE_REPO" "$SIBLING_MARKER"

# Marker contents must be exactly the nonce plus one newline.
printf 'trailing-content' >> "$PRIMARY_MARKER"
assert_rejected_without_podman 'exact linked-worktree Git administrative directory' "$SESSION_NAME" \
   "${valid_record[@]}"
printf '%s\n' "$SESSION_ID" > "$PRIMARY_MARKER"
printf '\0' >> "$PRIMARY_MARKER"
assert_rejected_without_podman 'exact linked-worktree Git administrative directory' "$SESSION_NAME" \
   "${valid_record[@]}"
printf '%s\n' "$SESSION_ID" > "$PRIMARY_MARKER"

# A checkout from another repository cannot be represented as a worktree of
# the declared source repository, even if it is in the expected session path.
OTHER_SOURCE="$HOME_TEST/projects/other"
OTHER_WORKTREE="$HOME_TEST/worktrees/$SESSION_NAME/other"
mkdir -p "$OTHER_SOURCE"
git -C "$OTHER_SOURCE" init -q
git -C "$OTHER_SOURCE" config user.name Test
git -C "$OTHER_SOURCE" config user.email test@example.invalid
printf 'other\n' > "$OTHER_SOURCE/seed"
git -C "$OTHER_SOURCE" add seed
git -C "$OTHER_SOURCE" commit -qm seed
git -C "$OTHER_SOURCE" worktree add -qb other "$OTHER_WORKTREE"
OTHER_GITDIR=$(realpath -e -- "$(git -C "$OTHER_WORKTREE" rev-parse --absolute-git-dir)")
OTHER_MARKER="$OTHER_GITDIR/.herdr-sessionizer-owner"
printf '%s\n' "$SESSION_ID" > "$OTHER_MARKER"
assert_rejected_without_podman 'does not belong to the declared source repository' "$SESSION_NAME" \
   --session-id "$SESSION_ID" --workspace-id "$WORKSPACE_ID" \
   --worktree other "$OTHER_WORKTREE" "$SOURCE_REPO" "$OTHER_MARKER"

QUOTED_RUNTIME="$TEST_ROOT/runtime\"quoted"
mkdir -p "$QUOTED_RUNTIME/libvirt"
python3 - "$QUOTED_RUNTIME/libvirt/virtqemud-sock" <<'PY'
import socket
import sys

sock = socket.socket(socket.AF_UNIX)
sock.bind(sys.argv[1])
sock.close()
PY
assert_libvirt_optional 'socket path contains a double quote' XDG_RUNTIME_DIR="$QUOTED_RUNTIME"

echo 'ai-sandbox tests passed'
