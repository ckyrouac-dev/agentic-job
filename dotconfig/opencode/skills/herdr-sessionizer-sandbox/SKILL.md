---
name: herdr-sessionizer-sandbox
description: Diagnose, change, or fix Herdr Sessionizer sandbox lifecycle and workflow safely
---

# Herdr Sessionizer Sandbox

Invoke this skill before diagnosing, changing, or fixing the Herdr Sessionizer sandbox workflow.

## Architecture

- The authoritative Rust plugin source is `~/projects/herdr-sessionizer`.
- `src/lifecycle.rs` owns session lifecycle; `src/main.rs` routes commands; `src/ui.rs` and `src/projects.rs` handle UI and project selection; `src/model.rs` builds durable sandbox rows/actions; `src/herdr.rs` integrates Herdr and panes; `src/sandbox.rs` resolves the sandbox script. `herdr-plugin.toml` configures the plugin.
- The lifecycle guide in the Sessionizer repository's `README.md` is canonical. Read it before lifecycle operations; do not infer behavior from this skill alone.
- The dotfiles sandbox launcher and image live at `bin/ai-sandbox.sh`, `sandbox/Dockerfile`, and `sandbox/README.md` within the active dotfiles checkout. Related Herdr integration/configuration includes `dotlocal/herdr/plugins/toggle-panes/herdr-plugin.toml`, `dotconfig/opencode/plugins/herdr-agent-state.js`, `dotconfig/opencode/herdr-tui-session.js`, and `bin/opencode-herdr`.
- Launcher resolution is part of the runtime contract: `AI_SANDBOX_BIN_PATH` overrides all defaults; otherwise a session with a checkout of the canonical `~/projects/dotfiles` source uses that session's recorded dotfiles checkout; otherwise Sessionizer falls back to `~/dotfiles/bin/ai-sandbox.sh`. Inspect `src/sandbox.rs` and the active session journal to identify the actual launcher before editing.
- Tests: `tests/ai-sandbox-test.sh`, `tests/worktree-sessionizer-guard-test.sh`, plus inline Rust tests in the plugin.
- `bin/worktree` is legacy and separate; do not conflate it with Sessionizer's lifecycle.

## Safe workflow

1. Read the canonical Sessionizer README and inspect the relevant plugin, launcher, config, and tests before acting.
2. Identify the actual active session, selected project, worktree, container, and resolved launcher. Source checkout and runtime checkout may differ: linked checkouts can be on another branch or contain different code. Inspect the actual linked checkouts, branch, and status before editing; never assume `~/projects/herdr-sessionizer` or `~/projects/dotfiles` is the checkout currently in use or fix a stale worktree by accident. If you cannot establish which checkout and launcher are active, stop and ask rather than guessing.
3. Establish ownership before any mutation. Match the exact session/worktree path and container identity (including its full name/ID and labels or other Sessionizer ownership metadata) against the active session and project. Similar names or a matching project alone are not proof. If ownership is ambiguous, stop and ask.
4. Preserve the session/worktree/container ownership relationships. Follow the README's backup, cleanup, and resume procedures; verify a backup exists before cleanup and confirm a resumed session points to the intended worktree/container. Backups may contain source, credentials, or other sensitive data: keep them private and do not print, upload, or expose their contents.
5. Never purge sessions, worktrees, containers, or backups without explicit user confirmation for the exact target. Prefer the narrowest reversible operation and explain what it will affect before proceeding.
6. Run focused tests from the exact checkout you changed, after verifying its path, branch, and status. Run `bash tests/ai-sandbox-test.sh` and `bash tests/worktree-sessionizer-guard-test.sh` from the active dotfiles checkout; run `cargo test` and `cargo build` from the plugin checkout whose code is changed. Do not count tests from another checkout as verification; if the checkout used at runtime is unclear or differs from the change, explain the mismatch and ask before proceeding.

## Verification

Confirm changes affect the intended checkout and ownership target, review the diff, and report tests run, skipped checks, and any cleanup/resume action taken.
