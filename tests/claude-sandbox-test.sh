#!/usr/bin/env bash
#
# Comprehensive test suite for claude-sandbox
#
# Runs entirely in a temp directory with mock wrappers for podman, tmux, and fzf.
# Uses real git repos for filesystem/git behavior validation.
#
# Usage: ./tests/claude-sandbox-test.sh
#

set -uo pipefail

# ─── Test harness ────────────────────────────────────────────────────────────

TESTS_PASSED=0
TESTS_FAILED=0
TESTS_TOTAL=0
CURRENT_TEST=""

pass() {
    TESTS_PASSED=$((TESTS_PASSED + 1))
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    echo "  PASS: $CURRENT_TEST"
}

fail() {
    local msg="${1:-}"
    TESTS_FAILED=$((TESTS_FAILED + 1))
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    echo "  FAIL: $CURRENT_TEST${msg:+ — $msg}"
}

assert_eq() {
    local expected="$1" actual="$2" msg="${3:-}"
    if [[ "$expected" == "$actual" ]]; then
        return 0
    else
        fail "${msg:+$msg: }expected '$expected', got '$actual'"
        return 1
    fi
}

assert_contains() {
    local haystack="$1" needle="$2" msg="${3:-}"
    if [[ "$haystack" == *"$needle"* ]]; then
        return 0
    else
        fail "${msg:+$msg: }expected output to contain '$needle'"
        return 1
    fi
}

assert_not_contains() {
    local haystack="$1" needle="$2" msg="${3:-}"
    if [[ "$haystack" != *"$needle"* ]]; then
        return 0
    else
        fail "${msg:+$msg: }expected output NOT to contain '$needle'"
        return 1
    fi
}

assert_file_exists() {
    local path="$1" msg="${2:-}"
    if [[ -e "$path" ]]; then
        return 0
    else
        fail "${msg:+$msg: }expected '$path' to exist"
        return 1
    fi
}

assert_file_not_exists() {
    local path="$1" msg="${2:-}"
    if [[ ! -e "$path" ]]; then
        return 0
    else
        fail "${msg:+$msg: }expected '$path' to not exist"
        return 1
    fi
}

assert_exit_code() {
    local expected="$1" actual="$2" msg="${3:-}"
    if [[ "$expected" == "$actual" ]]; then
        return 0
    else
        fail "${msg:+$msg: }expected exit code $expected, got $actual"
        return 1
    fi
}

# Check that mock log contains a line matching the pattern
assert_mock_called() {
    local mock_name="$1" pattern="$2" msg="${3:-}"
    local log_file="$MOCK_LOG_DIR/${mock_name}.log"
    if [[ -f "$log_file" ]] && grep -qE "$pattern" "$log_file"; then
        return 0
    else
        fail "${msg:+$msg: }expected $mock_name to be called with pattern '$pattern'"
        if [[ -f "$log_file" ]]; then
            echo "    Actual calls:"
            sed 's/^/      /' "$log_file"
        else
            echo "    (no calls recorded)"
        fi
        return 1
    fi
}

assert_mock_not_called() {
    local mock_name="$1" pattern="$2" msg="${3:-}"
    local log_file="$MOCK_LOG_DIR/${mock_name}.log"
    if [[ ! -f "$log_file" ]] || ! grep -qE "$pattern" "$log_file"; then
        return 0
    else
        fail "${msg:+$msg: }expected $mock_name NOT to be called with pattern '$pattern'"
        return 1
    fi
}

# Count how many times a mock was called matching a pattern
mock_call_count() {
    local mock_name="$1" pattern="${2:-.}"
    local log_file="$MOCK_LOG_DIR/${mock_name}.log"
    if [[ -f "$log_file" ]]; then
        grep -cE "$pattern" "$log_file"
    else
        echo "0"
    fi
}

run_test() {
    CURRENT_TEST="$1"
    shift
    reset_mocks
    "$@" && pass || true
}

# ─── Test environment setup ─────────────────────────────────────────────────

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SANDBOX_CMD="$REPO_DIR/bin/claude-sandbox"

TEST_ROOT=""
MOCK_BIN=""
MOCK_LOG_DIR=""

setup_test_env() {
    TEST_ROOT=$(mktemp -d)
    MOCK_BIN="$TEST_ROOT/mock-bin"
    MOCK_LOG_DIR="$TEST_ROOT/mock-logs"

    mkdir -p "$MOCK_BIN" "$MOCK_LOG_DIR"
    mkdir -p "$TEST_ROOT/home/projects"
    mkdir -p "$TEST_ROOT/home/sandboxes"
    mkdir -p "$TEST_ROOT/home/.claude/projects"
    mkdir -p "$TEST_ROOT/home/.claude/settings"
    touch "$TEST_ROOT/home/.claude.json"
    touch "$TEST_ROOT/home/.claude.json.backup"

    # Create a minimal gitconfig
    cat > "$TEST_ROOT/home/.gitconfig" <<'GITCFG'
[user]
    name = Test User
    email = test@example.com
[init]
    defaultBranch = main
GITCFG

    # Create a dummy containerfile
    cat > "$TEST_ROOT/Claude.containerfile" <<'CF'
FROM fedora:43
RUN echo "test"
CF

    # Create mock binaries
    create_mocks

    # Set PATH so mocks take precedence
    export PATH="$MOCK_BIN:$PATH"
    export HOME="$TEST_ROOT/home"
}

teardown_test_env() {
    if [[ -n "$TEST_ROOT" && -d "$TEST_ROOT" ]]; then
        rm -rf "$TEST_ROOT"
    fi
}

reset_mocks() {
    rm -f "$MOCK_LOG_DIR"/*.log
    # Clean project and sandbox directories to avoid cross-test contamination
    rm -rf "$TEST_ROOT/home/projects"
    rm -rf "$TEST_ROOT/home/sandboxes"
    rm -rf "$TEST_ROOT/vol-mounts"
    mkdir -p "$TEST_ROOT/home/projects"
    mkdir -p "$TEST_ROOT/home/sandboxes"
    # Recreate all mocks to default state (previous tests may have swapped them)
    create_mocks
}

# ─── Mock creation ──────────────────────────────────────────────────────────

create_mocks() {
    # podman mock — handles volume subcommands
    cat > "$MOCK_BIN/podman" <<MOCK
#!/usr/bin/env bash
echo "podman \$*" >> "\${MOCK_LOG_DIR}/podman.log"
case "\$1" in
    image)
        if [[ "\${2:-}" == "exists" ]]; then
            # Pretend image exists (skip build)
            exit 0
        fi
        ;;
    create)
        echo "mock-container-id"
        ;;
    start|stop|wait)
        ;;
    exec)
        # For git clone inside container — succeed silently
        # For git status --porcelain — return empty (clean)
        # For git rev-parse HEAD — return empty (no special handling needed)
        ;;
    cp)
        ;;
    rm)
        ;;
    inspect)
        if [[ "\$*" == *"State.Status"* ]]; then
            echo "running"
        elif [[ "\$*" == *"State.Running"* ]]; then
            echo "true"
        fi
        ;;
    build)
        echo "mock-image-built"
        ;;
    volume)
        case "\${2:-}" in
            create)
                ;;
            rm)
                ;;
            exists)
                # Default: volume exists
                exit 0
                ;;
            mount)
                # Return a temp directory path as mount point
                local vol_mount="$TEST_ROOT/vol-mounts/\${3:-unknown}"
                mkdir -p "\$vol_mount"
                echo "\$vol_mount"
                ;;
            unmount)
                ;;
        esac
        ;;
esac
exit 0
MOCK
    chmod +x "$MOCK_BIN/podman"

    # tmux mock
    cat > "$MOCK_BIN/tmux" <<'MOCK'
#!/usr/bin/env bash
echo "tmux $*" >> "${MOCK_LOG_DIR}/tmux.log"
case "$1" in
    has-session)
        # Default: session does not exist
        exit 1
        ;;
    switch-client|attach-session)
        ;;
    new-session|rename-window|split-window|send-keys|select-pane|kill-session)
        ;;
esac
exit 0
MOCK
    chmod +x "$MOCK_BIN/tmux"

    # fzf mock (default: select first line)
    create_fzf_mock_select_first

    # md5sum is needed by the script
    if ! command -v md5sum &>/dev/null; then
        cat > "$MOCK_BIN/md5sum" <<'MOCK'
#!/usr/bin/env bash
echo "abcdef123456  -"
MOCK
        chmod +x "$MOCK_BIN/md5sum"
    fi

    # Export MOCK_LOG_DIR for use inside mocks
    export MOCK_LOG_DIR
}

create_fzf_mock_select_first() {
    cat > "$MOCK_BIN/fzf" <<'MOCK'
#!/usr/bin/env bash
echo "fzf $*" >> "${MOCK_LOG_DIR}/fzf.log"
# Read stdin and output first line (simulate selecting first item)
head -1
MOCK
    chmod +x "$MOCK_BIN/fzf"
}

create_fzf_mock_select_all() {
    cat > "$MOCK_BIN/fzf" <<'MOCK'
#!/usr/bin/env bash
echo "fzf $*" >> "${MOCK_LOG_DIR}/fzf.log"
cat  # pass through all input (simulate selecting all)
MOCK
    chmod +x "$MOCK_BIN/fzf"
}

create_fzf_mock_select_none() {
    cat > "$MOCK_BIN/fzf" <<'MOCK'
#!/usr/bin/env bash
echo "fzf $*" >> "${MOCK_LOG_DIR}/fzf.log"
cat >/dev/null  # consume stdin, output nothing
exit 1
MOCK
    chmod +x "$MOCK_BIN/fzf"
}

create_fzf_mock_select_specific() {
    local selection="$1"
    cat > "$MOCK_BIN/fzf" <<MOCK
#!/usr/bin/env bash
echo "fzf \$*" >> "\${MOCK_LOG_DIR}/fzf.log"
cat >/dev/null  # consume stdin
echo "$selection"
MOCK
    chmod +x "$MOCK_BIN/fzf"
}

# Make podman image exists return failure (force build)
mock_podman_image_not_exists() {
    cat > "$MOCK_BIN/podman" <<MOCK
#!/usr/bin/env bash
echo "podman \$*" >> "\${MOCK_LOG_DIR}/podman.log"
case "\$1" in
    image)
        if [[ "\${2:-}" == "exists" ]]; then
            exit 1  # image does not exist
        fi
        ;;
    create) echo "mock-container-id" ;;
    build) echo "mock-image-built" ;;
    exec) ;;
    cp) ;;
    inspect)
        if [[ "\$*" == *"State.Status"* ]]; then echo "running"; fi
        if [[ "\$*" == *"State.Running"* ]]; then echo "true"; fi
        ;;
    volume)
        case "\${2:-}" in
            create) ;;
            rm) ;;
            exists) exit 0 ;;
            mount)
                local vol_mount="$TEST_ROOT/vol-mounts/\${3:-unknown}"
                mkdir -p "\$vol_mount"
                echo "\$vol_mount"
                ;;
            unmount) ;;
        esac
        ;;
    *) ;;
esac
exit 0
MOCK
    chmod +x "$MOCK_BIN/podman"
}

# Make tmux has-session succeed (session exists)
mock_tmux_session_exists() {
    cat > "$MOCK_BIN/tmux" <<'MOCK'
#!/usr/bin/env bash
echo "tmux $*" >> "${MOCK_LOG_DIR}/tmux.log"
case "$1" in
    has-session) exit 0 ;;
    *) ;;
esac
exit 0
MOCK
    chmod +x "$MOCK_BIN/tmux"
}

# Make podman inspect return "exited" status (container exists but stopped)
mock_podman_container_exited() {
    cat > "$MOCK_BIN/podman" <<MOCK
#!/usr/bin/env bash
echo "podman \$*" >> "\${MOCK_LOG_DIR}/podman.log"
case "\$1" in
    image)
        if [[ "\${2:-}" == "exists" ]]; then exit 0; fi
        ;;
    inspect)
        if [[ "\$*" == *"State.Status"* ]]; then echo "exited"; fi
        if [[ "\$*" == *"State.Running"* ]]; then echo "false"; fi
        ;;
    create) echo "mock-container-id" ;;
    start|stop|wait|exec) ;;
    cp) ;;
    rm) ;;
    volume)
        case "\${2:-}" in
            create) ;;
            rm) ;;
            exists) exit 0 ;;
            mount)
                local vol_mount="$TEST_ROOT/vol-mounts/\${3:-unknown}"
                mkdir -p "\$vol_mount"
                echo "\$vol_mount"
                ;;
            unmount) ;;
        esac
        ;;
    *)  ;;
esac
exit 0
MOCK
    chmod +x "$MOCK_BIN/podman"
}

# Make podman inspect fail (container absent)
mock_podman_container_absent() {
    cat > "$MOCK_BIN/podman" <<MOCK
#!/usr/bin/env bash
echo "podman \$*" >> "\${MOCK_LOG_DIR}/podman.log"
case "\$1" in
    image)
        if [[ "\${2:-}" == "exists" ]]; then exit 0; fi
        ;;
    inspect) exit 1 ;;
    create) echo "mock-container-id" ;;
    exec) ;;
    cp) ;;
    volume)
        case "\${2:-}" in
            create) ;;
            rm) ;;
            exists) exit 0 ;;
            mount)
                local vol_mount="$TEST_ROOT/vol-mounts/\${3:-unknown}"
                mkdir -p "\$vol_mount"
                echo "\$vol_mount"
                ;;
            unmount) ;;
        esac
        ;;
    *) ;;
esac
exit 0
MOCK
    chmod +x "$MOCK_BIN/podman"
}

# Make podman volume exists return failure
mock_podman_volume_absent() {
    cat > "$MOCK_BIN/podman" <<MOCK
#!/usr/bin/env bash
echo "podman \$*" >> "\${MOCK_LOG_DIR}/podman.log"
case "\$1" in
    image)
        if [[ "\${2:-}" == "exists" ]]; then exit 0; fi
        ;;
    inspect)
        if [[ "\$*" == *"State.Status"* ]]; then echo "running"; fi
        if [[ "\$*" == *"State.Running"* ]]; then echo "true"; fi
        ;;
    create) echo "mock-container-id" ;;
    start|stop|wait|exec) ;;
    cp) ;;
    rm) ;;
    volume)
        case "\${2:-}" in
            create) ;;
            rm) ;;
            exists) exit 1 ;;  # volume does not exist
            mount)
                local vol_mount="$TEST_ROOT/vol-mounts/\${3:-unknown}"
                mkdir -p "\$vol_mount"
                echo "\$vol_mount"
                ;;
            unmount) ;;
        esac
        ;;
    *) ;;
esac
exit 0
MOCK
    chmod +x "$MOCK_BIN/podman"
}

# ─── Git helpers ─────────────────────────────────────────────────────────────

# Create a git project in ~/projects with an initial commit
create_git_project() {
    local name="$1"
    local project_dir="$TEST_ROOT/home/projects/$name"
    mkdir -p "$project_dir"
    git -C "$project_dir" init -b main >/dev/null 2>&1
    git -C "$project_dir" -c user.name="Test" -c user.email="t@t.com" \
        commit --allow-empty -m "initial commit" >/dev/null 2>&1
}

# Create a git project with a .claude dir and CLAUDE.md
create_git_project_with_claude_files() {
    local name="$1"
    create_git_project "$name"
    local project_dir="$TEST_ROOT/home/projects/$name"
    mkdir -p "$project_dir/.claude"
    echo "test-setting" > "$project_dir/.claude/settings.json"
    echo "# Claude" > "$project_dir/CLAUDE.md"
}

# Create a non-git directory in ~/projects
create_non_git_project() {
    local name="$1"
    mkdir -p "$TEST_ROOT/home/projects/$name"
    echo "not a git repo" > "$TEST_ROOT/home/projects/$name/README.md"
}

# Add a commit to a git repo
add_commit() {
    local repo_dir="$1" msg="${2:-test commit}"
    echo "$msg" >> "$repo_dir/testfile.txt"
    git -C "$repo_dir" add -A >/dev/null 2>&1
    git -C "$repo_dir" -c user.name="Test" -c user.email="t@t.com" \
        commit -m "$msg" >/dev/null 2>&1
}

# Create a sandbox metadata directory (for testing list/delete/pull)
# Creates only metadata (projects file) + optionally a mock volume mount
create_sandbox_manually() {
    local name="$1"
    shift
    local sandbox_dir="$TEST_ROOT/home/sandboxes/$name"
    mkdir -p "$sandbox_dir"

    # Write projects file
    local projects=""
    for project in "$@"; do
        if [[ -n "$projects" ]]; then
            projects+=$'\n'
        fi
        projects+="$project"
    done
    echo "$projects" > "$sandbox_dir/projects"
}

# Create a sandbox with a mounted volume (for pull tests that need real git repos)
create_sandbox_with_mount() {
    local name="$1"
    shift
    local sandbox_dir="$TEST_ROOT/home/sandboxes/$name"
    mkdir -p "$sandbox_dir"

    # Write projects file
    local projects=""
    for project in "$@"; do
        if [[ -n "$projects" ]]; then
            projects+=$'\n'
        fi
        projects+="$project"
    done
    echo "$projects" > "$sandbox_dir/projects"

    # Create a mock volume mount directory with real git clones
    local mount_dir="$TEST_ROOT/vol-mounts/sandbox-$name"
    mkdir -p "$mount_dir"

    for project in "$@"; do
        local project_root="$TEST_ROOT/home/projects/$project"
        if [[ -d "$project_root" ]]; then
            git clone --shared "$project_root" "$mount_dir/$project" >/dev/null 2>&1
        fi
    done

    # Record mountpoint (simulate unlocked state)
    echo "$mount_dir" > "$sandbox_dir/mountpoint"
}

# ─── Run the command under test ─────────────────────────────────────────────

run_cmd() {
    # Override the CONTAINERFILE path and unset TMUX to avoid interference
    local output exit_code
    output=$(
        CONTAINERFILE="$TEST_ROOT/Claude.containerfile" \
        HOME="$TEST_ROOT/home" \
        TMUX="" \
        ANTHROPIC_API_KEY="" \
        CLAUDE_CODE_USE_VERTEX="" \
        CLOUD_ML_REGION="" \
        ANTHROPIC_VERTEX_PROJECT_ID="" \
        ANTHROPIC_MODEL="" \
        GOOGLE_CLOUD_PROJECT="" \
        GOOGLE_APPLICATION_CREDENTIALS="" \
        bash "$SANDBOX_CMD" "$@" 2>&1
    ) && exit_code=$? || exit_code=$?
    echo "$output"
    return $exit_code
}

# Run cmd with stdin piped in (for interactive prompts)
run_cmd_with_input() {
    local input="$1"
    shift
    local output exit_code
    output=$(
        echo "$input" |
        CONTAINERFILE="$TEST_ROOT/Claude.containerfile" \
        HOME="$TEST_ROOT/home" \
        TMUX="" \
        ANTHROPIC_API_KEY="" \
        CLAUDE_CODE_USE_VERTEX="" \
        CLOUD_ML_REGION="" \
        ANTHROPIC_VERTEX_PROJECT_ID="" \
        ANTHROPIC_MODEL="" \
        GOOGLE_CLOUD_PROJECT="" \
        GOOGLE_APPLICATION_CREDENTIALS="" \
        bash "$SANDBOX_CMD" "$@" 2>&1
    ) && exit_code=$? || exit_code=$?
    echo "$output"
    return $exit_code
}

# ─── Tests: Usage / Help ────────────────────────────────────────────────────

test_help_short_flag() {
    local output
    output=$(run_cmd -h)
    assert_contains "$output" "Usage:" "help text" &&
    assert_contains "$output" "claude-sandbox" "command name" &&
    assert_contains "$output" "--help" "help option listed"
}

test_help_long_flag() {
    local output
    output=$(run_cmd --help)
    assert_contains "$output" "Usage:" "help text" &&
    assert_contains "$output" "pull" "pull subcommand" &&
    assert_contains "$output" "unlock" "unlock subcommand" &&
    assert_contains "$output" "lock" "lock subcommand" &&
    assert_contains "$output" "delete" "delete subcommand" &&
    assert_contains "$output" "list" "list subcommand"
}

test_help_exit_code() {
    run_cmd --help >/dev/null 2>&1
    assert_exit_code 0 $? "help exit code"
}

# ─── Tests: Name validation ─────────────────────────────────────────────────

test_validate_name_empty() {
    local output exit_code
    output=$(run_cmd pull "" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "usage: claude-sandbox pull" "empty name caught" &&
    assert_exit_code 1 $exit_code "exits with error"
}

test_validate_name_with_space() {
    local output
    output=$(run_cmd delete "bad name" 2>&1) || true
    assert_contains "$output" "sandbox name must not contain spaces or slashes"
}

test_validate_name_with_slash() {
    local output
    output=$(run_cmd delete "bad/name" 2>&1) || true
    assert_contains "$output" "sandbox name must not contain spaces or slashes"
}

# ─── Tests: List ─────────────────────────────────────────────────────────────

test_list_no_sandboxes_dir() {
    rm -rf "$TEST_ROOT/home/sandboxes"
    local output
    output=$(run_cmd list)
    assert_contains "$output" "No sandboxes found."
}

test_list_empty_sandboxes_dir() {
    local output
    output=$(run_cmd list)
    assert_contains "$output" "No sandboxes found."
}

test_list_shows_header() {
    create_git_project "myproject"
    create_sandbox_manually "test-sb" "myproject"

    local output
    output=$(run_cmd list)
    assert_contains "$output" "NAME" "header NAME" &&
    assert_contains "$output" "CONTAINER" "header CONTAINER" &&
    assert_contains "$output" "TMUX" "header TMUX" &&
    assert_contains "$output" "VOLUME" "header VOLUME" &&
    assert_contains "$output" "PROJECTS" "header PROJECTS"
}

test_list_shows_sandbox_name() {
    create_git_project "myproject"
    create_sandbox_manually "test-sb" "myproject"

    local output
    output=$(run_cmd list)
    assert_contains "$output" "test-sb"
}

test_list_shows_projects() {
    create_git_project "proj-a"
    create_git_project "proj-b"
    create_sandbox_manually "multi" "proj-a" "proj-b"

    local output
    output=$(run_cmd list)
    assert_contains "$output" "proj-a" "project a listed" &&
    assert_contains "$output" "proj-b" "project b listed"
}

test_list_container_running() {
    create_git_project "myproject"
    create_sandbox_manually "running-sb" "myproject"

    local output
    output=$(run_cmd list)
    assert_contains "$output" "running" "container status"
}

test_list_container_absent() {
    create_git_project "myproject"
    create_sandbox_manually "absent-sb" "myproject"
    mock_podman_container_absent

    local output
    output=$(run_cmd list)
    assert_contains "$output" "absent" "container absent"
}

test_list_tmux_active() {
    create_git_project "myproject"
    create_sandbox_manually "active-sb" "myproject"
    mock_tmux_session_exists

    local output
    output=$(run_cmd list)
    assert_contains "$output" "active" "tmux active"
}

test_list_tmux_none() {
    create_git_project "myproject"
    create_sandbox_manually "no-tmux-sb" "myproject"

    local output
    output=$(run_cmd list)
    assert_contains "$output" "none" "tmux none"
}

test_list_volume_locked() {
    create_git_project "myproject"
    create_sandbox_manually "locked-sb" "myproject"
    # No mountpoint file = locked

    local output
    output=$(run_cmd list)
    assert_contains "$output" "locked" "volume locked"
}

test_list_volume_unlocked() {
    create_git_project "myproject"
    create_sandbox_manually "unlocked-sb" "myproject"
    echo "/some/path" > "$TEST_ROOT/home/sandboxes/unlocked-sb/mountpoint"

    local output
    output=$(run_cmd list)
    assert_contains "$output" "unlocked" "volume unlocked"
}

test_list_volume_absent() {
    create_git_project "myproject"
    create_sandbox_manually "vol-absent-sb" "myproject"
    mock_podman_volume_absent

    local output
    output=$(run_cmd list)
    assert_contains "$output" "absent" "volume absent"
}

test_list_multiple_sandboxes() {
    create_git_project "proj1"
    create_git_project "proj2"
    create_sandbox_manually "sb1" "proj1"
    create_sandbox_manually "sb2" "proj2"

    local output
    output=$(run_cmd list)
    assert_contains "$output" "sb1" "sandbox 1" &&
    assert_contains "$output" "sb2" "sandbox 2"
}

# ─── Tests: Create ──────────────────────────────────────────────────────────

test_create_basic() {
    create_git_project "myproject"

    local output
    output=$(run_cmd "test-sandbox")
    assert_contains "$output" "Sandbox 'test-sandbox' created." "creation message" &&
    assert_file_exists "$TEST_ROOT/home/sandboxes/test-sandbox" "sandbox dir" &&
    assert_file_exists "$TEST_ROOT/home/sandboxes/test-sandbox/projects" "projects file"
}

test_create_projects_file_content() {
    create_git_project "myproject"

    run_cmd "proj-file-sb" >/dev/null
    local content
    content=$(cat "$TEST_ROOT/home/sandboxes/proj-file-sb/projects")
    assert_contains "$content" "myproject" "projects file has project name"
}

test_create_no_code_on_host() {
    create_git_project "myproject"

    run_cmd "nocode-sb" >/dev/null
    # Sandbox dir should only have the projects file, no project subdirectories
    assert_file_not_exists "$TEST_ROOT/home/sandboxes/nocode-sb/myproject" "no project dir on host"
}

test_create_multiple_projects() {
    create_git_project "proj-a"
    create_git_project "proj-b"
    create_fzf_mock_select_all

    local output
    output=$(run_cmd "multi-sb")
    local content
    content=$(cat "$TEST_ROOT/home/sandboxes/multi-sb/projects")
    assert_contains "$content" "proj-a" "proj-a in projects file" &&
    assert_contains "$content" "proj-b" "proj-b in projects file"
}

test_create_existing_sandbox_resumes() {
    create_git_project "myproject"
    create_sandbox_manually "existing-sb" "myproject"

    local output
    output=$(run_cmd "existing-sb")
    assert_contains "$output" "resumed" "resumes existing sandbox"
}

test_create_no_git_projects() {
    # Remove all projects
    rm -rf "$TEST_ROOT/home/projects"
    mkdir -p "$TEST_ROOT/home/projects"

    local output exit_code
    output=$(run_cmd "no-proj-sb" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "no git projects found" "no projects error"
}

test_create_skips_non_git_dirs() {
    create_non_git_project "not-git"
    create_git_project "real-git"

    local output
    output=$(run_cmd "filter-sb")
    local content
    content=$(cat "$TEST_ROOT/home/sandboxes/filter-sb/projects")
    assert_contains "$content" "real-git" "git project in projects file" &&
    assert_not_contains "$content" "not-git" "non-git not in projects file"
}

test_create_no_selection_exits_cleanly() {
    create_git_project "myproject"
    create_fzf_mock_select_none

    local output exit_code
    output=$(run_cmd "no-select-sb" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "No projects selected." "no selection message" &&
    assert_file_not_exists "$TEST_ROOT/home/sandboxes/no-select-sb" "no sandbox dir"
}

test_create_copies_claude_files_via_podman_cp() {
    create_git_project_with_claude_files "claude-proj"

    run_cmd "claude-cp-sb" >/dev/null
    assert_mock_called "podman" "cp.*\.claude.*claude-sandbox-claude-cp-sb:/sandbox/claude-proj/.claude" "podman cp .claude" &&
    assert_mock_called "podman" "cp.*CLAUDE.md.*claude-sandbox-claude-cp-sb:/sandbox/claude-proj/CLAUDE.md" "podman cp CLAUDE.md"
}

test_create_no_claude_files_still_works() {
    create_git_project "plain-proj"

    local output
    output=$(run_cmd "plain-sb")
    assert_mock_not_called "podman" "cp.*\.claude" "no .claude cp" &&
    assert_contains "$output" "Sandbox 'plain-sb' created." "still created"
}

test_create_volume_created() {
    create_git_project "myproject"

    run_cmd "vol-create-sb" >/dev/null
    assert_mock_called "podman" "volume create sandbox-vol-create-sb" "volume create"
}

test_create_container_created() {
    create_git_project "myproject"

    run_cmd "container-sb" >/dev/null
    assert_mock_called "podman" "create.*--name claude-sandbox-container-sb" "podman create"
}

test_create_container_init_flag() {
    create_git_project "myproject"

    run_cmd "init-sb" >/dev/null
    assert_mock_called "podman" "create.*--init" "init flag"
}

test_create_container_userns() {
    create_git_project "myproject"

    run_cmd "userns-sb" >/dev/null
    assert_mock_called "podman" "create.*--userns=keep-id" "userns"
}

test_create_container_security_opts() {
    create_git_project "myproject"

    run_cmd "secopt-sb" >/dev/null
    assert_mock_called "podman" "create.*--security-opt label=disable" "label=disable" &&
    assert_mock_not_called "podman" "create.*no-new-privileges" "no no-new-privileges (allows sudo)"
}

test_create_container_volume_mount() {
    create_git_project "myproject"

    run_cmd "vol-sb" >/dev/null
    assert_mock_called "podman" "create.*-v sandbox-vol-sb:/sandbox" "volume mount at /sandbox"
}

test_create_container_projects_readonly() {
    create_git_project "myproject"

    run_cmd "ro-sb" >/dev/null
    assert_mock_called "podman" "create.*-v $TEST_ROOT/home/projects:$TEST_ROOT/home/projects:ro" "projects ro"
}

test_create_container_gitconfig_copied() {
    create_git_project "myproject"

    run_cmd "gitcfg-sb" >/dev/null
    assert_mock_called "podman" "cp $TEST_ROOT/home/.gitconfig.*:/home/claude/.gitconfig" "gitconfig copied"
}

test_create_container_claude_json_mounted() {
    create_git_project "myproject"

    run_cmd "cjson-sb" >/dev/null
    assert_mock_called "podman" "create.*-v $TEST_ROOT/home/.claude.json:/home/claude/.claude.json" "claude.json"
}

test_create_container_started() {
    create_git_project "myproject"

    run_cmd "start-sb" >/dev/null
    assert_mock_called "podman" "start claude-sandbox-start-sb" "podman start"
}

test_create_container_wait_running() {
    create_git_project "myproject"

    run_cmd "wait-sb" >/dev/null
    assert_mock_called "podman" "wait --condition=running claude-sandbox-wait-sb" "podman wait"
}

test_create_git_safe_directory() {
    create_git_project "myproject"

    run_cmd "safedir-sb" >/dev/null
    assert_mock_called "podman" "exec claude-sandbox-safedir-sb git config --global --add safe.directory" "safe.directory"
}

test_create_git_clone_inside_container() {
    create_git_project "myproject"

    run_cmd "clone-sb" >/dev/null
    assert_mock_called "podman" "exec claude-sandbox-clone-sb git clone --shared .*/myproject /sandbox/myproject" "git clone inside container"
}

test_create_tmux_session() {
    create_git_project "myproject"

    run_cmd "tmux-sb" >/dev/null
    assert_mock_called "tmux" "new-session -ds sandbox/tmux-sb" "tmux new-session"
}

test_create_tmux_session_cwd_home() {
    create_git_project "myproject"

    run_cmd "homecwd-sb" >/dev/null
    assert_mock_called "tmux" "new-session -ds sandbox/homecwd-sb -c $TEST_ROOT/home" "tmux cwd is HOME"
}

test_create_tmux_window_renamed() {
    create_git_project "myproject"

    run_cmd "rename-sb" >/dev/null
    assert_mock_called "tmux" "rename-window -t sandbox/rename-sb:1 sandbox" "window renamed"
}

test_create_tmux_3_panes() {
    create_git_project "myproject"

    run_cmd "panes-sb" >/dev/null
    # Should have 2 split-window calls (initial pane + 2 splits = 3 panes)
    local splits
    splits=$(mock_call_count "tmux" "split-window")
    assert_eq "2" "$splits" "split count"
}

test_create_tmux_pane1_shell() {
    create_git_project "myproject"

    run_cmd "p1-sb" >/dev/null
    assert_mock_called "tmux" "send-keys -t sandbox/p1-sb:1.1.*podman exec.*-w.*/sandbox/myproject.*zsh -l" "pane 1 shell"
}

test_create_tmux_pane2_claude() {
    create_git_project "myproject"

    run_cmd "p2-sb" >/dev/null
    assert_mock_called "tmux" "send-keys -t sandbox/p2-sb:1.2.*claude --dangerously-skip-permissions" "pane 2 claude"
}

test_create_tmux_pane3_shell() {
    create_git_project "myproject"

    run_cmd "p3-sb" >/dev/null
    assert_mock_called "tmux" "send-keys -t sandbox/p3-sb:1.3.*podman exec.*-w.*/sandbox/myproject.*zsh -l" "pane 3 shell"
}

test_create_tmux_focus_claude_pane() {
    create_git_project "myproject"

    run_cmd "focus-sb" >/dev/null
    assert_mock_called "tmux" "select-pane -t sandbox/focus-sb:1.2" "focus claude pane"
}

test_create_tmux_attach_outside_tmux() {
    create_git_project "myproject"

    run_cmd "attach-sb" >/dev/null
    assert_mock_called "tmux" "attach-session -t sandbox/attach-sb" "attach outside tmux"
}

test_create_tmux_switch_inside_tmux() {
    create_git_project "myproject"

    local output
    output=$(
        CONTAINERFILE="$TEST_ROOT/Claude.containerfile" \
        HOME="$TEST_ROOT/home" \
        TMUX="some-session" \
        ANTHROPIC_API_KEY="" \
        CLAUDE_CODE_USE_VERTEX="" \
        CLOUD_ML_REGION="" \
        ANTHROPIC_VERTEX_PROJECT_ID="" \
        ANTHROPIC_MODEL="" \
        GOOGLE_CLOUD_PROJECT="" \
        GOOGLE_APPLICATION_CREDENTIALS="" \
        bash "$SANDBOX_CMD" "switch-sb" 2>&1
    )
    assert_mock_called "tmux" "switch-client -t sandbox/switch-sb" "switch inside tmux"
}

test_create_output_summary() {
    create_git_project "myproject"

    local output
    output=$(run_cmd "summary-sb")
    assert_contains "$output" "Volume:" "volume in summary" &&
    assert_contains "$output" "Container:" "container in summary" &&
    assert_contains "$output" "Session:" "session in summary" &&
    assert_contains "$output" "sandbox/summary-sb" "session name"
}

test_create_image_cached() {
    create_git_project "myproject"

    run_cmd "cached-sb" >/dev/null
    # podman image exists returns 0 (default), so build should not be called
    assert_mock_not_called "podman" "^podman build" "no build when cached"
}

test_create_image_built_when_missing() {
    create_git_project "myproject"
    mock_podman_image_not_exists

    run_cmd "build-sb" >/dev/null
    assert_mock_called "podman" "build" "build when missing"
}

test_create_session_symlink() {
    create_git_project "myproject"

    run_cmd "symlink-sb" >/dev/null
    local claude_projects_dir="$TEST_ROOT/home/.claude/projects"
    local sandbox_mangled
    sandbox_mangled="$(echo "/sandbox/myproject" | tr '/' '-')"
    local host_mangled
    host_mangled="$(echo "$TEST_ROOT/home/projects/myproject" | tr '/' '-')"

    assert_file_exists "$claude_projects_dir/$sandbox_mangled" "symlink exists" &&
    [[ -L "$claude_projects_dir/$sandbox_mangled" ]] || { fail "expected symlink, not regular file"; return 1; }
    local target
    target="$(readlink "$claude_projects_dir/$sandbox_mangled")"
    assert_eq "$host_mangled" "$target" "symlink target is relative host mangled path"
}

test_create_primary_project_is_first() {
    create_git_project "alpha"
    create_git_project "beta"
    create_fzf_mock_select_all

    run_cmd "primary-sb" >/dev/null
    # The primary project dir should be used in tmux send-keys for all panes
    assert_mock_called "tmux" "send-keys.*alpha" "primary project used"
}

test_create_env_vars_passed() {
    create_git_project "myproject"

    local output
    output=$(
        CONTAINERFILE="$TEST_ROOT/Claude.containerfile" \
        HOME="$TEST_ROOT/home" \
        TMUX="" \
        ANTHROPIC_API_KEY="test-key-123" \
        CLAUDE_CODE_USE_VERTEX="" \
        CLOUD_ML_REGION="" \
        ANTHROPIC_VERTEX_PROJECT_ID="" \
        ANTHROPIC_MODEL="" \
        GOOGLE_CLOUD_PROJECT="" \
        GOOGLE_APPLICATION_CREDENTIALS="" \
        bash "$SANDBOX_CMD" "env-sb" 2>&1
    )
    assert_mock_called "podman" "ANTHROPIC_API_KEY=test-key-123" "API key passed"
}

test_create_commit_signing_disabled() {
    create_git_project "myproject"

    run_cmd "nosign-sb" >/dev/null
    assert_mock_called "podman" "exec.*git config --global commit.gpgsign false" "commit signing disabled" &&
    assert_mock_called "podman" "exec.*git config --global tag.gpgsign false" "tag signing disabled"
}

test_create_gitconfig_xdg_fallback() {
    create_git_project "myproject"
    # Remove ~/.gitconfig and create XDG config
    rm -f "$TEST_ROOT/home/.gitconfig"
    mkdir -p "$TEST_ROOT/home/.config/git"
    cat > "$TEST_ROOT/home/.config/git/config" <<'GITCFG'
[user]
    name = Test User
    email = test@example.com
GITCFG

    run_cmd "xdg-sb" >/dev/null
    assert_mock_called "podman" "cp $TEST_ROOT/home/.config/git/config.*:/home/claude/.gitconfig" "xdg git config copied"

    # Restore for subsequent tests
    cat > "$TEST_ROOT/home/.gitconfig" <<'GITCFG'
[user]
    name = Test User
    email = test@example.com
[init]
    defaultBranch = main
GITCFG
}

test_create_claude_dir_items_mounted() {
    create_git_project "myproject"
    # The ~/.claude/projects and ~/.claude/settings dirs should be mounted
    # but ~/.claude/local should be excluded

    mkdir -p "$TEST_ROOT/home/.claude/local"
    touch "$TEST_ROOT/home/.claude/local/somefile"

    run_cmd "claude-mount-sb" >/dev/null
    assert_mock_called "podman" "create.*-v $TEST_ROOT/home/.claude/projects:/home/claude/.claude/projects" "claude projects mounted" &&
    assert_mock_not_called "podman" "create.*/\.claude/local:/home/claude/\.claude/local" "local excluded"
}

test_create_sources_local_rc() {
    create_git_project "myproject"
    # Create .local.rc that exports an env var
    cat > "$TEST_ROOT/home/.local.rc" <<'RC'
export ANTHROPIC_API_KEY="from-local-rc"
RC

    run_cmd "localrc-sb" >/dev/null
    assert_mock_called "podman" "ANTHROPIC_API_KEY=from-local-rc" "env from .local.rc"
    rm -f "$TEST_ROOT/home/.local.rc"
}

test_create_cleanup_on_all_clones_fail() {
    create_git_project "myproject"
    create_fzf_mock_select_specific "myproject"

    # Create a podman mock where exec git clone fails
    cat > "$MOCK_BIN/podman" <<MOCK
#!/usr/bin/env bash
echo "podman \$*" >> "\${MOCK_LOG_DIR}/podman.log"
case "\$1" in
    image)
        if [[ "\${2:-}" == "exists" ]]; then exit 0; fi
        ;;
    create) echo "mock-container-id" ;;
    start|stop|wait) ;;
    exec)
        if [[ "\$*" == *"git clone"* ]]; then
            exit 1  # clone fails
        fi
        ;;
    cp) ;;
    rm) ;;
    inspect)
        if [[ "\$*" == *"State.Status"* ]]; then echo "running"; fi
        ;;
    build) echo "mock-image-built" ;;
    volume)
        case "\${2:-}" in
            create) ;;
            rm) ;;
            exists) exit 0 ;;
        esac
        ;;
esac
exit 0
MOCK
    chmod +x "$MOCK_BIN/podman"

    local output exit_code
    output=$(run_cmd "fail-sb" 2>&1) && exit_code=$? || exit_code=$?
    assert_file_not_exists "$TEST_ROOT/home/sandboxes/fail-sb" "cleaned up on failure" &&
    assert_mock_called "podman" "volume rm sandbox-fail-sb" "volume cleaned up"
}

# ─── Tests: Unlock ───────────────────────────────────────────────────────────

test_unlock_no_name() {
    local output exit_code
    output=$(run_cmd unlock 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "usage: claude-sandbox unlock" "usage hint" &&
    assert_exit_code 1 $exit_code "exit code"
}

test_unlock_nonexistent_sandbox() {
    local output exit_code
    output=$(run_cmd unlock "nonexistent" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "does not exist" "not found error"
}

test_unlock_mounts_volume() {
    create_git_project "myproject"
    create_sandbox_manually "unlock-test" "myproject"

    local output
    output=$(run_cmd unlock "unlock-test")
    assert_contains "$output" "unlocked" "unlock message" &&
    assert_mock_called "podman" "volume mount sandbox-unlock-test" "volume mount called" &&
    assert_file_exists "$TEST_ROOT/home/sandboxes/unlock-test/mountpoint" "mountpoint file created"
}

test_unlock_already_unlocked() {
    create_git_project "myproject"
    create_sandbox_manually "already-unlocked" "myproject"
    echo "/some/mount/path" > "$TEST_ROOT/home/sandboxes/already-unlocked/mountpoint"

    local output
    output=$(run_cmd unlock "already-unlocked")
    assert_contains "$output" "already unlocked" "already unlocked message"
}

# ─── Tests: Lock ─────────────────────────────────────────────────────────────

test_lock_no_name() {
    local output exit_code
    output=$(run_cmd lock 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "usage: claude-sandbox lock" "usage hint" &&
    assert_exit_code 1 $exit_code "exit code"
}

test_lock_nonexistent_sandbox() {
    local output exit_code
    output=$(run_cmd lock "nonexistent" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "does not exist" "not found error"
}

test_lock_unmounts_volume() {
    create_git_project "myproject"
    create_sandbox_manually "lock-test" "myproject"
    echo "/some/mount/path" > "$TEST_ROOT/home/sandboxes/lock-test/mountpoint"

    local output
    output=$(run_cmd lock "lock-test")
    assert_contains "$output" "locked" "lock message" &&
    assert_mock_called "podman" "volume unmount sandbox-lock-test" "volume unmount called" &&
    assert_file_not_exists "$TEST_ROOT/home/sandboxes/lock-test/mountpoint" "mountpoint file removed"
}

test_lock_already_locked() {
    create_git_project "myproject"
    create_sandbox_manually "already-locked" "myproject"
    # No mountpoint file = already locked

    local output
    output=$(run_cmd lock "already-locked")
    assert_contains "$output" "already locked" "already locked message"
}

# ─── Tests: Pull ─────────────────────────────────────────────────────────────

test_pull_no_name() {
    local output exit_code
    output=$(run_cmd pull 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "usage: claude-sandbox pull" "usage hint" &&
    assert_exit_code 1 $exit_code "exit code"
}

test_pull_nonexistent_sandbox() {
    local output exit_code
    output=$(run_cmd pull "nonexistent" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "does not exist" "not found error"
}

test_pull_no_new_commits() {
    create_git_project "myproject"
    create_sandbox_with_mount "no-diff" "myproject"

    local output
    output=$(run_cmd pull "no-diff")
    assert_contains "$output" "No new commits" "no new commits"
}

test_pull_detects_new_commits() {
    create_git_project "myproject"
    create_sandbox_with_mount "has-diff" "myproject"
    add_commit "$TEST_ROOT/vol-mounts/sandbox-has-diff/myproject" "sandbox change"

    local output
    output=$(run_cmd_with_input "s" pull "has-diff")
    assert_contains "$output" "New commits:" "shows new commits" &&
    assert_contains "$output" "Diff summary:" "shows diff summary" &&
    assert_contains "$output" "sandbox change" "shows commit message"
}

test_pull_cherry_pick() {
    create_git_project "myproject"
    create_sandbox_with_mount "cp-test" "myproject"
    add_commit "$TEST_ROOT/vol-mounts/sandbox-cp-test/myproject" "cherry-pick me"

    local host_head_before
    host_head_before=$(git -C "$TEST_ROOT/home/projects/myproject" rev-parse HEAD)

    run_cmd_with_input "c" pull "cp-test" >/dev/null

    local host_head_after
    host_head_after=$(git -C "$TEST_ROOT/home/projects/myproject" rev-parse HEAD)

    if [[ "$host_head_before" != "$host_head_after" ]]; then
        # Verify the commit message
        local msg
        msg=$(git -C "$TEST_ROOT/home/projects/myproject" log -1 --format=%s)
        assert_eq "cherry-pick me" "$msg" "cherry-picked commit message"
    else
        fail "host HEAD unchanged after cherry-pick"
    fi
}

test_pull_cherry_pick_multiple() {
    create_git_project "myproject"
    create_sandbox_with_mount "cp-multi" "myproject"
    add_commit "$TEST_ROOT/vol-mounts/sandbox-cp-multi/myproject" "commit one"
    add_commit "$TEST_ROOT/vol-mounts/sandbox-cp-multi/myproject" "commit two"

    run_cmd_with_input "c" pull "cp-multi" >/dev/null

    local log
    log=$(git -C "$TEST_ROOT/home/projects/myproject" log --oneline -3)
    assert_contains "$log" "commit one" "first commit" &&
    assert_contains "$log" "commit two" "second commit"
}

test_pull_rebase() {
    create_git_project "myproject"
    create_sandbox_with_mount "rb-test" "myproject"
    add_commit "$TEST_ROOT/vol-mounts/sandbox-rb-test/myproject" "rebase me"

    run_cmd_with_input "r" pull "rb-test" >/dev/null

    local host_head sandbox_head
    host_head=$(git -C "$TEST_ROOT/home/projects/myproject" rev-parse HEAD)
    sandbox_head=$(git -C "$TEST_ROOT/vol-mounts/sandbox-rb-test/myproject" rev-parse HEAD)

    assert_eq "$sandbox_head" "$host_head" "heads match after rebase"
}

test_pull_skip() {
    create_git_project "myproject"
    create_sandbox_with_mount "skip-test" "myproject"
    add_commit "$TEST_ROOT/vol-mounts/sandbox-skip-test/myproject" "should be skipped"

    local host_head_before
    host_head_before=$(git -C "$TEST_ROOT/home/projects/myproject" rev-parse HEAD)

    local output
    output=$(run_cmd_with_input "s" pull "skip-test")

    local host_head_after
    host_head_after=$(git -C "$TEST_ROOT/home/projects/myproject" rev-parse HEAD)

    assert_eq "$host_head_before" "$host_head_after" "host unchanged after skip" &&
    assert_contains "$output" "Skipping" "skip message"
}

test_pull_adds_remote() {
    create_git_project "myproject"
    create_sandbox_with_mount "remote-test" "myproject"

    run_cmd_with_input "s" pull "remote-test" >/dev/null 2>&1 || true

    # Check that the remote was added to the host project
    local remotes
    remotes=$(git -C "$TEST_ROOT/home/projects/myproject" remote)
    assert_contains "$remotes" "sandbox-remote-test" "remote added"
}

test_pull_reuses_existing_remote() {
    create_git_project "myproject"
    create_sandbox_with_mount "reuse-remote" "myproject"

    # Add remote manually first
    git -C "$TEST_ROOT/home/projects/myproject" remote add "sandbox-reuse-remote" \
        "$TEST_ROOT/vol-mounts/sandbox-reuse-remote/myproject" 2>/dev/null

    # Should not fail trying to add duplicate remote
    local exit_code
    run_cmd_with_input "s" pull "reuse-remote" >/dev/null 2>&1 && exit_code=$? || exit_code=$?
    assert_exit_code 0 $exit_code "no error with existing remote"
}

test_pull_skips_missing_host_project() {
    create_git_project "exists-proj"
    create_sandbox_with_mount "partial" "exists-proj"
    # Add a fake project to the projects file
    echo "missing-proj" >> "$TEST_ROOT/home/sandboxes/partial/projects"

    local output
    output=$(run_cmd pull "partial" 2>&1)
    local found=false
    if [[ "$output" == *"Warning"* ]] || [[ "$output" == *"No new commits"* ]]; then
        found=true
    fi
    if [[ "$found" == "true" ]]; then
        return 0
    else
        fail "expected 'Warning' or 'No new commits' in output, got: $output"
        return 1
    fi
}

test_pull_no_projects_in_sandbox() {
    mkdir -p "$TEST_ROOT/home/sandboxes/empty-sb"

    local output
    output=$(run_cmd pull "empty-sb")
    assert_contains "$output" "No projects found" "no projects message"
}

test_pull_auto_unlocks() {
    create_git_project "myproject"
    create_sandbox_manually "auto-unlock" "myproject"
    # No mountpoint file = locked — pull should auto-unlock

    local output
    output=$(run_cmd pull "auto-unlock")
    assert_mock_called "podman" "volume mount sandbox-auto-unlock" "auto-unlock called"
}

test_pull_auto_locks_after() {
    create_git_project "myproject"
    create_sandbox_manually "auto-lock" "myproject"
    # No mountpoint file = locked — pull should auto-lock after

    run_cmd pull "auto-lock" >/dev/null 2>&1 || true
    assert_mock_called "podman" "volume unmount sandbox-auto-lock" "auto-lock after pull"
}

test_pull_invalid_option_loops() {
    create_git_project "myproject"
    create_sandbox_with_mount "invalid-opt" "myproject"
    add_commit "$TEST_ROOT/vol-mounts/sandbox-invalid-opt/myproject" "test"

    # Send invalid option 'x' then 's' to skip
    local output
    output=$(printf 'x\ns\n' | \
        CONTAINERFILE="$TEST_ROOT/Claude.containerfile" \
        HOME="$TEST_ROOT/home" \
        TMUX="" \
        ANTHROPIC_API_KEY="" \
        CLAUDE_CODE_USE_VERTEX="" \
        CLOUD_ML_REGION="" \
        ANTHROPIC_VERTEX_PROJECT_ID="" \
        ANTHROPIC_MODEL="" \
        GOOGLE_CLOUD_PROJECT="" \
        GOOGLE_APPLICATION_CREDENTIALS="" \
        bash "$SANDBOX_CMD" pull "invalid-opt" 2>&1)
    assert_contains "$output" "Invalid option" "invalid option message" &&
    assert_contains "$output" "Skipping" "eventually skipped"
}

# ─── Tests: Delete ───────────────────────────────────────────────────────────

test_delete_no_name() {
    local output exit_code
    output=$(run_cmd delete 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "usage: claude-sandbox delete" "usage hint"
}

test_delete_nonexistent() {
    local output exit_code
    output=$(run_cmd delete "nope" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "does not exist" "not found error"
}

test_delete_clean_sandbox() {
    create_git_project "myproject"
    create_sandbox_manually "clean-del" "myproject"

    local output
    output=$(run_cmd delete "clean-del")
    assert_contains "$output" "Sandbox 'clean-del' deleted." "deletion message" &&
    assert_file_not_exists "$TEST_ROOT/home/sandboxes/clean-del" "dir removed"
}

test_delete_kills_tmux_session() {
    create_git_project "myproject"
    create_sandbox_manually "tmux-del" "myproject"

    run_cmd delete "tmux-del" >/dev/null
    assert_mock_called "tmux" "kill-session -t sandbox/tmux-del" "tmux killed"
}

test_delete_stops_container() {
    create_git_project "myproject"
    create_sandbox_manually "stop-del" "myproject"

    run_cmd delete "stop-del" >/dev/null
    assert_mock_called "podman" "stop claude-sandbox-stop-del" "container stopped"
}

test_delete_removes_container() {
    create_git_project "myproject"
    create_sandbox_manually "rm-del" "myproject"

    run_cmd delete "rm-del" >/dev/null
    assert_mock_called "podman" "rm -f claude-sandbox-rm-del" "container removed"
}

test_delete_removes_volume() {
    create_git_project "myproject"
    create_sandbox_manually "vol-del" "myproject"

    run_cmd delete "vol-del" >/dev/null
    assert_mock_called "podman" "volume rm sandbox-vol-del" "volume removed"
}

test_delete_removes_git_remote() {
    create_git_project "myproject"
    create_sandbox_manually "remote-del" "myproject"
    # Add the remote that pull would have added
    git -C "$TEST_ROOT/home/projects/myproject" remote add "sandbox-remote-del" \
        "/some/path/myproject" 2>/dev/null

    run_cmd delete "remote-del" >/dev/null

    local remotes
    remotes=$(git -C "$TEST_ROOT/home/projects/myproject" remote)
    assert_not_contains "$remotes" "sandbox-remote-del" "remote removed"
}

test_delete_unmounts_if_unlocked() {
    create_git_project "myproject"
    create_sandbox_manually "unmount-del" "myproject"
    echo "/some/mount/path" > "$TEST_ROOT/home/sandboxes/unmount-del/mountpoint"

    run_cmd delete "unmount-del" >/dev/null
    assert_mock_called "podman" "volume unmount sandbox-unmount-del" "volume unmounted"
}

test_delete_clean_no_prompt() {
    create_git_project "myproject"
    create_sandbox_manually "noprompt-del" "myproject"

    local output
    output=$(run_cmd delete "noprompt-del")
    assert_not_contains "$output" "Delete anyway?" "no prompt for clean" &&
    assert_contains "$output" "deleted" "deleted"
}

test_delete_removes_sandbox_dir() {
    create_git_project "myproject"
    create_sandbox_manually "rmdir-del" "myproject"

    run_cmd delete "rmdir-del" >/dev/null
    assert_file_not_exists "$TEST_ROOT/home/sandboxes/rmdir-del" "dir removed"
}

test_delete_removes_session_symlinks() {
    create_git_project "myproject"
    local claude_projects_dir="$TEST_ROOT/home/.claude/projects"
    local sandbox_mangled
    sandbox_mangled="$(echo "/sandbox/myproject" | tr '/' '-')"
    local host_mangled
    host_mangled="$(echo "$TEST_ROOT/home/projects/myproject" | tr '/' '-')"

    # Create the symlink that cmd_create would have made
    mkdir -p "$claude_projects_dir/$host_mangled"
    ln -snf -- "$host_mangled" "$claude_projects_dir/$sandbox_mangled"

    create_sandbox_manually "symlink-del" "myproject"

    run_cmd delete "symlink-del" >/dev/null
    assert_file_not_exists "$claude_projects_dir/$sandbox_mangled" "symlink removed" &&
    assert_file_exists "$claude_projects_dir/$host_mangled" "host dir preserved"
}

# Note: dirty checks in delete now go through podman exec, which in our mock
# returns empty output (clean), so we can't easily test dirty warnings without
# a more complex mock. We test the basic flow above.

# ─── Tests: Build ────────────────────────────────────────────────────────────

test_build_skips_when_cached() {
    run_cmd build >/dev/null
    assert_mock_not_called "podman" "^podman build" "no build when cached"
}

test_build_when_missing() {
    mock_podman_image_not_exists

    run_cmd build >/dev/null
    assert_mock_called "podman" "build" "build when missing"
}

test_build_force_removes_and_rebuilds() {
    run_cmd build -f >/dev/null
    assert_mock_called "podman" "rmi -f" "force removes existing image" &&
    assert_mock_called "podman" "build" "rebuilds after force remove"
}

# ─── Tests: Subcommand dispatch ──────────────────────────────────────────────

test_dispatch_no_args_creates() {
    create_git_project "myproject"
    create_fzf_mock_select_none

    local output
    output=$(run_cmd 2>&1) || true
    # Without a name arg it prompts, but with no tty it will fail or show "No projects"
    # The key test is that it doesn't error with "unknown subcommand"
    assert_not_contains "$output" "unknown" "dispatches to create"
}

test_dispatch_unknown_arg_creates() {
    create_git_project "dispatch-proj"
    create_fzf_mock_select_specific "dispatch-proj"

    local output
    output=$(run_cmd "dispatch-test-sb" 2>&1)
    # Should dispatch to cmd_create — look for creation output
    local found=false
    if [[ "$output" == *"created"* ]] || [[ "$output" == *"Selected"* ]] || [[ "$output" == *"No projects"* ]]; then
        found=true
    fi
    if [[ "$found" == "true" ]]; then
        return 0
    else
        fail "expected create output, got: $output"
        return 1
    fi
}

# ─── Tests: Container naming ────────────────────────────────────────────────

test_container_name_format() {
    create_git_project "myproject"

    run_cmd "naming-sb" >/dev/null
    assert_mock_called "podman" "claude-sandbox-naming-sb" "container naming"
}

test_tmux_session_name_format() {
    create_git_project "myproject"

    run_cmd "sess-sb" >/dev/null
    assert_mock_called "tmux" "sandbox/sess-sb" "session naming"
}

# ─── Tests: Edge cases ──────────────────────────────────────────────────────

test_name_with_hyphens() {
    create_git_project "myproject"

    local output
    output=$(run_cmd "my-hyphenated-name")
    assert_contains "$output" "Sandbox 'my-hyphenated-name' created."
}

test_name_with_underscores() {
    create_git_project "myproject"

    local output
    output=$(run_cmd "my_underscored_name")
    assert_contains "$output" "Sandbox 'my_underscored_name' created."
}

test_name_with_dots() {
    create_git_project "myproject"

    local output
    output=$(run_cmd "v1.2.3")
    assert_contains "$output" "Sandbox 'v1.2.3' created."
}

# ─── Tests: Resume ───────────────────────────────────────────────────────────

test_resume_switches_to_existing_session() {
    create_git_project "myproject"
    create_sandbox_manually "active-resume" "myproject"
    mock_tmux_session_exists

    local output
    output=$(run_cmd "active-resume")
    assert_contains "$output" "Switching to sandbox 'active-resume'" "switch message" &&
    assert_mock_called "tmux" "attach-session -t sandbox/active-resume" "attaches to session"
}

test_resume_restarts_exited_container() {
    create_git_project "myproject"
    create_sandbox_manually "exited-resume" "myproject"
    mock_podman_container_exited

    local output
    output=$(run_cmd "exited-resume")
    assert_contains "$output" "Starting container" "starts container" &&
    assert_mock_called "podman" "start claude-sandbox-exited-resume" "podman start called" &&
    assert_contains "$output" "resumed" "resumed message"
}

test_resume_creates_tmux_session() {
    create_git_project "myproject"
    create_sandbox_manually "tmux-resume" "myproject"

    run_cmd "tmux-resume" >/dev/null
    assert_mock_called "tmux" "new-session -ds sandbox/tmux-resume" "tmux new-session"
}

test_resume_tmux_cwd_home() {
    create_git_project "myproject"
    create_sandbox_manually "home-resume" "myproject"

    run_cmd "home-resume" >/dev/null
    assert_mock_called "tmux" "new-session -ds sandbox/home-resume -c $TEST_ROOT/home" "tmux cwd is HOME"
}

test_resume_creates_3_panes() {
    create_git_project "myproject"
    create_sandbox_manually "panes-resume" "myproject"

    run_cmd "panes-resume" >/dev/null
    local splits
    splits=$(mock_call_count "tmux" "split-window")
    assert_eq "2" "$splits" "split count"
}

test_resume_pane2_runs_claude() {
    create_git_project "myproject"
    create_sandbox_manually "claude-resume" "myproject"

    run_cmd "claude-resume" >/dev/null
    assert_mock_called "tmux" "send-keys -t sandbox/claude-resume:1.2.*claude --dangerously-skip-permissions" "pane 2 claude"
}

test_resume_panes_use_sandbox_mount() {
    create_git_project "myproject"
    create_sandbox_manually "mount-resume" "myproject"

    run_cmd "mount-resume" >/dev/null
    assert_mock_called "tmux" "send-keys.*-w.*/sandbox/myproject" "panes use /sandbox mount"
}

test_resume_container_absent_dies() {
    create_git_project "myproject"
    create_sandbox_manually "absent-resume" "myproject"
    mock_podman_container_absent

    local output exit_code
    output=$(run_cmd "absent-resume" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "not found" "container not found error" &&
    assert_exit_code 1 $exit_code "exit code"
}

test_resume_no_projects_dies() {
    mkdir -p "$TEST_ROOT/home/sandboxes/empty-resume"

    local output exit_code
    output=$(run_cmd "empty-resume" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "no projects found" "no projects error" &&
    assert_exit_code 1 $exit_code "exit code"
}

test_resume_output_summary() {
    create_git_project "myproject"
    create_sandbox_manually "summary-resume" "myproject"

    local output
    output=$(run_cmd "summary-resume")
    assert_contains "$output" "Volume:" "volume in summary" &&
    assert_contains "$output" "Container:" "container in summary" &&
    assert_contains "$output" "Session:" "session in summary" &&
    assert_contains "$output" "sandbox/summary-resume" "session name"
}

# ─── Main ────────────────────────────────────────────────────────────────────

main() {
    echo "=== claude-sandbox test suite ==="
    echo ""

    setup_test_env
    trap teardown_test_env EXIT

    echo "--- Usage / Help ---"
    run_test "help: -h flag shows usage" test_help_short_flag
    run_test "help: --help flag shows usage" test_help_long_flag
    run_test "help: exit code is 0" test_help_exit_code

    echo ""
    echo "--- Name Validation ---"
    run_test "validate: empty name rejected" test_validate_name_empty
    run_test "validate: name with space rejected" test_validate_name_with_space
    run_test "validate: name with slash rejected" test_validate_name_with_slash

    echo ""
    echo "--- List ---"
    run_test "list: no sandboxes dir" test_list_no_sandboxes_dir
    run_test "list: empty sandboxes dir" test_list_empty_sandboxes_dir
    run_test "list: shows header" test_list_shows_header
    run_test "list: shows sandbox name" test_list_shows_sandbox_name
    run_test "list: shows projects" test_list_shows_projects
    run_test "list: container running status" test_list_container_running
    run_test "list: container absent status" test_list_container_absent
    run_test "list: tmux active" test_list_tmux_active
    run_test "list: tmux none" test_list_tmux_none
    run_test "list: volume locked status" test_list_volume_locked
    run_test "list: volume unlocked status" test_list_volume_unlocked
    run_test "list: volume absent status" test_list_volume_absent
    run_test "list: multiple sandboxes" test_list_multiple_sandboxes

    echo ""
    echo "--- Create ---"
    run_test "create: basic sandbox" test_create_basic
    run_test "create: projects file content" test_create_projects_file_content
    run_test "create: no code on host" test_create_no_code_on_host
    run_test "create: multiple projects" test_create_multiple_projects
    run_test "create: existing sandbox resumes" test_create_existing_sandbox_resumes
    run_test "create: no git projects fails" test_create_no_git_projects
    run_test "create: skips non-git directories" test_create_skips_non_git_dirs
    run_test "create: no selection exits cleanly" test_create_no_selection_exits_cleanly
    run_test "create: copies claude files via podman cp" test_create_copies_claude_files_via_podman_cp
    run_test "create: works without claude files" test_create_no_claude_files_still_works
    run_test "create: volume created" test_create_volume_created
    run_test "create: cleanup on all clones fail" test_create_cleanup_on_all_clones_fail
    run_test "create: container created with correct name" test_create_container_created
    run_test "create: container --init flag" test_create_container_init_flag
    run_test "create: container --userns=keep-id" test_create_container_userns
    run_test "create: container security opts" test_create_container_security_opts
    run_test "create: volume mount at /sandbox" test_create_container_volume_mount
    run_test "create: projects dir mounted readonly" test_create_container_projects_readonly
    run_test "create: gitconfig copied" test_create_container_gitconfig_copied
    run_test "create: gitconfig XDG fallback" test_create_gitconfig_xdg_fallback
    run_test "create: claude.json mounted" test_create_container_claude_json_mounted
    run_test "create: claude dir items mounted (local excluded)" test_create_claude_dir_items_mounted
    run_test "create: commit signing disabled" test_create_commit_signing_disabled
    run_test "create: container started" test_create_container_started
    run_test "create: container wait running" test_create_container_wait_running
    run_test "create: git safe.directory set" test_create_git_safe_directory
    run_test "create: git clone inside container" test_create_git_clone_inside_container
    run_test "create: image cached (no build)" test_create_image_cached
    run_test "create: image built when missing" test_create_image_built_when_missing
    run_test "create: env vars passed to container" test_create_env_vars_passed
    run_test "create: sources .local.rc" test_create_sources_local_rc
    run_test "create: tmux session created" test_create_tmux_session
    run_test "create: tmux session cwd is HOME" test_create_tmux_session_cwd_home
    run_test "create: tmux window renamed to sandbox" test_create_tmux_window_renamed
    run_test "create: tmux 3 panes (2 splits)" test_create_tmux_3_panes
    run_test "create: pane 1 runs shell" test_create_tmux_pane1_shell
    run_test "create: pane 2 runs claude" test_create_tmux_pane2_claude
    run_test "create: pane 3 runs shell" test_create_tmux_pane3_shell
    run_test "create: focus on claude pane" test_create_tmux_focus_claude_pane
    run_test "create: attach session outside tmux" test_create_tmux_attach_outside_tmux
    run_test "create: switch client inside tmux" test_create_tmux_switch_inside_tmux
    run_test "create: output summary" test_create_output_summary
    run_test "create: session symlink created" test_create_session_symlink
    run_test "create: primary project is first selected" test_create_primary_project_is_first

    echo ""
    echo "--- Unlock ---"
    run_test "unlock: no name shows usage" test_unlock_no_name
    run_test "unlock: nonexistent sandbox fails" test_unlock_nonexistent_sandbox
    run_test "unlock: mounts volume" test_unlock_mounts_volume
    run_test "unlock: already unlocked" test_unlock_already_unlocked

    echo ""
    echo "--- Lock ---"
    run_test "lock: no name shows usage" test_lock_no_name
    run_test "lock: nonexistent sandbox fails" test_lock_nonexistent_sandbox
    run_test "lock: unmounts volume" test_lock_unmounts_volume
    run_test "lock: already locked" test_lock_already_locked

    echo ""
    echo "--- Pull ---"
    run_test "pull: no name shows usage" test_pull_no_name
    run_test "pull: nonexistent sandbox fails" test_pull_nonexistent_sandbox
    run_test "pull: no new commits" test_pull_no_new_commits
    run_test "pull: detects new commits" test_pull_detects_new_commits
    run_test "pull: cherry-pick applies commit" test_pull_cherry_pick
    run_test "pull: cherry-pick multiple commits" test_pull_cherry_pick_multiple
    run_test "pull: rebase applies changes" test_pull_rebase
    run_test "pull: skip leaves host unchanged" test_pull_skip
    run_test "pull: adds git remote to host" test_pull_adds_remote
    run_test "pull: reuses existing remote" test_pull_reuses_existing_remote
    run_test "pull: skips missing host project" test_pull_skips_missing_host_project
    run_test "pull: no projects in sandbox" test_pull_no_projects_in_sandbox
    run_test "pull: auto-unlocks if locked" test_pull_auto_unlocks
    run_test "pull: auto-locks after pull" test_pull_auto_locks_after
    run_test "pull: invalid option shows error and loops" test_pull_invalid_option_loops

    echo ""
    echo "--- Delete ---"
    run_test "delete: no name shows usage" test_delete_no_name
    run_test "delete: nonexistent sandbox fails" test_delete_nonexistent
    run_test "delete: clean sandbox deletes without prompt" test_delete_clean_sandbox
    run_test "delete: clean sandbox no prompt" test_delete_clean_no_prompt
    run_test "delete: kills tmux session" test_delete_kills_tmux_session
    run_test "delete: stops container" test_delete_stops_container
    run_test "delete: removes container" test_delete_removes_container
    run_test "delete: removes volume" test_delete_removes_volume
    run_test "delete: removes git remote from host" test_delete_removes_git_remote
    run_test "delete: unmounts if unlocked" test_delete_unmounts_if_unlocked
    run_test "delete: removes sandbox directory" test_delete_removes_sandbox_dir
    run_test "delete: removes session symlinks" test_delete_removes_session_symlinks

    echo ""
    echo "--- Build ---"
    run_test "build: skips when cached" test_build_skips_when_cached
    run_test "build: builds when missing" test_build_when_missing
    run_test "build: -f force removes and rebuilds" test_build_force_removes_and_rebuilds

    echo ""
    echo "--- Dispatch ---"
    run_test "dispatch: no args goes to create" test_dispatch_no_args_creates
    run_test "dispatch: unknown arg goes to create" test_dispatch_unknown_arg_creates

    echo ""
    echo "--- Naming ---"
    run_test "naming: container name format" test_container_name_format
    run_test "naming: tmux session name format" test_tmux_session_name_format

    echo ""
    echo "--- Resume ---"
    run_test "resume: switches to existing tmux session" test_resume_switches_to_existing_session
    run_test "resume: restarts exited container" test_resume_restarts_exited_container
    run_test "resume: creates tmux session" test_resume_creates_tmux_session
    run_test "resume: tmux cwd is HOME" test_resume_tmux_cwd_home
    run_test "resume: creates 3 panes" test_resume_creates_3_panes
    run_test "resume: pane 2 runs claude" test_resume_pane2_runs_claude
    run_test "resume: panes use /sandbox mount" test_resume_panes_use_sandbox_mount
    run_test "resume: container absent dies" test_resume_container_absent_dies
    run_test "resume: no projects dies" test_resume_no_projects_dies
    run_test "resume: output summary" test_resume_output_summary

    echo ""
    echo "--- Edge Cases ---"
    run_test "edge: name with hyphens" test_name_with_hyphens
    run_test "edge: name with underscores" test_name_with_underscores
    run_test "edge: name with dots" test_name_with_dots

    echo ""
    echo "========================================"
    echo "Results: $TESTS_PASSED passed, $TESTS_FAILED failed, $TESTS_TOTAL total"
    echo "========================================"

    if [[ "$TESTS_FAILED" -gt 0 ]]; then
        exit 1
    fi
}

main "$@"
