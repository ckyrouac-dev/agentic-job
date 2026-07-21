---
name: jira-setup
description: Configure Atlassian Jira MCP tools for Red Hat Jira access
---

# /jira-setup Command

Runs the `jira-setup` skill to configure Jira MCP connectivity for Bootc team workflows.

**When to run:** Once per machine, before using any Jira-connected agents or skills.

**What it does:**
- Checks for existing Jira MCP configuration
- Guides you through creating a Red Hat Jira API token
- Configures MCP settings for `https://redhat.atlassian.net`
- Verifies connectivity to BIFROST and RHEL projects
- Provides troubleshooting guidance if connection fails

**Next steps after completion:**
Run `/process-interview` to configure Bootc team-specific workflow conventions.

---

## Usage

```
/jira-setup
```

No arguments required. The skill will interactively guide you through the setup process.
