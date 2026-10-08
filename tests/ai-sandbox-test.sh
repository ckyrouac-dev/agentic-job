#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(cd -- "$SCRIPT_DIR/.." && pwd)
SANDBOX_SCRIPT="$REPO_DIR/bin/ai-sandbox.sh"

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

if [[ ! -c /dev/fuse || ! -r /dev/fuse || ! -w /dev/fuse ]]; then
   echo 'SKIP: ai-sandbox integration tests require accessible /dev/fuse' >&2
   exit 0
fi

TEST_ROOT=$(mktemp -d)
trap 'rm -rf -- "$TEST_ROOT"' EXIT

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
   "$HOME_TEST/.config/opencode" "$TEST_ROOT/runtime/libvirt" "$MOCK_BIN"

cat > "$MOCK_BIN/podman" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
if [[ -n ${AGENT_VAULT_TOKEN:-} ]]; then
   echo 'unexpected Agent Vault token in Podman environment' >&2
   exit 90
fi
printf '%s\n' "$*" >> "$PODMAN_LOG"
MOCK
chmod +x "$MOCK_BIN/podman"

git -C "$SOURCE_REPO" init -q
git -C "$SOURCE_REPO" config user.name Test
git -C "$SOURCE_REPO" config user.email test@example.invalid
printf 'seed\n' > "$SOURCE_REPO/seed"
git -C "$SOURCE_REPO" add seed
git -C "$SOURCE_REPO" commit -qm seed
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
output=$(env -u AI_SANDBOX_WORKTREE_ROOT AGENT_VAULT_TOKEN="$TOKEN_SENTINEL" \
   HOME="$HOME_TEST" XDG_RUNTIME_DIR="$TEST_ROOT/runtime" \
   PATH="$MOCK_BIN:$PATH" PODMAN_LOG="$PODMAN_LOG" \
   "$SANDBOX_SCRIPT" "$SESSION_NAME" \
   --session-id "$SESSION_ID" --workspace-id "$WORKSPACE_ID" \
   --worktree primary "$PRIMARY_WORKTREE" "$SOURCE_REPO" "$PRIMARY_MARKER" \
   --worktree sibling "$SIBLING_WORKTREE" "$SOURCE_REPO" "$SIBLING_MARKER" 2>&1)

grep -Fq -- "src=$PRIMARY_WORKTREE,dst=/sandbox/primary,rw=true" "$PODMAN_LOG"
grep -Fq -- "src=$SIBLING_WORKTREE,dst=/sandbox/sibling,rw=true" "$PODMAN_LOG"
grep -Fq -- '--workdir /sandbox' "$PODMAN_LOG"
grep -Fq -- "src=$PRIMARY_GITDIR,dst=$PRIMARY_GITDIR,rw=true" "$PODMAN_LOG"
grep -Fq -- "src=$SIBLING_GITDIR,dst=$SIBLING_GITDIR,rw=true" "$PODMAN_LOG"
grep -Fq -- "src=$COMMON_GITDIR,dst=$COMMON_GITDIR,rw=true" "$PODMAN_LOG"
grep -Fq -- 'io.herdr-sessionizer.owner=herdr-sessionizer' "$PODMAN_LOG"
grep -Fq -- 'io.herdr-sessionizer.schema=v2' "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.session-id=$SESSION_ID" "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.workspace-id=$WORKSPACE_ID" "$PODMAN_LOG"
grep -Fq -- 'io.herdr-sessionizer.worktree-count=2' "$PODMAN_LOG"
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
      PODMAN_LOG="$PODMAN_LOG" "$SANDBOX_SCRIPT" "$@" 2>&1)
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
before=$(wc -l < "$PODMAN_LOG")
set +e
output=$(env -u AGENT_VAULT_TOKEN HOME="$HOME_TEST" XDG_RUNTIME_DIR="$QUOTED_RUNTIME" \
   PATH="$MOCK_BIN:$PATH" PODMAN_LOG="$PODMAN_LOG" \
   "$SANDBOX_SCRIPT" "$SESSION_NAME" "${valid_record[@]}" 2>&1)
rc=$?
set -e
if [[ $rc -eq 0 || $output != *'double quote'* ]]; then
   echo 'quoted libvirt socket path was not rejected as expected' >&2
   printf '%s\n' "$output" >&2
   exit 1
fi
after=$(wc -l < "$PODMAN_LOG")
[[ $before == "$after" ]] || {
   echo 'Podman was invoked for an unsafe libvirt socket path' >&2
   exit 1
}

echo 'ai-sandbox tests passed'
