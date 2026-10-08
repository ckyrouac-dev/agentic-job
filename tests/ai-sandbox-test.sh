#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(cd -- "$SCRIPT_DIR/.." && pwd)
SANDBOX_SCRIPT="$REPO_DIR/bin/ai-sandbox.sh"
if [[ ! -c /dev/fuse || ! -r /dev/fuse || ! -w /dev/fuse ]]; then
   echo 'SKIP: ai-sandbox integration tests require accessible /dev/fuse' >&2
   exit 0
fi

TEST_ROOT=$(mktemp -d)
trap 'rm -rf -- "$TEST_ROOT"' EXIT

HOME_TEST="$TEST_ROOT/home"
MOCK_BIN="$TEST_ROOT/mock-bin"
PODMAN_LOG="$TEST_ROOT/podman.log"
mkdir -p "$HOME_TEST/projects/repo" "$HOME_TEST/.herdr/worktrees" \
   "$HOME_TEST/.config/opencode" "$HOME_TEST/.local/run" "$MOCK_BIN" \
   "$TEST_ROOT/runtime/libvirt"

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

git -C "$HOME_TEST/projects/repo" init -q
git -C "$HOME_TEST/projects/repo" config user.name Test
git -C "$HOME_TEST/projects/repo" config user.email test@example.invalid
printf 'seed\n' > "$HOME_TEST/projects/repo/seed"
git -C "$HOME_TEST/projects/repo" add seed
git -C "$HOME_TEST/projects/repo" commit -qm seed
LINKED_WORKTREE="$HOME_TEST/.herdr/worktrees/repo/feature with space"
mkdir -p "$(dirname -- "$LINKED_WORKTREE")"
git -C "$HOME_TEST/projects/repo" worktree add -qb feature "$LINKED_WORKTREE"
LINKED_REPORTED_PATH="$HOME_TEST/.herdr/worktrees/repo/feature-reported"
ln -s -- "$LINKED_WORKTREE" "$LINKED_REPORTED_PATH"
SIBLING_WORKTREE="$HOME_TEST/.herdr/worktrees/repo/feature-sibling"
git -C "$HOME_TEST/projects/repo" worktree add -qb feature-sibling "$SIBLING_WORKTREE"
COMMON_GITDIR=$(realpath -e -- "$(git -C "$LINKED_WORKTREE" rev-parse --git-common-dir)")
LINKED_GITDIR=$(git -C "$LINKED_WORKTREE" rev-parse --absolute-git-dir)
SIBLING_GITDIR=$(git -C "$SIBLING_WORKTREE" rev-parse --absolute-git-dir)
LINKED_MARKER="$LINKED_GITDIR/.herdr-sessionizer-owner"
SIBLING_MARKER="$SIBLING_GITDIR/.herdr-sessionizer-owner"
LINKED_SESSION_ID=11111111111111111111111111111111
SIBLING_SESSION_ID=22222222222222222222222222222222
printf '%s\n' "$LINKED_SESSION_ID" > "$LINKED_MARKER"
printf '%s\n' "$SIBLING_SESSION_ID" > "$SIBLING_MARKER"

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
   "$SANDBOX_SCRIPT" feature \
    --herdr-primary-workspace-id ws-primary \
     --herdr-primary-worktree-path "$LINKED_REPORTED_PATH" \
     --herdr-worktree ws-primary "$LINKED_REPORTED_PATH" "$LINKED_WORKTREE" "$HOME_TEST/projects/repo" \
     --herdr-owner-marker "$LINKED_MARKER" "$LINKED_SESSION_ID" \
     --herdr-worktree ws-sibling "$SIBLING_WORKTREE" "$SIBLING_WORKTREE" "$HOME_TEST/projects/repo" \
     --herdr-owner-marker "$SIBLING_MARKER" "$SIBLING_SESSION_ID" \
   "$LINKED_WORKTREE" "$SIBLING_WORKTREE" 2>&1)

grep -Fq -- "src=$LINKED_WORKTREE,dst=$LINKED_WORKTREE,rw=true" "$PODMAN_LOG"
grep -Fq -- "src=$SIBLING_WORKTREE,dst=$SIBLING_WORKTREE,rw=true" "$PODMAN_LOG"
grep -Fq -- "src=$COMMON_GITDIR,dst=$COMMON_GITDIR,rw=true" "$PODMAN_LOG"
grep -Fq -- 'io.herdr-sessionizer.owner=herdr-sessionizer' "$PODMAN_LOG"
grep -Fq -- 'io.herdr-sessionizer.branch=feature' "$PODMAN_LOG"
grep -Fq -- 'io.herdr-sessionizer.primary-workspace-id=ws-primary' "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.primary-worktree-path=$LINKED_REPORTED_PATH" "$PODMAN_LOG"
grep -Fq -- 'io.herdr-sessionizer.worktree-count=2' "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.0.path=$LINKED_REPORTED_PATH" "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.0.mount-path=$LINKED_WORKTREE" "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.0.source-repo-root=$HOME_TEST/projects/repo" "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.0.owner-marker-path=$LINKED_MARKER" "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.0.session-id=$LINKED_SESSION_ID" "$PODMAN_LOG"
grep -Fq -- 'io.herdr-sessionizer.worktree.1.workspace-id=ws-sibling' "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.1.path=$SIBLING_WORKTREE" "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.1.mount-path=$SIBLING_WORKTREE" "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.1.source-repo-root=$HOME_TEST/projects/repo" "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.1.owner-marker-path=$SIBLING_MARKER" "$PODMAN_LOG"
grep -Fq -- "io.herdr-sessionizer.worktree.1.session-id=$SIBLING_SESSION_ID" "$PODMAN_LOG"
if grep -Fq -- "src=$HOME_TEST/projects,dst=$HOME_TEST/projects" "$PODMAN_LOG"; then
   echo 'unexpected broad projects-root mount' >&2
   exit 1
fi
if grep -Fq -- "src=$HOME_TEST/projects/repo,dst=$HOME_TEST/projects/repo" "$PODMAN_LOG"; then
   echo 'unexpected repository-parent mount' >&2
   exit 1
fi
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

CUSTOM_ROOT="$TEST_ROOT/custom-worktrees"
CUSTOM_REPO="$CUSTOM_ROOT/project"
mkdir -p "$CUSTOM_REPO"
git -C "$CUSTOM_REPO" init -q
git -C "$CUSTOM_REPO" config user.name Test
git -C "$CUSTOM_REPO" config user.email test@example.invalid
printf 'seed\n' > "$CUSTOM_REPO/seed"
git -C "$CUSTOM_REPO" add seed
git -C "$CUSTOM_REPO" commit -qm seed
env -u AGENT_VAULT_TOKEN AI_SANDBOX_WORKTREE_ROOT="$CUSTOM_ROOT" \
   HOME="$HOME_TEST" XDG_RUNTIME_DIR="$TEST_ROOT/runtime" \
   PATH="$MOCK_BIN:$PATH" PODMAN_LOG="$PODMAN_LOG" \
   "$SANDBOX_SCRIPT" custom "$CUSTOM_REPO"
grep -Fq -- "src=$CUSTOM_REPO,dst=$CUSTOM_REPO,rw=true" "$PODMAN_LOG"

assert_rejected_without_podman() {
   local expected=$1
   shift
   local before output status after
   before=$(wc -l < "$PODMAN_LOG")
   set +e
   output=$(env -u AGENT_VAULT_TOKEN -u AI_SANDBOX_WORKTREE_ROOT HOME="$HOME_TEST" \
      XDG_RUNTIME_DIR="${REJECT_RUNTIME_DIR:-$TEST_ROOT/runtime}" PATH="$MOCK_BIN:$PATH" \
      PODMAN_LOG="$PODMAN_LOG" "$SANDBOX_SCRIPT" "$@" 2>&1)
   status=$?
   set -e
   if [[ $status -eq 0 || $output != *"$expected"* ]]; then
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

QUOTED_RUNTIME="$TEST_ROOT/runtime\"quoted"
mkdir -p "$QUOTED_RUNTIME/libvirt"
python3 - "$QUOTED_RUNTIME/libvirt/virtqemud-sock" <<'PY'
import socket
import sys

sock = socket.socket(socket.AF_UNIX)
sock.bind(sys.argv[1])
sock.close()
PY
REJECT_RUNTIME_DIR="$QUOTED_RUNTIME" \
   assert_rejected_without_podman 'double quote' socket-quote

QUOTED_REPO="$HOME_TEST/projects/repo\"quoted"
mkdir -p "$QUOTED_REPO"
git -C "$QUOTED_REPO" init -q
git -C "$QUOTED_REPO" config user.name Test
git -C "$QUOTED_REPO" config user.email test@example.invalid
printf 'seed\n' > "$QUOTED_REPO/seed"
git -C "$QUOTED_REPO" add seed
git -C "$QUOTED_REPO" commit -qm seed
assert_rejected_without_podman 'Invalid sandbox name' 'quote"name'
assert_rejected_without_podman 'double quotes' quoted "$QUOTED_REPO"

# A linked worktree can have a quote-free worktree path while its shared Git
# directory contains a quote. Reject that resolved mount source as well.
QUOTED_COMMON_REPO="$HOME_TEST/projects/repo\"common"
mkdir -p "$QUOTED_COMMON_REPO"
git -C "$QUOTED_COMMON_REPO" init -q
git -C "$QUOTED_COMMON_REPO" config user.name Test
git -C "$QUOTED_COMMON_REPO" config user.email test@example.invalid
printf 'seed\n' > "$QUOTED_COMMON_REPO/seed"
git -C "$QUOTED_COMMON_REPO" add seed
git -C "$QUOTED_COMMON_REPO" commit -qm seed
QUOTED_COMMON_WORKTREE="$HOME_TEST/.herdr/worktrees/repo/quoted-common"
git -C "$QUOTED_COMMON_REPO" worktree add -qb quoted-common "$QUOTED_COMMON_WORKTREE"
assert_rejected_without_podman 'common Git directory contains a double quote' quoted "$QUOTED_COMMON_WORKTREE"

OUTSIDE_REPO="$TEST_ROOT/outside"
mkdir -p "$OUTSIDE_REPO"
git -C "$OUTSIDE_REPO" init -q
git -C "$OUTSIDE_REPO" config user.name Test
git -C "$OUTSIDE_REPO" config user.email test@example.invalid
printf 'seed\n' > "$OUTSIDE_REPO/seed"
git -C "$OUTSIDE_REPO" add seed
git -C "$OUTSIDE_REPO" commit -qm seed
OUTSIDE_WORKTREE="$TEST_ROOT/outside-worktree"
git -C "$OUTSIDE_REPO" worktree add -qb outside "$OUTSIDE_WORKTREE"
# An ownership label cannot point at an unmounted or different checkout.
assert_rejected_without_podman 'exact mounted worktree path' metadata-path \
   --herdr-primary-workspace-id ws-primary \
   --herdr-primary-worktree-path "$OUTSIDE_WORKTREE" \
    --herdr-worktree ws-primary "$OUTSIDE_WORKTREE" "$OUTSIDE_WORKTREE" "$OUTSIDE_REPO" \
    --herdr-owner-marker "$LINKED_MARKER" "$LINKED_SESSION_ID" \
    "$LINKED_WORKTREE"
assert_rejected_without_podman 'does not match the exact worktree Git administrative directory' metadata-marker \
   --herdr-primary-workspace-id ws-primary \
   --herdr-primary-worktree-path "$LINKED_REPORTED_PATH" \
   --herdr-worktree ws-primary "$LINKED_REPORTED_PATH" "$LINKED_WORKTREE" "$HOME_TEST/projects/repo" \
    --herdr-owner-marker "$SIBLING_MARKER" "$LINKED_SESSION_ID" \
    "$LINKED_WORKTREE"

# Marker contents must be exactly 32 lowercase hex bytes plus one newline.
# A matching first line followed by extra bytes must not reach Podman.
printf 'trailing-content' >> "$LINKED_MARKER"
assert_rejected_without_podman 'does not match the exact worktree Git administrative directory' trailing-marker \
   --herdr-primary-workspace-id ws-primary \
   --herdr-primary-worktree-path "$LINKED_REPORTED_PATH" \
   --herdr-worktree ws-primary "$LINKED_REPORTED_PATH" "$LINKED_WORKTREE" "$HOME_TEST/projects/repo" \
   --herdr-owner-marker "$LINKED_MARKER" "$LINKED_SESSION_ID" \
   "$LINKED_WORKTREE"
printf '%s\n' "$LINKED_SESSION_ID" > "$LINKED_MARKER"

before=$(wc -l < "$PODMAN_LOG")
set +e
output=$(env -u AGENT_VAULT_TOKEN -u AI_SANDBOX_WORKTREE_ROOT \
   HOME="$HOME_TEST" XDG_RUNTIME_DIR="$TEST_ROOT/runtime" \
   PATH="$MOCK_BIN:$PATH" PODMAN_LOG="$PODMAN_LOG" \
   "$SANDBOX_SCRIPT" rejected "$OUTSIDE_WORKTREE" 2>&1)
status=$?
set -e
if [[ $status -eq 0 || $output != *'outside the configured projects and Herdr worktree roots'* ]]; then
   echo 'outside worktree was not rejected as expected' >&2
   printf '%s\n' "$output" >&2
   exit 1
fi
after=$(wc -l < "$PODMAN_LOG")
if [[ $before != "$after" ]]; then
   echo 'Podman was invoked for an unauthorized worktree' >&2
   exit 1
fi

echo 'ai-sandbox tests passed'
