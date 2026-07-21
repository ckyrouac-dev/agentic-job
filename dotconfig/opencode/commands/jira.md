---
name: jira
description: Enforce Bootc team Jira policy for all ticket operations
---

# /jira Command

Runs the `jira-policy` skill to enforce Bootc team standards when working with Jira tickets.

**When to run:** Invoke this whenever creating tickets, posting comments, or performing Jira operations to ensure team policy compliance.

**What it enforces:**
- ✅ Comment approval (never post without asking)
- ✅ Narrative format (avoid bullet-heavy comments)
- ✅ Label policy (default to empty labels)
- ✅ Project selection (BIFROST vs RHEL)
- ✅ Visibility groups (Red Hat Employee vs rhel-sst-bootc)
- ✅ Customer name handling (restricted visibility)
- ✅ Proper hierarchy (Stories → Epics → Features)
- ✅ AssignedTeam for RHEL tickets

---

## Usage

```
/jira
```

Then describe your Jira operation (create ticket, post comment, search, etc.) and the agent will guide you through it with policy enforcement.

---

## Common Use Cases

### Creating a Feature Ticket
```
/jira
Create a feature ticket for container signing workflow
```

### Creating a Bug Ticket
```
/jira
Create a bug for bootc install failing on RHEL 9.5
```

### Posting a Comment
```
/jira
Post a comment to BIFROST-123 with status update
```

### Searching Tickets
```
/jira
Search for all open epics in BIFROST assigned to me
```

---

## Policy Highlights

- **Comments:** Never post without explicit user approval
- **Format:** Write in narrative paragraphs, not bullet lists (>70% bullets = violation)
- **Labels:** Default to empty unless specifically requested
- **Projects:** BIFROST (features), RHEL (bugs with AssignedTeam = "rhel-image-mode")
- **Visibility:** "Red Hat Employee" default, "rhel-sst-bootc" for customer names
- **MCP Tools:** Primary method for all Jira operations

---

## Quick Reference

| Operation | Project | Visibility | Labels | AssignedTeam |
|-----------|---------|------------|--------|--------------|
| Feature ticket | BIFROST | Red Hat Employee | [] | N/A |
| Bug ticket | RHEL | Red Hat Employee | [] | rhel-image-mode |
| Comment (internal) | Any | Red Hat Employee | N/A | N/A |
| Comment (customer) | Any | rhel-sst-bootc | N/A | N/A |

---

**Remember:** This skill helps maintain consistency across the team. It will guide you through proper Jira usage and prevent common mistakes.
