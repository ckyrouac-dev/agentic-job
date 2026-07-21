---
name: rebase
description: Rebase an upstream release into CentOS Stream or RHEL dist-git packages
---

# /rebase Command

Runs the `rebase` skill to perform a full end-to-end rebase of an upstream package release into CentOS Stream or RHEL dist-git.

**When to run:** Invoke this when a new upstream release is available and needs to be packaged for CentOS Stream or RHEL. This covers the entire lifecycle from JIRA ticket creation through Errata advisory.

**What it handles:**
- JIRA Story creation with all required fields (via MCP Atlassian)
- Dist-git packaging (spec bump, source upload, commit)
- Scratch and production builds (via centpkg/rhpkg CLI)
- QA coordination guidance
- Errata advisory steps (manual, documented)
- Post-build JIRA updates and status transitions

---

## Usage

```
/rebase
```

Then provide the package name, upstream version, and target stream. The agent will guide you through each phase, asking for any missing information.

---

## Common Use Cases

### Rebase ostree for CentOS Stream 10
```
/rebase
Rebase ostree to version 2026.2 for c10s, target rhel-10.3
```

### Rebase rpm-ostree for CentOS Stream 9
```
/rebase
Rebase rpm-ostree to version 2026.1 for c9s, target rhel-9.8
```

### Rebase with an existing JIRA ticket
```
/rebase
Rebase ostree 2026.2 for c10s, use existing ticket RHEL-174914
```

---

## Information Gathered

The skill will ask for any of these if not provided:

| Input | Example |
|-------|---------|
| Package name | `ostree` |
| Upstream version | `2026.2` |
| Upstream release URL | `https://github.com/ostreedev/ostree/releases/tag/v2026.2` |
| Target stream | `c10s` |
| Target RHEL version | `rhel-10.3` |
| JIRA component | `ostree` |
| JIRA assignee | `rhn-support-jmarrero` |

---

## Phases

The rebase workflow has 11 phases:

1. **Gather information** -- collect package, version, targets
2. **Prerequisites** -- VPN, Kerberos, GitLab login
3. **JIRA ticket** -- create Story, set all required fields
4. **Dist-git packaging** -- clone, fork, bump spec, upload sources
5. **Scratch build** -- verify package builds before MR
6. **Push and MR** -- push to fork, create Merge Request
7. **Production build** -- after MR merge, submit real build
8. **JIRA post-build** -- set Preliminary Testing, notify QE
9. **Errata advisory** -- create on ErrataTool (manual)
10. **Final JIRA review** -- set Errata Link, transition to Integration
11. **Final advisory** -- move to QE after tests pass

---

## Prerequisites

- MCP Atlassian tools configured (run `/jira-setup` first)
- VPN connected, Kerberos ticket active
- `centpkg` or `rhpkg`, `rpmdev-bumpspec`, `spectool` installed
- GitLab account with fork access to dist-git repos
- ErrataTool account with `devel` role

---

## Tool Integration

| Tool | Method |
|------|--------|
| JIRA | MCP Atlassian (automated) |
| GitLab | `glab` CLI or GitLab REST API (manual/scripted) |
| ErrataTool | Browser (manual, documented steps) |
| Koji/Brew | `centpkg build` / `rhpkg build` CLI |

---

**Note:** This skill never pushes directly to the main dist-git branch. All changes go through the Merge Request workflow.
