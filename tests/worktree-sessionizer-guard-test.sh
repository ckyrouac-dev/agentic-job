#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(cd -- "$SCRIPT_DIR/.." && pwd)
WORKTREE_SCRIPT="$REPO_DIR/bin/worktree"
TEST_ROOT=$(mktemp -d)
trap 'rm -rf -- "$TEST_ROOT"' EXIT

HOME_TEST="$TEST_ROOT/home"
SOURCE_REPO="$HOME_TEST/projects/source"
SESSION_WORKTREE="$HOME_TEST/worktrees/session/project"
MOCK_BIN="$TEST_ROOT/bin"
TMUX_LOG="$TEST_ROOT/tmux.log"
mkdir -p "$SOURCE_REPO" "$(dirname -- "$SESSION_WORKTREE")" "$MOCK_BIN"

git -C "$SOURCE_REPO" init -q
git -C "$SOURCE_REPO" config user.name Test
git -C "$SOURCE_REPO" config user.email test@example.invalid
printf 'seed\n' > "$SOURCE_REPO/seed"
git -C "$SOURCE_REPO" add seed
git -C "$SOURCE_REPO" commit -qm seed
git -C "$SOURCE_REPO" worktree add -qb test-sessionizer-guard "$SESSION_WORKTREE"

WORKTREE_GITDIR=$(git -C "$SESSION_WORKTREE" rev-parse --absolute-git-dir)
OWNER_MARKER="$WORKTREE_GITDIR/.herdr-sessionizer-owner"
printf 'test-session-id\n' > "$OWNER_MARKER"

cat > "$MOCK_BIN/tmux" <<'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$TMUX_LOG"
exit 1
MOCK
chmod +x "$MOCK_BIN/tmux"

if output=$(cd "$SESSION_WORKTREE" && \
    HOME="$HOME_TEST" PATH="$MOCK_BIN:$PATH" TMUX_LOG="$TMUX_LOG" \
    "$WORKTREE_SCRIPT" --delete project 2>&1); then
    echo 'FAIL: legacy worktree helper removed a sessionizer-owned checkout' >&2
    exit 1
fi

if [[ "$output" != *'Refusing to remove'*'.herdr-sessionizer-owner marker found'* ]]; then
    echo "FAIL: expected clear ownership refusal, got: $output" >&2
    exit 1
fi

if [[ ! -d "$SESSION_WORKTREE" || ! -f "$OWNER_MARKER" ]]; then
    echo 'FAIL: refusal did not preserve the sessionizer-owned checkout' >&2
    exit 1
fi

if [[ -s "$TMUX_LOG" ]]; then
    echo 'FAIL: helper touched tmux before checking checkout ownership' >&2
    exit 1
fi

echo 'PASS: legacy helper refuses to remove a sessionizer-owned checkout'
