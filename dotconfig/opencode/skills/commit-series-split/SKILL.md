---
name: commit-series-split
description: Refactor a large or tangled branch into small reviewable commits — preserves the final tree while grouping code, tests, and documentation by dependency
---

# Commit Series Split

Use this skill when a branch has oversized commits, fix-on-fix history, or a large implementation that is difficult to review. The goal is a concise, dependency-ordered commit series with the same final tree unless the user explicitly approves behavior changes.

## Workflow

1. **Inspect and protect the current state.** Check the branch, base, status, commit list, changed files, repository guidelines, and build/test gates. Require a clean worktree, including untracked files, before rewriting history. If it is dirty, do not stash, reset, or stage changes implicitly; ask the user or preserve and verify those changes separately. In the existing checkout, create a backup branch and, when useful, a tag at the original tip. Do not create a separate worktree unless the user explicitly requests one.

2. **Choose replay or reconstruction.** If existing commits are already small and logically ordered, use an interactive rebase to combine only related commits. If history is mostly incremental fixes, reconstruct a new branch from the merge base using the final implementation as source; do not replay every exploratory commit.

3. **Map dependencies before splitting.** Use the repository’s code exploration tools to identify public APIs, callers, test helpers, generated files, and cross-file dependencies. Order commits from foundations to consumers: libraries, integration/wiring, tests, then docs. Keep tests with the behavior they validate.

4. **Make each intermediate commit buildable.** Split by cohesive symbols and behavior, not arbitrary line counts. Add imports with their first use. Avoid placeholder or fake behavior. If a private helper is temporarily unused while layering code, use the narrowest temporary lint allowance and remove it in the wiring commit. Never leave broad lint suppressions in the final tree.

5. **Keep commits reviewable.** Aim for a few hundred changed lines per commit. If a cohesive unit is larger, split it further by helper/test boundary; document why any larger commit cannot be split safely. Use the repository’s commit style and explain why in each body. Add `Assisted-by: AI` for substantial assistance or `Generated-by: AI` when the change is effectively generated. Do not add a `Signed-off-by` automatically. Where repository policy requires it, include the human’s review level and test provenance in the PR description.

6. **Verify after each layer.** Review the staged diff and run formatting, focused unit tests, and the repository’s strict validation command. Run feature-gated and generated-document checks where relevant. Lint TMT/metadata and shell syntax, but do not run destructive or VM tests without the needed safe environment and authorization.

7. **Verify the final result.** Require a clean worktree, inspect the full commit list and per-commit stats, and run the full relevant test/build gates. If exact preservation is required, compare the final tree ID with the protected original tip and require an empty tree diff. If an intentional behavior change was approved, list it explicitly instead of claiming exact identity.

8. **Review and hand back safely.** Have an independent reviewer inspect each major layer and the final series shape. Preserve the original branch as a backup, do not force-push or open a PR unless requested, and report the new branch, backup ref, commits, checks, skipped integration tests, and any remaining risks.

## Common pitfalls

- Test-only callers do not satisfy production `dead_code` checks when clippy runs without `--all-targets`.
- `#[cfg(test)]` imports must be added with the tests that use them; unused imports can fail strict validation.
- Tests may silently skip filesystem features such as xattrs or SELinux; inspect skip output and use the expected filesystem/runtime.
- Splitting all tests into a later commit leaves behavioral commits untested and weakens `git bisect`.
- Reformatting or retyping while extracting code can introduce unrelated changes. Prefer exact source slices and inspect each diff.
- Do not hide an actual correctness issue inside a history-only refactor. Record it, then fix it in a separate, reviewed commit if authorized.
