---
name: commit-series-split
description: Refactor a large or tangled branch into small reviewable commits — preserves the final tree while grouping code, tests, and documentation by dependency
---

# Commit Series Split

Use this skill when a branch has oversized commits, fix-on-fix history, or a large implementation that is difficult to review. The goal is a concise, dependency-ordered commit series with the same final tree unless the user explicitly approves behavior changes.

## Workflow

1. **Inspect and protect the current state.** Check the branch, base, status, commit list, changed files, repository guidelines, and build/test gates. Require a clean worktree, including untracked files, before rewriting history. If it is dirty, do not stash, reset, or stage changes implicitly; ask the user or preserve and verify those changes separately. In the existing checkout, create a backup branch and, when useful, a tag at the original tip. Do not create a separate worktree unless the user explicitly requests one.

2. **Establish the correct base before choosing replay or reconstruction.** Identify the intended base and inspect ancestry, the merge base, and the feature-only diff from that base. Upstream may have advanced since the branch was created, so do not assume the branch's parent or a familiar branch name is the right base. Protect the current tip with a backup ref before any rewrite. If fixup-heavy history is tangled or based on the wrong point, reconstruct the series from the correct base using the protected final implementation as source rather than replaying every exploratory commit. Do not compare unrelated whole trees after the base has advanced; compare feature changes relative to their respective bases.

3. **Map dependencies and choose coherent behavior chunks.** Use the repository’s code exploration tools to identify public APIs, callers, test helpers, generated files, and cross-file dependencies. Organize commits around understandable, human-reviewable behavior or capabilities, ordered from foundations to consumers. Keep tests with the behavior they validate; separate a test only when it has a clear independent purpose. Fold mechanical reorders and adjacent helper or test commits into the topic they support instead of making them standalone commits.

4. **Make each intermediate commit buildable.** Split by cohesive symbols and behavior, not arbitrary line counts. Add imports with their first use. Avoid placeholder or fake behavior. If a private helper is temporarily unused while layering code, use the narrowest temporary lint allowance and remove it in the wiring commit. Never leave broad lint suppressions in the final tree.

5. **Keep the series digestible, not artificially small.** Optimize for coherent, human-reviewable behavior chunks—not minimum line counts or maximum commit count. A practical target range can help planning (roughly 35–50 commits may fit a large change), but it is only a heuristic, not a quota or universal rule. Do not split a cohesive behavior merely to hit a line-count or commit-count target; if a topic is large, split it only along meaningful behavior or dependency boundaries. Use the repository’s commit style and explain why in each body. Add `Assisted-by: AI` for substantial assistance or `Generated-by: AI` when the change is effectively generated. Do not add a `Signed-off-by` automatically. Where repository policy requires it, include the human’s review level and test provenance in the PR description.

6. **Verify after each layer.** Review the staged diff and run formatting, focused unit tests, and the repository’s strict validation command. Run feature-gated and generated-document checks where relevant. Lint TMT/metadata and shell syntax, but do not run destructive or VM tests without the needed safe environment and authorization.

7. **Verify the final result against the pinned source.** Require a clean worktree, inspect the full commit list and per-commit stats, and run the full relevant test/build gates. Prove that the feature delta and final implementation are preserved relative to the protected source tip: when the base is unchanged, compare final tree IDs and require an empty tree diff; when the intended base advanced, compare the feature-only changes relative to each correct base and verify the reconstructed final result against the pinned source implementation, accounting only for changes introduced by the base. Do not use a whole-tree comparison across unrelated base revisions as proof of loss or preservation. If an intentional behavior change was approved, list it explicitly instead of claiming exact identity.

8. **Review and hand back safely.** Have an independent reviewer inspect each major layer and the final series shape. Preserve the original branch as a backup, do not force-push or open a PR unless requested, and report the new branch, backup ref, commits, checks, skipped integration tests, and any remaining risks.

## Common pitfalls

- Test-only callers do not satisfy production `dead_code` checks when clippy runs without `--all-targets`.
- `#[cfg(test)]` imports must be added with the tests that use them; unused imports can fail strict validation.
- Tests may silently skip filesystem features such as xattrs or SELinux; inspect skip output and use the expected filesystem/runtime.
- Splitting all tests into a later commit leaves behavioral commits untested and weakens `git bisect`.
- Reformatting or retyping while extracting code can introduce unrelated changes. Prefer exact source slices and inspect each diff.
- Do not hide an actual correctness issue inside a history-only refactor. Record it, then fix it in a separate, reviewed commit if authorized.
