---
name: backport
description: Backport upstream commits to CentOS Stream or RHEL dist-git packages
---

# /backport Command

Runs the `backport` skill to automate backporting upstream commits into CentOS Stream or RHEL dist-git RPM packages.

**When to run:** Invoke this when you need to port an upstream fix (from a GitHub PR, commit SHA, or branch) into a dist-git package, including patch generation, spec updates, JIRA ticket creation, and committing.

**What it handles:**
- Patch generation via `git format-patch`
- Spec file updates with `PatchN:` lines
- Verification with `centpkg prep` / `rhpkg prep`
- JIRA ticket creation or reuse (RHEL project)
- Severity, fix version, component, and assignee fields
- Branching and committing with proper message format
- Never pushes automatically

---

## Usage

```
/backport
```

Then provide the upstream PR URL or commit SHA and the target dist-git package. The agent will guide you through each step, asking for any missing information (component, assignee, fix version, target branch).

---

## Common Use Cases

### Backport from a GitHub PR
```
/backport
Backport https://github.com/ostreedev/ostree/pull/3587 to centos-stream ostree
```

### Backport a specific commit
```
/backport
Backport commit 8503373f from ostree to the c10s branch
```

### Backport to RHEL
```
/backport
Backport https://github.com/coreos/rpm-ostree/pull/1234 to rhel rpm-ostree on rhel-10.0.0
```

---

## Information Gathered

The skill will ask for any of these if not provided:

| Input | Example |
|-------|---------|
| Source commit or PR | `https://github.com/ostreedev/ostree/pull/3587` |
| Upstream local repo | `~/development/github/ostreedev/ostree` |
| Target dist-git repo | `~/development/gitlab/redhat/centos-stream/rpms/ostree` |
| Target branch | `c10s` |
| JIRA component | `ostree` |
| JIRA assignee | `rhn-support-jmarrero` |
| Fix version | `rhel-10.3` |

---

## Prerequisites

- MCP Atlassian tools configured (run `/jira-setup` first)
- `uv` installed for MCP server (`sudo dnf install uv`)
- `centpkg` or `rhpkg` available for prep verification
- Local clone of the upstream repo

---

**Note:** This skill never pushes to remote. After the commit is made, you push manually with `centpkg push` or `rhpkg push`.
