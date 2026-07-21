---
name: rebase
description: Rebase upstream releases into CentOS Stream or RHEL dist-git packages — full end-to-end workflow including JIRA, packaging, builds, QA, and Errata
---

# Rebase Skill

**Purpose:** Automate the end-to-end process of rebasing an upstream release (new tarball) into a CentOS Stream or RHEL dist-git RPM package, including JIRA ticket management, dist-git packaging, scratch/production builds, QA coordination, and Errata advisory creation.

**When to Use:** Invoke this skill when the user asks to rebase a package to a new upstream version, update a package to the latest release, or perform a full release workflow for a dist-git package.

**Distinction from backport:** A backport cherry-picks a single fix on top of the existing version. A rebase replaces the upstream tarball with a new release version.

---

## Tools Involved

| Tool | Integration | Status |
|------|------------|--------|
| **JIRA** | MCP Atlassian (`uvx mcp-atlassian`) | Ready -- create/update/transition tickets via MCP tools |
| **GitLab** (gitlab.com) | `glab` CLI | Manual -- use `glab` CLI for forks and MRs |
| **ErrataTool** | Manual (browser) | No MCP/API wrapper exists yet. Document as browser steps with links and field values. Future: build MCP wrapper around ErrataTool REST API |
| **Koji / Brew** | CLI (`centpkg build`, `rhpkg build`) | Use dist-git CLI tooling directly |
| **Kerberos** | CLI (`kinit`) | Authentication prerequisite |

---

## Workflow

### Phase 1: Gather Information

Collect the following from the user (ask if not provided):

1. **Package name** — e.g., `ostree`, `rpm-ostree`
2. **Upstream release version** — e.g., `2026.2`
3. **Upstream release URL** — link to the GitHub release page
4. **Target stream** — `c10s`, `c9s`, or a RHEL branch
5. **Target RHEL version** — e.g., `rhel-10.3` (for Fix Version and Target Version)
6. **JIRA component** — e.g., `ostree`, `rpm-ostree`
7. **JIRA assignee** — user identifier for the assignee
8. **Upstream repo URL** — e.g., `https://github.com/ostreedev/ostree`

### Phase 2: Prerequisites Check

Remind the user to verify these prerequisites:

```
- [ ] Connected to VPN
- [ ] Kerberos ticket: kinit "${RH_USERNAME}@IPA.REDHAT.COM"
- [ ] Logged into gitlab.com: https://red.ht/GitLabSSO
- [ ] centpkg / rhpkg installed
- [ ] rhel-packager installed
- [ ] rpmdev-bumpspec and spectool available
```

### Phase 3: Create JIRA Ticket

#### 3a. Create the Story

Use `jira_create_issue` with:

| Field | Value | Notes |
|-------|-------|-------|
| **project_key** | `RHEL` | |
| **issue_type** | `Story` | Rebases are Stories, not Bugs |
| **summary** | `Update <package> to latest upstream version <version>` | e.g., "Update ostree to latest upstream version 2026.2" |
| **description** | Narrative paragraph: what is being rebased, link to upstream release | |
| **components** | `<component>` | From Phase 1 |
| **assignee** | `<assignee>` | From Phase 1 |
| **additional_fields** | `{"labels": []}` | Empty per policy |

#### 3b. Set Required Fields

After creation, use `jira_update_issue` to set these fields. **Wait 1-2 minutes after creation** for bots to modify the ticket before setting additional fields.

Use `jira_search_fields` to look up field IDs dynamically. The fields to set are:

- **Fix Version** — Target release (e.g., `rhel-10.3`). Look up version ID via `jira_get_project_versions`.
- **Target Version** — Same as Fix Version.
- **Docs Impact** — Set to `yes`.
- **Release Note Type** — Set to `Rebase`.
- **Release Note Text** — `New release, see <upstream release URL>.`
- **Dev Target End** — Target date (YYYY-MM-DD).
- **CDW devel_ack** — Check/set as appropriate.

#### 3c. Transition to Planning, then In Progress

Use `jira_get_transitions` to find the available transitions, then `jira_transition_issue`:

1. **First:** Transition to Planning
2. **Then:** Transition to In Progress

**Note:** Some transitions may require Severity to be set first. For Stories, set Priority if needed.

#### 3d. QA Coordination

The user must manually:
- In `#qe-coreos` Slack channel, ask for a `qa_ack` and a QA Contact
- QE must set Target end

Record the ticket key (e.g., `RHEL-174914`) for the commit message.

### Phase 4: Dist-git Packaging

#### 4a. Clone and Fork

```bash
# Clone the dist-git repo
git clone https://gitlab.com/redhat/centos-stream/rpms/<package>.git
cd <package>

# Create a GitLab fork (manual — do this in the browser)
# https://gitlab.com/redhat/centos-stream/rpms/<package>/-/forks/new

# Add your fork as a remote
GITLAB_USERNAME=<your-gitlab-username>
git remote add "fork-${GITLAB_USERNAME}" "git@gitlab.com:${GITLAB_USERNAME}/<package>.git"
git fetch --all
```

#### 4b. Update the Package

```bash
RELEASE_VER=<upstream-version>
RHJ=<JIRA-ticket-key>

# Create a rebase branch from target stream
git checkout -b "rebase-${RELEASE_VER}" origin/<target-stream>

# Bump the spec version
rpmdev-bumpspec -n "${RELEASE_VER}" <package>.spec

# Download the new source tarball
spectool -g -S <package>.spec

# Upload new sources to lookaside cache
centpkg --release <target-stream> new-sources $(spectool -S <package>.spec | sed 's:.*/::')`

# Further tweak packaging as required (remove old patches, adjust BuildRequires, etc.)
```

#### 4c. Commit

```bash
git commit -a \
  -m "spec: new upstream version ${RELEASE_VER}" \
  -m "resolves: #${RHJ}" \
  --no-edit
```

**Commit message format for rebases:**
- First `-m`: `spec: new upstream version <version>`
- Second `-m`: `resolves: #<JIRA-ticket-key>`

### Phase 5: Scratch Build

Run a scratch build to verify the package builds correctly **before** pushing to the main branch:

```bash
centpkg --release <target-stream> build --srpm --scratch --nowait
```

For RHEL:
```bash
rhpkg --release <rhel-branch> build --srpm --scratch --nowait
```

**If the scratch build fails** with an error about a missing branch (e.g., `rhel-10.<y>.0`):
- In both internal RHEL GitLab and internal RHEL dist-git, push the current main branch directly to the missing branch
- Retry the scratch build after a few minutes

Wait for the scratch build to succeed before proceeding.

### Phase 6: Push and Create Merge Request

```bash
# Push to your personal fork
git push -u "fork-${GITLAB_USERNAME}" "rebase-${RELEASE_VER}"
```

Create a Merge Request (MR) by following the link in the git push output, or via the GitLab UI. Note the scratch build URL in a comment on the MR.

**CRITICAL: NEVER push directly to the main dist-git branch.** Always go through the MR workflow.

### Phase 7: Production Build

After the MR is reviewed and merged:

```bash
# Pull the merged changes
git checkout <target-stream> && git pull

# Submit the production build
centpkg build --nowait
```

Note the build URL in a comment on the JIRA ticket and the MR.

**Monitor build status:**

Monitor the build at the CentOS Koji or Brew package page for your package. Check that all gating CI tests pass at https://dashboard.osci.redhat.com. If "Gating" is red, dig into the logs and waive benign failures.

### Phase 8: JIRA Post-Build Updates

Use `jira_update_issue` and `jira_get_issue` to update the ticket:

1. **Verify** the bot has set "Fixed In Version" correctly
2. **Set Preliminary Testing** to "Requested" (look up field ID via `jira_search_fields`)
3. **Save changes**
4. **Notify QE** in `#qe-coreos` Slack channel, requesting they test the build and set Preliminary Testing to "Pass"

### Phase 9: Errata Advisory (Manual)

**This phase requires manual browser interaction.** No MCP/API integration exists for ErrataTool yet.

Navigate to ErrataTool for the package at `https://errata.devel.redhat.com/package/show/<package>`.

Create or edit the advisory:

```
- [ ] Type: "Red Hat Enhancement Advisory"
- [ ] Bugs or Jira Issues Fixed: <JIRA ticket key>
- [ ] Problem Description: "New release, see <upstream release URL>."
- [ ] Click "Preview" then confirm on "Save Errata"
```

After the advisory is created, note the Errata link.

### Phase 10: Final JIRA Review

Use `jira_update_issue` to set:

1. **Errata Link**: Set to the advisory URL from ErrataTool (look up field ID via `jira_search_fields`)
2. **Transition to Integration** (look up transition via `jira_get_transitions`)

### Phase 11: Final Advisory Review

```
- [ ] Wait for all advisory tests to complete with success
- [ ] If any test is red, dig into logs and waive benign failures
- [ ] Click "Move to QE"
- [ ] Notify QE in #qe-coreos Slack channel requesting errata verification
```

---

## Summary Checklist

After completing the rebase, provide a summary covering each item:

- [ ] Prerequisites verified (VPN, Kerberos, GitLab login)
- [ ] JIRA Story created in RHEL project
- [ ] Component, Assignee, Fix Version, Target Version set
- [ ] Docs Impact set to `yes`
- [ ] Release Note Type set to `Rebase`, Release Note Text filled
- [ ] Dev Target End set
- [ ] devel_ack checked
- [ ] QA contacted in #qe-coreos for qa_ack and QA Contact
- [ ] Ticket transitioned through Planning -> In Progress
- [ ] Dist-git repo cloned and forked
- [ ] Spec bumped with `rpmdev-bumpspec`
- [ ] New source tarball downloaded and uploaded to lookaside
- [ ] Committed with `spec: new upstream version` message
- [ ] Scratch build succeeded
- [ ] Branch pushed to fork, MR created
- [ ] MR reviewed and merged
- [ ] Production build submitted and succeeded
- [ ] Gating CI tests passed
- [ ] Fixed In Version verified (bot-set)
- [ ] Preliminary Testing set to "Requested"
- [ ] QE notified in Slack
- [ ] Errata advisory created on ErrataTool
- [ ] Errata Link set on JIRA ticket
- [ ] Ticket transitioned to Integration
- [ ] Advisory moved to QE after tests pass
- [ ] QE notified for errata verification

---

## JIRA Field Reference

All field IDs, version IDs, and transition IDs should be looked up dynamically. Do not hardcode them.

- **Field IDs:** Use `jira_search_fields` with a keyword (e.g., `Severity`, `Docs Impact`) to find the correct field ID.
- **Field options:** Use `jira_get_field_options` with the field ID to get valid dropdown values.
- **Transitions:** Use `jira_get_transitions` with the issue key to get available transitions.
- **Version IDs:** Use `jira_get_project_versions` with `project_key: RHEL` to look up version IDs.
- **Components:** Use `jira_get_project_components` with `project_key: RHEL` to look up component names.

---

## GitLab Integration Notes

Use **`glab` CLI** — GitLab's official CLI tool for creating forks, pushing branches, and creating MRs.

```bash
# Install: dnf install glab
# Auth: glab auth login --hostname gitlab.com
```

### Future: ErrataTool Integration

ErrataTool has a REST API at `https://errata.devel.redhat.com/api/v1/`. A future MCP wrapper could automate advisory creation, linking, and status management. Until then, the Errata steps remain manual browser operations.

---

## Error Handling

### Scratch build fails
- Check the build logs for missing BuildRequires or spec errors
- If the error mentions a missing branch, push the main branch to the expected branch name in internal dist-git
- Retry after a few minutes

### JIRA field update fails
- Some fields may not be available for all issue types or projects
- Use `jira_search_fields` to verify field IDs
- Use `jira_get_issue` with `fields: *all` to see current field values on an existing ticket
- Some dropdown fields require exact case-sensitive values — check existing tickets for reference

### MR creation fails
- Ensure you have a fork of the dist-git repo on gitlab.com
- Ensure your SSH key is configured for gitlab.com
- Ensure your branch is pushed to your fork, not to the main repo

### Source tarball upload fails
- Ensure VPN is connected
- Ensure Kerberos ticket is valid (`klist` to check, `kinit` to renew)
- Try `centpkg sources` first to verify lookaside cache connectivity

---

## References

- CentOS Stream dist-git: https://gitlab.com/redhat/centos-stream/rpms/
- RHEL dist-git: https://gitlab.com/redhat/rhel/rpms/
- ErrataTool: https://errata.devel.redhat.com/
- OSCI Dashboard: https://dashboard.osci.redhat.com
- CentOS Koji: https://kojihub.stream.centos.org/koji/
- Brew: https://brewweb.engineering.redhat.com/brew/
- RHEL Development Guide: https://one.redhat.com/rhel-development-guide
- JIRA policy: See `jira-policy` skill for comment formatting and ticket standards
- JIRA setup: See `jira-setup` skill for MCP tool configuration
- GitLab CLI (glab): https://gitlab.com/gitlab-org/cli
