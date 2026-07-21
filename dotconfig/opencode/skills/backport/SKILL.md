---
name: backport
description: Backport upstream commits to CentOS Stream or RHEL dist-git packages — handles patch generation, spec updates, JIRA ticket creation, branching, and committing
---

# Backport Skill

**Purpose:** Automate the process of backporting upstream commits (from GitHub PRs or commit SHAs) into CentOS Stream or RHEL dist-git RPM packages, including JIRA ticket creation and spec file updates.

**When to Use:** Invoke this skill when the user asks to backport a commit, cherry-pick a patch, or port an upstream fix to a dist-git package.

---

## Workflow

### Step 1: Gather Information

Collect the following from the user (ask if not provided):

1. **Source commit or PR** — a GitHub PR URL, commit SHA, or branch name
2. **Upstream local repo path** — where the upstream source is cloned locally
3. **Target dist-git repo path** — the CentOS Stream or RHEL dist-git package directory
4. **Target branch** — which dist-git branch to base on (e.g., `c10s`, `c9s`, `rhel-10.0.0`)
5. **JIRA component** — the component name in the RHEL project (e.g., `ostree`, `rpm-ostree`, `podman`). Infer from the package name if obvious, otherwise ask.
6. **JIRA assignee** — the assignee's user identifier (e.g., `rhn-support-jmarrero`). Use `currentUser()` to search for existing tickets. Ask the user if not provided.
7. **Fix version** — the target RHEL release (e.g., `rhel-10.3`). Ask the user if not obvious from the target branch.

If the user provides a GitHub PR URL, use `webfetch` to fetch the PR page and identify the commit SHA(s) to backport.

### Step 2: Fetch and Examine the Upstream Commit

1. Navigate to the user's local upstream repo
2. Fetch the latest if needed: `git fetch origin`
3. Examine the commit:
   ```bash
   git show <commit-sha> --stat
   git log --oneline <commit-sha> -1
   ```
4. Generate the full patch to review the changes:
   ```bash
   git format-patch -1 <commit-sha> --stdout
   ```
5. Identify which files are modified and confirm scope with the user if the change is large

### Step 3: Check Patch Applicability

Before generating the patch, verify it will apply cleanly to the target version:

1. Read the dist-git spec file and find the `Version:` field (e.g., `Version: 2026.1`)
2. Identify the corresponding upstream tag (e.g., `v2026.1` for version `2026.1`)
3. Compare the modified files between the upstream tag and the commit's parent:
   ```bash
   git diff v<version> <commit-sha>^ -- <modified-files>
   ```
4. If the diff output is **empty**, the patch applies cleanly — no rebasing needed
5. If the diff output is **not empty**, the patch may need manual adjustment — warn the user and show the conflicting changes

### Step 4: Generate the Patch

Generate a `git format-patch` from the upstream repo and place it directly in the dist-git directory:

```bash
git format-patch -1 <commit-sha> --stdout > /path/to/dist-git/0001-short-description.patch
```

**Patch naming convention:** Use the default `git format-patch` output name, e.g.:
`0001-sysroot-Merge-bootconfig-extra-from-previously-stage.patch`

### Step 5: Update the Spec File

1. Read the current spec file (e.g., `ostree.spec`)
2. Find the `Source0:` line (or the last existing `Patch` line if patches already exist)
3. Add a `PatchN:` line immediately after:
   ```
   Patch0: 0001-descriptive-name.patch
   ```
   Use the next available patch number if patches already exist (e.g., `Patch1:`, `Patch2:`, etc.)
4. Verify the `%prep` section uses `%autosetup -Sgit` — this auto-applies all `PatchN:` entries via git-am. If the spec uses a different setup macro, add the appropriate `%patch` macro call instead.

### Step 6: Verify with centpkg/rhpkg prep

Run the appropriate prep command to confirm the patch applies cleanly:

- **CentOS Stream:** `centpkg prep`
- **RHEL:** `rhpkg prep`

This downloads the source tarball from the lookaside cache (if not already cached locally), extracts it, initializes a git repo, and applies all patches. The output must show:

```
Applied patch <filename>.patch cleanly.
```

If the patch fails to apply:
1. Read the reject output to understand what conflicted
2. Adjust the patch manually or rebase against the target version
3. Re-run `centpkg prep` / `rhpkg prep` until it passes

### Step 7: Create or Reuse JIRA Ticket

Before creating a new ticket, search for an existing one that covers the same issue:

```
JQL: project = RHEL AND component = <component> AND assignee = currentUser() ORDER BY updated DESC
```

Replace `<component>` with the component gathered in Step 1 (e.g., `ostree`).

If a matching ticket exists, ask the user whether to reuse it or create a new one.

#### Creating a New Ticket

Use `jira_create_issue` with these fields:

| Field | Value | Notes |
|-------|-------|-------|
| **project_key** | `RHEL` | Always RHEL for backport bugs |
| **issue_type** | `Bug` | |
| **summary** | Short description of the backport | e.g., "ostree is not merging kargs correctly when source key is added" |
| **description** | Narrative paragraph explaining what is being backported and why, referencing the upstream PR/commit URL | Follow jira-policy skill formatting rules |
| **components** | `<component>` | From Step 1 (e.g., `ostree`, `rpm-ostree`, `podman`) |
| **assignee** | `<assignee>` | From Step 1 (e.g., `rhn-support-jmarrero`). Ask the user if not provided. |

**additional_fields (JSON string):**
```json
{"labels": []}
```

Labels are empty by default per team policy (see jira-policy skill).

**Note:** If you don't know the correct component name, use `jira_get_project_components` with `project_key: RHEL` to list available components, or infer from the dist-git package name.

#### Setting Fix Version

Use `jira_update_issue` to set the Fix Version to the target release gathered in Step 1. If the user did not specify one, ask them now — do not guess.

To find the correct version ID, use `jira_get_project_versions` with `project_key: RHEL` and search for the target release name. Use the version ID (not the name) in the update.

#### Setting Severity

Use `jira_search_fields` with keyword `Severity` to find the field ID, then `jira_get_field_options` to get valid values. Use `jira_update_issue` to set it.

For standard backports, "Moderate" is the typical value. "Normal" is NOT valid.

#### Transitioning to In Progress

Use `jira_get_transitions` to find the available transitions for the issue, then `jira_transition_issue` to move it to In Progress.

**Important:** The transition to In Progress may require the Severity field to be set first. Always set severity before transitioning.

#### Record the Ticket Number

Save the ticket key (e.g., `RHEL-174914`) for use in the commit message.

### Step 8: Create Branch and Commit

#### Branching

1. Fetch the latest from origin:
   ```bash
   git fetch origin
   ```

2. Create a new branch based on the target branch, named `backport-<ticket-number>`:
   ```bash
   git checkout -b backport-<ticket-number> origin/<target-branch>
   ```
   Example:
   ```bash
   git checkout -b backport-174914 origin/c10s
   ```

3. If the commit was already made on a different branch, cherry-pick it:
   ```bash
   git cherry-pick <commit-sha>
   ```

   If committing fresh (no prior commit), stage and commit directly (see below).

#### Committing

Stage the patch file and spec file, then commit:

```bash
git add <patch-file> <package>.spec
git commit -m "Backport https://github.com/<org>/<repo>/pull/<PR-number>" -m "Resolves: RHEL-XXXXXX"
```

**Commit message format:**
- First `-m`: `Backport <full URL to upstream PR>`
- Second `-m`: `Resolves: <JIRA-ticket-key>`

**Example:**
```bash
git commit \
  -m "Backport https://github.com/ostreedev/ostree/pull/3587" \
  -m "Resolves: RHEL-174914"
```

#### Verify the Final State

```bash
git log --oneline -3
```

Expected output:
```
b121ede Backport https://github.com/ostreedev/ostree/pull/3587
adb53bd Release 2026.1
d2cc9cc Release 2025.7
```

### Step 9: Inform User to Push

**CRITICAL: NEVER push automatically.** Always leave pushing to the user.

Print the following:
```
Changes committed locally on branch backport-<ticket-number>.
When ready, push with:
  centpkg push    (for CentOS Stream)
  rhpkg push      (for RHEL)
```

---

## Summary Checklist

After completing the backport, provide a summary covering each item:

- [ ] Upstream commit identified and reviewed
- [ ] Patch generated via `git format-patch`
- [ ] Spec file updated with `PatchN:` line
- [ ] `centpkg prep` / `rhpkg prep` confirms clean apply
- [ ] JIRA ticket created (or existing ticket reused) in RHEL project
- [ ] Component set (e.g., `ostree`, `rpm-ostree`)
- [ ] Assignee set (e.g., `rhn-support-jmarrero`)
- [ ] Severity set (e.g., `Moderate`)
- [ ] Fix Version set (looked up dynamically via `jira_get_project_versions`)
- [ ] Ticket transitioned to In Progress (via `jira_get_transitions` + `jira_transition_issue`)
- [ ] New branch created as `backport-<ticket-number>` from `origin/<target-branch>`
- [ ] Changes committed with backport PR link and `Resolves:` line
- [ ] User informed to push manually

---

## JIRA Field Reference

All field IDs, version IDs, and transition IDs should be looked up dynamically. Do not hardcode them.

- **Field IDs:** Use `jira_search_fields` with a keyword (e.g., `Severity`, `Fix Version`) to find the correct field ID.
- **Field options:** Use `jira_get_field_options` with the field ID to get valid dropdown values.
- **Transitions:** Use `jira_get_transitions` with the issue key to get available transitions.
- **Version IDs:** Use `jira_get_project_versions` with `project_key: RHEL` to look up version IDs.
- **Components:** Use `jira_get_project_components` with `project_key: RHEL` to look up component names.

---

## Error Handling

### Patch does not apply cleanly
- Check if there are intermediate commits between the release tag and the patch parent that modify the same file
- Run `git diff v<version> <commit-sha>^ -- <file>` in the upstream repo to see what changed
- The patch may need to be rebased or manually adjusted
- Re-run `centpkg prep` / `rhpkg prep` after every adjustment

### JIRA severity value rejected
- "Normal" is NOT a valid value — use "Moderate" instead
- Always use exact case-sensitive values: `Low`, `Moderate`, `Important`, `Critical`, `Urgent`
- If the update fails with "Specify a valid value for Severity", use `jira_search_fields` to find the Severity field ID, then `jira_get_field_options` to re-check valid options

### JIRA transition fails with "Severity required"
- The Severity field must be set BEFORE transitioning to In Progress
- Set severity first via `jira_update_issue`, then call `jira_transition_issue`

### JIRA MCP tools not available
- Ensure `mcp-atlassian` is configured in the OpenCode config (see `jira-setup` skill)
- Verify with `opencode mcp list` that the server shows as connected
- Requires `uv` to be installed (`sudo dnf install uv` on Fedora, or `curl -LsSf https://astral.sh/uv/install.sh | sh`)
- If tools are still unavailable after config changes, restart OpenCode

### Source tarball not in lookaside cache
- `centpkg prep` / `rhpkg prep` will download it automatically from the lookaside cache
- If the download fails, run `centpkg sources` or `rhpkg sources` manually
- If the tarball is not yet uploaded, the user may need to upload it first with `centpkg upload` / `rhpkg upload`

---

## References

- CentOS Stream dist-git: https://gitlab.com/redhat/centos-stream/rpms/
- RHEL dist-git: https://gitlab.com/redhat/rhel/rpms/
- JIRA policy: See `jira-policy` skill for comment formatting and ticket standards
- JIRA setup: See `jira-setup` skill for MCP tool configuration
- MCP Atlassian: https://github.com/sooperset/mcp-atlassian (installed via `uvx mcp-atlassian`)
