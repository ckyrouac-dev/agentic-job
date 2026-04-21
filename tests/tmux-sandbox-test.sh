#!/usr/bin/env bash
#
# Comprehensive test suite for tmux-sandbox
#
# Runs entirely in a temp directory with mock wrappers for openshell, tmux, and fzf.
# Uses real git repos for filesystem/git behavior validation.
#
# Usage: ./tests/tmux-sandbox-test.sh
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
SANDBOX_CMD="$REPO_DIR/bin/tmux-sandbox"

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
    echo '{"editorMode":"vim","hasCompletedOnboarding":true}' > "$TEST_ROOT/home/.claude.json"
    touch "$TEST_ROOT/home/.claude.json.backup"
    echo '{"model":"test-model"}' > "$TEST_ROOT/home/.claude/settings.json"
    echo '{"claudeAiOauth":{"accessToken":"test"}}' > "$TEST_ROOT/home/.claude/.credentials.json"
    echo '# Test CLAUDE.md' > "$TEST_ROOT/home/.claude/CLAUDE.md"

    cat > "$TEST_ROOT/home/.gitconfig" <<'GITCFG'
[user]
    name = Test User
    email = test@example.com
[init]
    defaultBranch = main
GITCFG

    create_mocks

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
    rm -rf "$TEST_ROOT/home/projects"
    rm -rf "$TEST_ROOT/home/sandboxes"
    rm -rf "$TEST_ROOT/downloads"
    mkdir -p "$TEST_ROOT/home/projects"
    mkdir -p "$TEST_ROOT/home/sandboxes"

    # Re-seed Claude config files (may have been removed by earlier tests)
    mkdir -p "$TEST_ROOT/home/.claude"
    echo '{"editorMode":"vim","hasCompletedOnboarding":true}' > "$TEST_ROOT/home/.claude.json"
    echo '{"model":"test-model"}' > "$TEST_ROOT/home/.claude/settings.json"
    echo '{"claudeAiOauth":{"accessToken":"test"}}' > "$TEST_ROOT/home/.claude/.credentials.json"
    echo '# Test CLAUDE.md' > "$TEST_ROOT/home/.claude/CLAUDE.md"

    create_mocks
}

# ─── Mock creation ──────────────────────────────────────────────────────────

create_mocks() {
    # openshell mock
    cat > "$MOCK_BIN/openshell" <<MOCK
#!/usr/bin/env bash
echo "openshell \$*" >> "\${MOCK_LOG_DIR}/openshell.log"
case "\$1" in
    sandbox)
        case "\${2:-}" in
            create)
                ;;
            delete)
                ;;
            upload)
                ;;
            download)
                # Simulate download by copying from a staging area if it exists
                # Args: openshell sandbox download <name> <sandbox-path> <dest>
                src_name="\$3"
                sandbox_path="\$4"
                dest="\$5"
                staging="$TEST_ROOT/download-staging/\${src_name}\${sandbox_path}"
                if [[ -d "\$staging" ]]; then
                    mkdir -p "\$dest"
                    cp -a "\$staging/." "\$dest/"
                fi
                ;;
            connect)
                ;;
            get)
                # Default: sandbox exists
                ;;
            list)
                # Output sandbox names from metadata dir
                if [[ -d "$TEST_ROOT/home/sandboxes" ]]; then
                    for d in "$TEST_ROOT/home/sandboxes"/*/; do
                        [[ -d "\$d" ]] || continue
                        stype="claude"
                        if [[ -f "\$d/type" ]]; then
                            stype="\$(cat "\$d/type")"
                        fi
                        if [[ "\$stype" == "openshell" ]]; then
                            basename "\$d"
                        fi
                    done
                fi
                ;;
        esac
        ;;
esac
exit 0
MOCK
    chmod +x "$MOCK_BIN/openshell"

    # ssh mock (for sandbox_ssh readiness check)
    cat > "$MOCK_BIN/ssh" <<'MOCK'
#!/usr/bin/env bash
echo "ssh $*" >> "${MOCK_LOG_DIR}/ssh.log"
exit 0
MOCK
    chmod +x "$MOCK_BIN/ssh"

    # tmux mock
    cat > "$MOCK_BIN/tmux" <<'MOCK'
#!/usr/bin/env bash
echo "tmux $*" >> "${MOCK_LOG_DIR}/tmux.log"
case "$1" in
    has-session)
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

    export MOCK_LOG_DIR
}

create_fzf_mock_select_first() {
    cat > "$MOCK_BIN/fzf" <<'MOCK'
#!/usr/bin/env bash
echo "fzf $*" >> "${MOCK_LOG_DIR}/fzf.log"
head -1
MOCK
    chmod +x "$MOCK_BIN/fzf"
}

create_fzf_mock_select_all() {
    cat > "$MOCK_BIN/fzf" <<'MOCK'
#!/usr/bin/env bash
echo "fzf $*" >> "${MOCK_LOG_DIR}/fzf.log"
cat
MOCK
    chmod +x "$MOCK_BIN/fzf"
}

create_fzf_mock_select_none() {
    cat > "$MOCK_BIN/fzf" <<'MOCK'
#!/usr/bin/env bash
echo "fzf $*" >> "${MOCK_LOG_DIR}/fzf.log"
cat >/dev/null
exit 1
MOCK
    chmod +x "$MOCK_BIN/fzf"
}

create_fzf_mock_select_specific() {
    local selection="$1"
    cat > "$MOCK_BIN/fzf" <<MOCK
#!/usr/bin/env bash
echo "fzf \$*" >> "\${MOCK_LOG_DIR}/fzf.log"
cat >/dev/null
echo "$selection"
MOCK
    chmod +x "$MOCK_BIN/fzf"
}

# Make openshell sandbox create fail
mock_openshell_create_fail() {
    cat > "$MOCK_BIN/openshell" <<MOCK
#!/usr/bin/env bash
echo "openshell \$*" >> "\${MOCK_LOG_DIR}/openshell.log"
case "\$1" in
    sandbox)
        case "\${2:-}" in
            create) exit 1 ;;
            get) exit 1 ;;
            list) ;;
            *) ;;
        esac
        ;;
esac
exit 0
MOCK
    chmod +x "$MOCK_BIN/openshell"

    # ssh must also fail so sandbox_ssh readiness check times out
    cat > "$MOCK_BIN/ssh" <<'MOCK'
#!/usr/bin/env bash
echo "ssh $*" >> "${MOCK_LOG_DIR}/ssh.log"
exit 1
MOCK
    chmod +x "$MOCK_BIN/ssh"
}

# Make openshell sandbox upload fail
mock_openshell_upload_fail() {
    cat > "$MOCK_BIN/openshell" <<MOCK
#!/usr/bin/env bash
echo "openshell \$*" >> "\${MOCK_LOG_DIR}/openshell.log"
case "\$1" in
    sandbox)
        case "\${2:-}" in
            create) ;;
            upload) exit 1 ;;
            delete) ;;
            get) ;;
            list) ;;
            *) ;;
        esac
        ;;
esac
exit 0
MOCK
    chmod +x "$MOCK_BIN/openshell"
}

# Make openshell sandbox get fail (sandbox not found)
mock_openshell_sandbox_absent() {
    cat > "$MOCK_BIN/openshell" <<MOCK
#!/usr/bin/env bash
echo "openshell \$*" >> "\${MOCK_LOG_DIR}/openshell.log"
case "\$1" in
    sandbox)
        case "\${2:-}" in
            get) exit 1 ;;
            list) ;;
            delete) ;;
            *) ;;
        esac
        ;;
esac
exit 0
MOCK
    chmod +x "$MOCK_BIN/openshell"
}

# Make tmux has-session succeed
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

# ─── Git helpers ─────────────────────────────────────────────────────────────

create_git_project() {
    local name="$1"
    local project_dir="$TEST_ROOT/home/projects/$name"
    mkdir -p "$project_dir"
    git -C "$project_dir" init -b main >/dev/null 2>&1
    git -C "$project_dir" -c user.name="Test" -c user.email="t@t.com" \
        commit --allow-empty -m "initial commit" >/dev/null 2>&1
}

create_git_project_with_claude_files() {
    local name="$1"
    create_git_project "$name"
    local project_dir="$TEST_ROOT/home/projects/$name"
    mkdir -p "$project_dir/.claude"
    echo "test-setting" > "$project_dir/.claude/settings.json"
    echo "# Claude" > "$project_dir/CLAUDE.md"
}

create_non_git_project() {
    local name="$1"
    mkdir -p "$TEST_ROOT/home/projects/$name"
    echo "not a git repo" > "$TEST_ROOT/home/projects/$name/README.md"
}

add_commit() {
    local repo_dir="$1" msg="${2:-test commit}"
    echo "$msg" >> "$repo_dir/testfile.txt"
    git -C "$repo_dir" add -A >/dev/null 2>&1
    git -C "$repo_dir" -c user.name="Test" -c user.email="t@t.com" \
        commit -m "$msg" >/dev/null 2>&1
}

# Create an openshell sandbox metadata directory
create_sandbox_manually() {
    local name="$1"
    shift
    local sandbox_dir="$TEST_ROOT/home/sandboxes/$name"
    mkdir -p "$sandbox_dir"
    echo "openshell" > "$sandbox_dir/type"

    local projects=""
    for project in "$@"; do
        if [[ -n "$projects" ]]; then
            projects+=$'\n'
        fi
        projects+="$project"
    done
    echo "$projects" > "$sandbox_dir/projects"
}

# Create a sandbox with download staging (for pull tests that need real git repos)
create_sandbox_with_download_staging() {
    local name="$1"
    shift
    create_sandbox_manually "$name" "$@"

    # Create download staging directory with real git clones
    for project in "$@"; do
        local project_root="$TEST_ROOT/home/projects/$project"
        local staging_dir="$TEST_ROOT/download-staging/$name/sandbox/$project"
        if [[ -d "$project_root" ]]; then
            mkdir -p "$(dirname "$staging_dir")"
            git clone "$project_root" "$staging_dir" >/dev/null 2>&1
        fi
    done
}

# ─── Run the command under test ─────────────────────────────────────────────

run_cmd() {
    local output exit_code
    output=$(
        HOME="$TEST_ROOT/home" \
        TMUX="" \
        OPENSHELL_CREATE_TIMEOUT=1 \
        bash "$SANDBOX_CMD" "$@" 2>&1
    ) && exit_code=$? || exit_code=$?
    echo "$output"
    return $exit_code
}

run_cmd_with_input() {
    local input="$1"
    shift
    local output exit_code
    output=$(
        echo "$input" |
        HOME="$TEST_ROOT/home" \
        TMUX="" \
        OPENSHELL_CREATE_TIMEOUT=1 \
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
    assert_contains "$output" "tmux-sandbox" "command name" &&
    assert_contains "$output" "--help" "help option listed"
}

test_help_long_flag() {
    local output
    output=$(run_cmd --help)
    assert_contains "$output" "Usage:" "help text" &&
    assert_contains "$output" "pull" "pull subcommand" &&
    assert_contains "$output" "delete" "delete subcommand" &&
    assert_contains "$output" "list" "list subcommand"
}

test_help_exit_code() {
    run_cmd --help >/dev/null 2>&1
    assert_exit_code 0 $? "help exit code"
}

test_help_no_unlock_lock() {
    local output
    output=$(run_cmd --help)
    assert_not_contains "$output" "unlock" "no unlock subcommand" &&
    assert_not_contains "$output" "lock" "no lock subcommand"
}

# ─── Tests: Name validation ─────────────────────────────────────────────────

test_validate_name_empty() {
    local output exit_code
    output=$(run_cmd pull "" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "usage: tmux-sandbox pull" "empty name caught" &&
    assert_exit_code 1 $exit_code "exits with error"
}

test_validate_name_with_space() {
    local output
    output=$(run_cmd delete "bad name" 2>&1) || true
    assert_contains "$output" "sandbox name must start with a letter/digit and contain only letters, digits, or hyphens"
}

test_validate_name_with_slash() {
    local output
    output=$(run_cmd delete "bad/name" 2>&1) || true
    assert_contains "$output" "sandbox name must start with a letter/digit and contain only letters, digits, or hyphens"
}

test_validate_name_with_leading_hyphen() {
    local output exit_code
    output=$(run_cmd delete "-badname" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "sandbox name must start with a letter/digit" "leading hyphen rejected" &&
    assert_exit_code 1 $exit_code "exit code"
}

test_validate_name_with_special_chars() {
    local output exit_code
    output=$(run_cmd delete "bad@name!" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "sandbox name must start with a letter/digit" "special chars rejected" &&
    assert_exit_code 1 $exit_code "exit code"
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
    assert_contains "$output" "OPENSHELL" "header OPENSHELL" &&
    assert_contains "$output" "TMUX" "header TMUX" &&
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

test_list_only_openshell_type() {
    create_git_project "myproject"
    # Create a claude-type sandbox
    mkdir -p "$TEST_ROOT/home/sandboxes/claude-sb"
    echo "claude" > "$TEST_ROOT/home/sandboxes/claude-sb/type"
    echo "myproject" > "$TEST_ROOT/home/sandboxes/claude-sb/projects"

    # Create an openshell-type sandbox
    create_sandbox_manually "os-sb" "myproject"

    local output
    output=$(run_cmd list)
    assert_contains "$output" "os-sb" "openshell sandbox shown" &&
    assert_not_contains "$output" "claude-sb" "claude sandbox hidden"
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

test_list_sandbox_absent() {
    create_git_project "myproject"
    create_sandbox_manually "absent-sb" "myproject"
    mock_openshell_sandbox_absent

    local output
    output=$(run_cmd list)
    assert_contains "$output" "absent" "sandbox absent"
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

test_create_type_file() {
    create_git_project "myproject"

    run_cmd "type-sb" >/dev/null
    assert_file_exists "$TEST_ROOT/home/sandboxes/type-sb/type" "type file exists"
    local content
    content=$(cat "$TEST_ROOT/home/sandboxes/type-sb/type")
    assert_eq "openshell" "$content" "type is openshell"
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

test_create_rejects_wrong_type() {
    create_git_project "myproject"
    # Create a claude-type sandbox with same name
    mkdir -p "$TEST_ROOT/home/sandboxes/wrong-type"
    echo "claude" > "$TEST_ROOT/home/sandboxes/wrong-type/type"
    echo "myproject" > "$TEST_ROOT/home/sandboxes/wrong-type/projects"

    local output exit_code
    output=$(run_cmd "wrong-type" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "already exists as type 'claude'" "wrong type error" &&
    assert_exit_code 1 $exit_code "exit code"
}

test_create_rejects_no_type_file() {
    create_git_project "myproject"
    # Create a sandbox with no type file (defaults to claude)
    mkdir -p "$TEST_ROOT/home/sandboxes/no-type"
    echo "myproject" > "$TEST_ROOT/home/sandboxes/no-type/projects"

    local output exit_code
    output=$(run_cmd "no-type" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "already exists as type 'claude'" "no type defaults to claude" &&
    assert_exit_code 1 $exit_code "exit code"
}

test_create_no_git_projects() {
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

test_create_openshell_sandbox_created() {
    create_git_project "myproject"

    run_cmd "os-create-sb" >/dev/null
    assert_mock_called "openshell" "sandbox create --name os-create-sb" "openshell create called"
}

test_create_openshell_from_flag() {
    create_git_project "myproject"

    run_cmd "from-sb" >/dev/null
    assert_mock_called "openshell" "sandbox create.*--from.*/sandbox" "from flag"
}

test_create_openshell_policy_flag() {
    create_git_project "myproject"

    run_cmd "policy-sb" >/dev/null
    assert_mock_called "openshell" "sandbox create.*--policy.*sandbox-policy.yaml" "policy flag"
}

test_create_openshell_no_tty() {
    create_git_project "myproject"

    run_cmd "no-tty-sb" >/dev/null
    assert_mock_called "openshell" "sandbox create.*--no-tty" "no-tty flag"
}

test_create_openshell_sleep_infinity() {
    create_git_project "myproject"

    run_cmd "sleep-sb" >/dev/null
    assert_mock_called "openshell" "sandbox create.*-- sleep infinity" "sleep infinity"
}

test_create_uploads_project() {
    create_git_project "myproject"

    run_cmd "upload-sb" >/dev/null
    assert_mock_called "openshell" "sandbox upload upload-sb .*/myproject /sandbox/myproject" "project uploaded"
}

test_create_uploads_claude_files() {
    create_git_project_with_claude_files "claude-proj"

    run_cmd "claude-up-sb" >/dev/null
    assert_mock_called "openshell" "sandbox upload claude-up-sb .*/claude-proj/.claude /sandbox/claude-proj/.claude" "claude dir uploaded" &&
    assert_mock_called "openshell" "sandbox upload claude-up-sb .*/claude-proj/CLAUDE.md /sandbox/claude-proj/CLAUDE.md" "CLAUDE.md uploaded"
}

test_create_no_claude_files_still_works() {
    create_git_project "plain-proj"

    local output
    output=$(run_cmd "plain-sb")
    assert_mock_not_called "openshell" "upload plain-sb .*/plain-proj/\.claude" "no project .claude upload" &&
    assert_mock_not_called "openshell" "upload plain-sb .*/plain-proj/CLAUDE\.md" "no project CLAUDE.md upload" &&
    assert_contains "$output" "Sandbox 'plain-sb' created." "still created"
}

test_create_cleanup_on_create_fail() {
    create_git_project "myproject"
    mock_openshell_create_fail

    local output exit_code
    output=$(run_cmd "fail-sb" 2>&1) && exit_code=$? || exit_code=$?
    assert_file_not_exists "$TEST_ROOT/home/sandboxes/fail-sb" "cleaned up on failure" &&
    assert_contains "$output" "timed out" "error message"
}

test_create_cleanup_on_all_uploads_fail() {
    create_git_project "myproject"
    create_fzf_mock_select_specific "myproject"
    mock_openshell_upload_fail

    local output exit_code
    output=$(run_cmd "fail-upload-sb" 2>&1) && exit_code=$? || exit_code=$?
    assert_file_not_exists "$TEST_ROOT/home/sandboxes/fail-upload-sb" "cleaned up on failure" &&
    assert_mock_called "openshell" "sandbox delete fail-upload-sb" "openshell sandbox cleaned up"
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
    local splits
    splits=$(mock_call_count "tmux" "split-window")
    assert_eq "2" "$splits" "split count"
}

test_create_tmux_pane1_openshell() {
    create_git_project "myproject"

    run_cmd "p1-sb" >/dev/null
    assert_mock_called "tmux" "send-keys -t sandbox/p1-sb:1.1.*ssh -t.*ServerAliveInterval" "pane 1 ssh connect"
}

test_create_tmux_pane2_claude() {
    create_git_project "myproject"

    run_cmd "p2-sb" >/dev/null
    assert_mock_called "tmux" "send-keys -t sandbox/p2-sb:1.2.*claude --dangerously-skip-permissions" "pane 2 claude"
}

test_create_tmux_pane3_openshell() {
    create_git_project "myproject"

    run_cmd "p3-sb" >/dev/null
    assert_mock_called "tmux" "send-keys -t sandbox/p3-sb:1.3.*ssh -t.*ServerAliveInterval" "pane 3 ssh connect"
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
        HOME="$TEST_ROOT/home" \
        TMUX="some-session" \
        OPENSHELL_CREATE_TIMEOUT=1 \
        bash "$SANDBOX_CMD" "switch-sb" 2>&1
    )
    assert_mock_called "tmux" "switch-client -t sandbox/switch-sb" "switch inside tmux"
}

test_create_output_summary() {
    create_git_project "myproject"

    local output
    output=$(run_cmd "summary-sb")
    assert_contains "$output" "Type:" "type in summary" &&
    assert_contains "$output" "openshell" "openshell type" &&
    assert_contains "$output" "Session:" "session in summary" &&
    assert_contains "$output" "sandbox/summary-sb" "session name"
}

test_create_primary_project_is_first() {
    create_git_project "alpha"
    create_git_project "beta"
    create_fzf_mock_select_all

    run_cmd "primary-sb" >/dev/null
    assert_mock_called "tmux" "send-keys.*alpha" "primary project used"
}

# ─── Tests: Claude config upload ─────────────────────────────────────────────

test_create_uploads_claude_json() {
    create_git_project "myproject"

    run_cmd "cj-sb" >/dev/null
    assert_mock_called "openshell" "sandbox upload cj-sb .*/.claude.json /sandbox" ".claude.json uploaded"
}

test_create_uploads_claude_settings() {
    create_git_project "myproject"

    run_cmd "cs-sb" >/dev/null
    assert_mock_called "openshell" "sandbox upload cs-sb .*/settings.json /sandbox/.claude" "settings.json uploaded" &&
    assert_mock_called "openshell" "sandbox upload cs-sb .*/.credentials.json /sandbox/.claude" ".credentials.json uploaded" &&
    assert_mock_called "openshell" "sandbox upload cs-sb .*/CLAUDE.md /sandbox/.claude" "CLAUDE.md uploaded"
}

test_create_no_claude_json_still_works() {
    create_git_project "myproject"
    rm -f "$TEST_ROOT/home/.claude.json"

    local output
    output=$(run_cmd "no-cj-sb")
    assert_contains "$output" "Sandbox 'no-cj-sb' created." "still created" &&
    assert_mock_not_called "openshell" "sandbox upload no-cj-sb .*/.claude.json /sandbox" "no .claude.json upload"
}

test_create_no_claude_dir_still_works() {
    create_git_project "myproject"
    rm -rf "$TEST_ROOT/home/.claude"

    local output
    output=$(run_cmd "no-cd-sb")
    assert_contains "$output" "Sandbox 'no-cd-sb' created." "still created"
}

test_resume_skips_claude_json() {
    create_git_project "myproject"
    create_sandbox_manually "rcj-sb" "myproject"

    run_cmd "rcj-sb" >/dev/null
    assert_mock_not_called "openshell" "sandbox upload rcj-sb .*/.claude.json /sandbox" ".claude.json NOT uploaded on resume"
}

test_resume_uploads_claude_settings() {
    create_git_project "myproject"
    create_sandbox_manually "rcs-sb" "myproject"

    run_cmd "rcs-sb" >/dev/null
    assert_mock_called "openshell" "sandbox upload rcs-sb .*/settings.json /sandbox/.claude" "settings.json uploaded on resume" &&
    assert_mock_called "openshell" "sandbox upload rcs-sb .*/.credentials.json /sandbox/.claude" ".credentials.json uploaded on resume" &&
    assert_mock_called "openshell" "sandbox upload rcs-sb .*/CLAUDE.md /sandbox/.claude" "CLAUDE.md uploaded on resume"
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

test_resume_checks_openshell_sandbox() {
    create_git_project "myproject"
    create_sandbox_manually "os-check" "myproject"

    run_cmd "os-check" >/dev/null
    assert_mock_called "openshell" "sandbox get os-check" "openshell get called"
}

test_resume_sandbox_absent_dies() {
    create_git_project "myproject"
    create_sandbox_manually "absent-resume" "myproject"
    mock_openshell_sandbox_absent

    local output exit_code
    output=$(run_cmd "absent-resume" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "not found" "sandbox not found error" &&
    assert_exit_code 1 $exit_code "exit code"
}

test_resume_creates_tmux_session() {
    create_git_project "myproject"
    create_sandbox_manually "tmux-resume" "myproject"

    run_cmd "tmux-resume" >/dev/null
    assert_mock_called "tmux" "new-session -ds sandbox/tmux-resume" "tmux new-session"
}

test_resume_creates_3_panes() {
    create_git_project "myproject"
    create_sandbox_manually "panes-resume" "myproject"

    run_cmd "panes-resume" >/dev/null
    local splits
    splits=$(mock_call_count "tmux" "split-window")
    assert_eq "2" "$splits" "split count"
}

test_resume_pane2_runs_claude_continue() {
    create_git_project "myproject"
    create_sandbox_manually "claude-resume" "myproject"

    run_cmd "claude-resume" >/dev/null
    assert_mock_called "tmux" "send-keys -t sandbox/claude-resume:1.2.*claude --continue --dangerously-skip-permissions" "pane 2 claude --continue"
}

test_resume_no_projects_dies() {
    mkdir -p "$TEST_ROOT/home/sandboxes/empty-resume"
    echo "openshell" > "$TEST_ROOT/home/sandboxes/empty-resume/type"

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
    assert_contains "$output" "Type:" "type in summary" &&
    assert_contains "$output" "Session:" "session in summary" &&
    assert_contains "$output" "sandbox/summary-resume" "session name"
}

# ─── Tests: Add ──────────────────────────────────────────────────────────────

test_add_no_name() {
    local output exit_code
    output=$(run_cmd add 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "usage: tmux-sandbox add" "usage hint" &&
    assert_exit_code 1 $exit_code "exit code"
}

test_add_nonexistent_sandbox() {
    local output exit_code
    output=$(run_cmd add "nonexistent" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "does not exist" "not found error" &&
    assert_exit_code 1 $exit_code "exit code"
}

test_add_wrong_type() {
    create_git_project "myproject"
    create_git_project "extra-proj"
    mkdir -p "$TEST_ROOT/home/sandboxes/wrong-type-add"
    echo "claude" > "$TEST_ROOT/home/sandboxes/wrong-type-add/type"
    echo "myproject" > "$TEST_ROOT/home/sandboxes/wrong-type-add/projects"

    local output exit_code
    output=$(run_cmd add "wrong-type-add" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "type 'claude', not openshell" "wrong type error" &&
    assert_exit_code 1 $exit_code "exit code"
}

test_add_sandbox_absent() {
    create_git_project "myproject"
    create_git_project "extra-proj"
    create_sandbox_manually "absent-add" "myproject"
    mock_openshell_sandbox_absent

    local output exit_code
    output=$(run_cmd add "absent-add" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "not found" "sandbox not found" &&
    assert_exit_code 1 $exit_code "exit code"
}

test_add_filters_existing_projects() {
    create_git_project "already-added"
    create_git_project "new-proj"
    create_sandbox_manually "filter-add" "already-added"
    create_fzf_mock_select_all

    run_cmd add "filter-add" >/dev/null
    # fzf should only have been given new-proj, not already-added
    local projects_content
    projects_content=$(cat "$TEST_ROOT/home/sandboxes/filter-add/projects")
    assert_contains "$projects_content" "new-proj" "new project added" &&
    # Count occurrences of already-added — should be exactly 1 (original)
    local count
    count=$(grep -c "already-added" "$TEST_ROOT/home/sandboxes/filter-add/projects")
    assert_eq "1" "$count" "existing project not duplicated"
}

test_add_no_available_projects() {
    create_git_project "only-proj"
    create_sandbox_manually "no-avail" "only-proj"

    local output exit_code
    output=$(run_cmd add "no-avail" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "no additional git projects available" "no projects error" &&
    assert_exit_code 1 $exit_code "exit code"
}

test_add_no_selection_exits_cleanly() {
    create_git_project "myproject"
    create_git_project "extra-proj"
    create_sandbox_manually "no-sel-add" "myproject"
    create_fzf_mock_select_none

    local output exit_code
    output=$(run_cmd add "no-sel-add" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "No projects selected." "no selection message"
}

test_add_uploads_project() {
    create_git_project "existing-proj"
    create_git_project "new-proj"
    create_sandbox_manually "upload-add" "existing-proj"
    create_fzf_mock_select_all

    run_cmd add "upload-add" >/dev/null
    assert_mock_called "openshell" "sandbox upload upload-add .*/new-proj /sandbox/new-proj" "project uploaded"
}

test_add_uploads_git_dir() {
    create_git_project "existing-proj"
    create_git_project "new-proj"
    create_sandbox_manually "git-add" "existing-proj"
    create_fzf_mock_select_all

    run_cmd add "git-add" >/dev/null
    assert_mock_called "openshell" "sandbox upload --no-git-ignore git-add .*/new-proj/.git /sandbox/new-proj/.git" ".git uploaded"
}

test_add_uploads_claude_files() {
    create_git_project "existing-proj"
    create_git_project_with_claude_files "claude-new"
    create_sandbox_manually "claude-add" "existing-proj"
    create_fzf_mock_select_all

    run_cmd add "claude-add" >/dev/null
    assert_mock_called "openshell" "sandbox upload claude-add .*/claude-new/.claude /sandbox/claude-new/.claude" "claude dir uploaded" &&
    assert_mock_called "openshell" "sandbox upload claude-add .*/claude-new/CLAUDE.md /sandbox/claude-new/CLAUDE.md" "CLAUDE.md uploaded"
}

test_add_updates_projects_file() {
    create_git_project "existing-proj"
    create_git_project "new-proj"
    create_sandbox_manually "meta-add" "existing-proj"
    create_fzf_mock_select_all

    run_cmd add "meta-add" >/dev/null
    local content
    content=$(cat "$TEST_ROOT/home/sandboxes/meta-add/projects")
    assert_contains "$content" "existing-proj" "existing project preserved" &&
    assert_contains "$content" "new-proj" "new project added"
}

test_add_output_summary() {
    create_git_project "existing-proj"
    create_git_project "new-proj"
    create_sandbox_manually "summary-add" "existing-proj"
    create_fzf_mock_select_all

    local output
    output=$(run_cmd add "summary-add")
    assert_contains "$output" "Added 1 project(s) to sandbox 'summary-add'" "summary message"
}

test_add_multiple_projects() {
    create_git_project "existing-proj"
    create_git_project "new-a"
    create_git_project "new-b"
    create_sandbox_manually "multi-add" "existing-proj"
    create_fzf_mock_select_all

    local output
    output=$(run_cmd add "multi-add")
    assert_contains "$output" "Added 2 project(s)" "multiple projects added"
    local content
    content=$(cat "$TEST_ROOT/home/sandboxes/multi-add/projects")
    assert_contains "$content" "new-a" "new-a added" &&
    assert_contains "$content" "new-b" "new-b added"
}

test_add_upload_fail_no_metadata_change() {
    create_git_project "existing-proj"
    create_git_project "fail-proj"
    create_sandbox_manually "fail-add" "existing-proj"
    create_fzf_mock_select_all
    mock_openshell_upload_fail

    local output exit_code
    output=$(run_cmd add "fail-add" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "all project uploads failed" "failure message" &&
    assert_exit_code 1 $exit_code "exit code"
}

test_add_help_shows_add() {
    local output
    output=$(run_cmd --help)
    assert_contains "$output" "add <name>" "add subcommand in help"
}

# ─── Tests: Pull ─────────────────────────────────────────────────────────────

test_pull_no_name() {
    local output exit_code
    output=$(run_cmd pull 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "usage: tmux-sandbox pull" "usage hint" &&
    assert_exit_code 1 $exit_code "exit code"
}

test_pull_nonexistent_sandbox() {
    local output exit_code
    output=$(run_cmd pull "nonexistent" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "does not exist" "not found error"
}

test_pull_checks_openshell_exists() {
    create_git_project "myproject"
    create_sandbox_manually "os-pull" "myproject"

    run_cmd pull "os-pull" >/dev/null 2>&1 || true
    assert_mock_called "openshell" "sandbox get os-pull" "openshell get called"
}

test_pull_downloads_from_sandbox() {
    create_git_project "myproject"
    create_sandbox_manually "dl-test" "myproject"

    run_cmd pull "dl-test" >/dev/null 2>&1 || true
    assert_mock_called "openshell" "sandbox download dl-test /sandbox/myproject" "download called"
}

test_pull_no_new_commits() {
    create_git_project "myproject"
    create_sandbox_with_download_staging "no-diff" "myproject"

    local output
    output=$(run_cmd pull "no-diff")
    assert_contains "$output" "No new commits" "no new commits"
}

test_pull_detects_new_commits() {
    create_git_project "myproject"
    create_sandbox_with_download_staging "has-diff" "myproject"
    # Add a commit to the staging area (simulating sandbox changes)
    add_commit "$TEST_ROOT/download-staging/has-diff/sandbox/myproject" "sandbox change"

    local output
    output=$(run_cmd_with_input "s" pull "has-diff")
    assert_contains "$output" "New commits:" "shows new commits" &&
    assert_contains "$output" "Diff summary:" "shows diff summary" &&
    assert_contains "$output" "sandbox change" "shows commit message"
}

test_pull_cherry_pick() {
    create_git_project "myproject"
    create_sandbox_with_download_staging "cp-test" "myproject"
    add_commit "$TEST_ROOT/download-staging/cp-test/sandbox/myproject" "cherry-pick me"

    local host_head_before
    host_head_before=$(git -C "$TEST_ROOT/home/projects/myproject" rev-parse HEAD)

    run_cmd_with_input "c" pull "cp-test" >/dev/null

    local host_head_after
    host_head_after=$(git -C "$TEST_ROOT/home/projects/myproject" rev-parse HEAD)

    if [[ "$host_head_before" != "$host_head_after" ]]; then
        local msg
        msg=$(git -C "$TEST_ROOT/home/projects/myproject" log -1 --format=%s)
        assert_eq "cherry-pick me" "$msg" "cherry-picked commit message"
    else
        fail "host HEAD unchanged after cherry-pick"
    fi
}

test_pull_skip() {
    create_git_project "myproject"
    create_sandbox_with_download_staging "skip-test" "myproject"
    add_commit "$TEST_ROOT/download-staging/skip-test/sandbox/myproject" "should be skipped"

    local host_head_before
    host_head_before=$(git -C "$TEST_ROOT/home/projects/myproject" rev-parse HEAD)

    local output
    output=$(run_cmd_with_input "s" pull "skip-test")

    local host_head_after
    host_head_after=$(git -C "$TEST_ROOT/home/projects/myproject" rev-parse HEAD)

    assert_eq "$host_head_before" "$host_head_after" "host unchanged after skip" &&
    assert_contains "$output" "Skipping" "skip message"
}

test_pull_no_projects_in_sandbox() {
    mkdir -p "$TEST_ROOT/home/sandboxes/empty-sb"
    echo "openshell" > "$TEST_ROOT/home/sandboxes/empty-sb/type"

    local output
    output=$(run_cmd pull "empty-sb")
    assert_contains "$output" "No projects found" "no projects message"
}

test_pull_sandbox_not_found() {
    create_git_project "myproject"
    create_sandbox_manually "gone-sb" "myproject"
    mock_openshell_sandbox_absent

    local output exit_code
    output=$(run_cmd pull "gone-sb" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "not found" "sandbox not found" &&
    assert_exit_code 1 $exit_code "exit code"
}

test_pull_cleans_up_remotes() {
    create_git_project "myproject"
    create_sandbox_with_download_staging "remote-cleanup" "myproject"

    run_cmd_with_input "s" pull "remote-cleanup" >/dev/null 2>&1 || true

    # Remote should be cleaned up after pull
    local remotes
    remotes=$(git -C "$TEST_ROOT/home/projects/myproject" remote 2>/dev/null)
    assert_not_contains "${remotes:-}" "openshell-remote-cleanup" "remote cleaned up"
}

# ─── Tests: Delete ───────────────────────────────────────────────────────────

test_delete_no_name() {
    local output exit_code
    output=$(run_cmd delete 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "usage: tmux-sandbox delete" "usage hint"
}

test_delete_nonexistent() {
    local output exit_code
    output=$(run_cmd delete "nope" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "does not exist" "not found error"
}

test_delete_sandbox() {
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

test_delete_openshell_sandbox_deleted() {
    create_git_project "myproject"
    create_sandbox_manually "os-del" "myproject"

    run_cmd delete "os-del" >/dev/null
    assert_mock_called "openshell" "sandbox delete os-del" "openshell delete called"
}

test_delete_removes_git_remote() {
    create_git_project "myproject"
    create_sandbox_manually "remote-del" "myproject"
    git -C "$TEST_ROOT/home/projects/myproject" remote add "openshell-remote-del" \
        "/some/path/myproject" 2>/dev/null

    run_cmd delete "remote-del" >/dev/null

    local remotes
    remotes=$(git -C "$TEST_ROOT/home/projects/myproject" remote)
    assert_not_contains "$remotes" "openshell-remote-del" "remote removed"
}

test_delete_removes_sandbox_dir() {
    create_git_project "myproject"
    create_sandbox_manually "rmdir-del" "myproject"

    run_cmd delete "rmdir-del" >/dev/null
    assert_file_not_exists "$TEST_ROOT/home/sandboxes/rmdir-del" "dir removed"
}

# ─── Tests: Subcommand dispatch ──────────────────────────────────────────────

test_dispatch_no_args_creates() {
    create_git_project "myproject"
    create_fzf_mock_select_none

    local output
    output=$(run_cmd 2>&1) || true
    assert_not_contains "$output" "unknown" "dispatches to create"
}

test_dispatch_unknown_arg_creates() {
    create_git_project "dispatch-proj"
    create_fzf_mock_select_specific "dispatch-proj"

    local output
    output=$(run_cmd "dispatch-test-sb" 2>&1)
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

# ─── Tests: Naming ──────────────────────────────────────────────────────────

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

test_name_with_underscores_rejected() {
    create_git_project "myproject"

    local output exit_code
    output=$(run_cmd "my_underscored_name" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "sandbox name must start with a letter/digit" "underscores rejected" &&
    assert_exit_code 1 $exit_code "exit code"
}

test_name_with_dots_rejected() {
    create_git_project "myproject"

    local output exit_code
    output=$(run_cmd "v1.2.3" 2>&1) && exit_code=$? || exit_code=$?
    assert_contains "$output" "sandbox name must start with a letter/digit" "dots rejected" &&
    assert_exit_code 1 $exit_code "exit code"
}

test_name_with_only_digits() {
    create_git_project "myproject"

    local output
    output=$(run_cmd "12345")
    assert_contains "$output" "Sandbox '12345' created." "numeric names allowed"
}

# ─── Main ────────────────────────────────────────────────────────────────────

main() {
    echo "=== tmux-sandbox test suite ==="
    echo ""

    setup_test_env
    trap teardown_test_env EXIT

    echo "--- Usage / Help ---"
    run_test "help: -h flag shows usage" test_help_short_flag
    run_test "help: --help flag shows usage" test_help_long_flag
    run_test "help: exit code is 0" test_help_exit_code
    run_test "help: no unlock/lock subcommands" test_help_no_unlock_lock

    echo ""
    echo "--- Name Validation ---"
    run_test "validate: empty name rejected" test_validate_name_empty
    run_test "validate: name with space rejected" test_validate_name_with_space
    run_test "validate: name with slash rejected" test_validate_name_with_slash
    run_test "validate: name with leading hyphen rejected" test_validate_name_with_leading_hyphen
    run_test "validate: name with special chars rejected" test_validate_name_with_special_chars

    echo ""
    echo "--- List ---"
    run_test "list: no sandboxes dir" test_list_no_sandboxes_dir
    run_test "list: empty sandboxes dir" test_list_empty_sandboxes_dir
    run_test "list: shows header" test_list_shows_header
    run_test "list: shows sandbox name" test_list_shows_sandbox_name
    run_test "list: shows projects" test_list_shows_projects
    run_test "list: only shows openshell type" test_list_only_openshell_type
    run_test "list: tmux active" test_list_tmux_active
    run_test "list: tmux none" test_list_tmux_none
    run_test "list: sandbox absent" test_list_sandbox_absent
    run_test "list: multiple sandboxes" test_list_multiple_sandboxes

    echo ""
    echo "--- Create ---"
    run_test "create: basic sandbox" test_create_basic
    run_test "create: type file set to openshell" test_create_type_file
    run_test "create: projects file content" test_create_projects_file_content
    run_test "create: no code on host" test_create_no_code_on_host
    run_test "create: multiple projects" test_create_multiple_projects
    run_test "create: existing sandbox resumes" test_create_existing_sandbox_resumes
    run_test "create: rejects existing sandbox of wrong type" test_create_rejects_wrong_type
    run_test "create: rejects sandbox with no type file (defaults claude)" test_create_rejects_no_type_file
    run_test "create: no git projects fails" test_create_no_git_projects
    run_test "create: skips non-git directories" test_create_skips_non_git_dirs
    run_test "create: no selection exits cleanly" test_create_no_selection_exits_cleanly
    run_test "create: openshell sandbox create called" test_create_openshell_sandbox_created
    run_test "create: from flag uses sandbox image" test_create_openshell_from_flag
    run_test "create: policy flag" test_create_openshell_policy_flag
    run_test "create: no-tty flag" test_create_openshell_no_tty
    run_test "create: sleep infinity" test_create_openshell_sleep_infinity
    run_test "create: uploads project" test_create_uploads_project
    run_test "create: uploads claude files" test_create_uploads_claude_files
    run_test "create: works without claude files" test_create_no_claude_files_still_works
    run_test "create: cleanup on create fail" test_create_cleanup_on_create_fail
    run_test "create: cleanup on all uploads fail" test_create_cleanup_on_all_uploads_fail
    run_test "create: tmux session created" test_create_tmux_session
    run_test "create: tmux session cwd is HOME" test_create_tmux_session_cwd_home
    run_test "create: tmux window renamed to sandbox" test_create_tmux_window_renamed
    run_test "create: tmux 3 panes (2 splits)" test_create_tmux_3_panes
    run_test "create: pane 1 runs openshell connect" test_create_tmux_pane1_openshell
    run_test "create: pane 2 runs claude" test_create_tmux_pane2_claude
    run_test "create: pane 3 runs openshell connect" test_create_tmux_pane3_openshell
    run_test "create: focus on claude pane" test_create_tmux_focus_claude_pane
    run_test "create: attach session outside tmux" test_create_tmux_attach_outside_tmux
    run_test "create: switch client inside tmux" test_create_tmux_switch_inside_tmux
    run_test "create: output summary" test_create_output_summary
    run_test "create: primary project is first selected" test_create_primary_project_is_first

    echo ""
    echo "--- Claude Config ---"
    run_test "create: uploads .claude.json" test_create_uploads_claude_json
    run_test "create: uploads claude settings dir" test_create_uploads_claude_settings
    run_test "create: works without .claude.json" test_create_no_claude_json_still_works
    run_test "create: works without .claude dir" test_create_no_claude_dir_still_works
    run_test "resume: skips .claude.json" test_resume_skips_claude_json
    run_test "resume: uploads claude settings dir" test_resume_uploads_claude_settings

    echo ""
    echo "--- Resume ---"
    run_test "resume: switches to existing tmux session" test_resume_switches_to_existing_session
    run_test "resume: checks openshell sandbox exists" test_resume_checks_openshell_sandbox
    run_test "resume: sandbox absent dies" test_resume_sandbox_absent_dies
    run_test "resume: creates tmux session" test_resume_creates_tmux_session
    run_test "resume: creates 3 panes" test_resume_creates_3_panes
    run_test "resume: pane 2 runs claude --continue" test_resume_pane2_runs_claude_continue
    run_test "resume: no projects dies" test_resume_no_projects_dies
    run_test "resume: output summary" test_resume_output_summary

    echo ""
    echo "--- Add ---"
    run_test "add: no name shows usage" test_add_no_name
    run_test "add: nonexistent sandbox fails" test_add_nonexistent_sandbox
    run_test "add: wrong sandbox type rejected" test_add_wrong_type
    run_test "add: sandbox absent fails" test_add_sandbox_absent
    run_test "add: filters out existing projects" test_add_filters_existing_projects
    run_test "add: no available projects fails" test_add_no_available_projects
    run_test "add: no selection exits cleanly" test_add_no_selection_exits_cleanly
    run_test "add: uploads project to sandbox" test_add_uploads_project
    run_test "add: uploads .git directory" test_add_uploads_git_dir
    run_test "add: uploads claude files" test_add_uploads_claude_files
    run_test "add: updates projects metadata file" test_add_updates_projects_file
    run_test "add: output summary" test_add_output_summary
    run_test "add: multiple projects" test_add_multiple_projects
    run_test "add: upload fail prevents metadata change" test_add_upload_fail_no_metadata_change
    run_test "add: help shows add subcommand" test_add_help_shows_add

    echo ""
    echo "--- Pull ---"
    run_test "pull: no name shows usage" test_pull_no_name
    run_test "pull: nonexistent sandbox fails" test_pull_nonexistent_sandbox
    run_test "pull: checks openshell exists" test_pull_checks_openshell_exists
    run_test "pull: downloads from sandbox" test_pull_downloads_from_sandbox
    run_test "pull: no new commits" test_pull_no_new_commits
    run_test "pull: detects new commits" test_pull_detects_new_commits
    run_test "pull: cherry-pick applies commit" test_pull_cherry_pick
    run_test "pull: skip leaves host unchanged" test_pull_skip
    run_test "pull: no projects in sandbox" test_pull_no_projects_in_sandbox
    run_test "pull: sandbox not found fails" test_pull_sandbox_not_found
    run_test "pull: cleans up remotes after pull" test_pull_cleans_up_remotes

    echo ""
    echo "--- Delete ---"
    run_test "delete: no name shows usage" test_delete_no_name
    run_test "delete: nonexistent sandbox fails" test_delete_nonexistent
    run_test "delete: deletes sandbox" test_delete_sandbox
    run_test "delete: kills tmux session" test_delete_kills_tmux_session
    run_test "delete: openshell sandbox deleted" test_delete_openshell_sandbox_deleted
    run_test "delete: removes git remote from host" test_delete_removes_git_remote
    run_test "delete: removes sandbox directory" test_delete_removes_sandbox_dir

    echo ""
    echo "--- Dispatch ---"
    run_test "dispatch: no args goes to create" test_dispatch_no_args_creates
    run_test "dispatch: unknown arg goes to create" test_dispatch_unknown_arg_creates

    echo ""
    echo "--- Naming ---"
    run_test "naming: tmux session name format" test_tmux_session_name_format

    echo ""
    echo "--- Edge Cases ---"
    run_test "edge: name with hyphens" test_name_with_hyphens
    run_test "edge: name with underscores rejected" test_name_with_underscores_rejected
    run_test "edge: name with dots rejected" test_name_with_dots_rejected
    run_test "edge: name with only digits" test_name_with_only_digits

    echo ""
    echo "========================================"
    echo "Results: $TESTS_PASSED passed, $TESTS_FAILED failed, $TESTS_TOTAL total"
    echo "========================================"

    if [[ "$TESTS_FAILED" -gt 0 ]]; then
        exit 1
    fi
}

main "$@"
