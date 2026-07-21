---
name: jira-setup
description: Configure Atlassian Jira MCP tools for Red Hat Jira instance — API token creation and MCP settings for Bootc team
---

# Jira Setup Skill

**Purpose:** Guide users through configuring Atlassian Jira MCP tools to connect to Red Hat's Jira instance for Bootc team workflows.

**When to Use:** Run this skill once per machine before using any Jira-connected agents or skills.

---

## Setup Workflow

### Step 1: Check Existing Configuration

Before starting, verify whether the user already has Atlassian MCP tools configured:

1. Check if `mcp__mcp-atlassian__` tools are available
2. Look for existing Jira MCP configuration in settings
3. If already configured, ask: "I see you have Jira MCP tools configured. Would you like to verify the connection or reconfigure?"

### Step 2: Gather User Information

Ask the user for their Red Hat email address:

```
What is your Red Hat email address? (e.g., username@redhat.com)
```

**Important:** Store this for the MCP configuration but never write it to files.

### Step 3: Create API Token

Guide the user through creating a Jira API token:

1. Direct them to visit: https://id.atlassian.com/manage-profile/security/api-tokens
2. Instruct them to:
   - Click "Create API token"
   - Name it something memorable (e.g., "AI Agent Access - Bootc" or "Claude Code Jira")
   - Copy the token **immediately** — they will not be able to see it again
3. Confirm they have copied the token before proceeding

**Security Note:** The API token should ONLY be stored in the MCP configuration, never in files or memory.

### Step 4: Configure MCP Settings

Guide the user to add the following configuration to their AI tool's MCP settings:

**For Claude Code (`.claude/settings.json`):**
```json
{
  "mcpServers": {
    "mcp-atlassian": {
      "command": "npx",
      "args": [
        "-y",
        "@janhq/mcp-atlassian"
      ],
      "env": {
        "JIRA_URL": "https://redhat.atlassian.net",
        "JIRA_EMAIL": "<USER_EMAIL_FROM_STEP_2>",
        "JIRA_API_TOKEN": "<TOKEN_FROM_STEP_3>"
      }
    }
  }
}
```

**For Cursor or other tools:** Adapt the configuration format as needed for their specific MCP settings location.

**Instructions to provide:**
1. Open your settings file (usually `.claude/settings.json` or similar)
2. Find or create the `"mcpServers"` section
3. Add the `"mcp-atlassian"` configuration
4. Replace `<USER_EMAIL_FROM_STEP_2>` with your Red Hat email
5. Replace `<TOKEN_FROM_STEP_3>` with the API token you just created
6. Save the file
7. Restart your AI tool for changes to take effect

### Step 5: Verify Connectivity

After the user has restarted their AI tool, test the Jira connection:

1. Use the MCP Jira search tool to run a test query:
   ```
   JQL: project IN (BIFROST, RHEL) AND assignee = currentUser() ORDER BY updated DESC
   Limit: 1
   ```

2. Expected outcomes:
   - **Success:** Returns at least one issue (or empty results if user has no assigned tickets)
   - **Failure:** Error messages may indicate:
     - Authentication problems (check email/token)
     - Network/VPN issues (ensure connected to Red Hat network)
     - MCP configuration errors (review settings.json syntax)

3. If successful, confirm:
   ```
   ✅ Jira MCP tools configured successfully!
   
   You can now access Red Hat Jira for projects:
   - BIFROST (features)
   - RHEL (bugs with AssignedTeam = "rhel-image-mode")
   
   Next step: Run `/process-interview` to configure Bootc team workflow settings.
   ```

4. If failed, troubleshoot:
   - Verify email address is correct
   - Confirm API token was copied correctly (no extra spaces)
   - Check VPN connection to Red Hat network
   - Review MCP configuration syntax
   - Try restarting the AI tool again

---

## Troubleshooting

### "Authentication failed" or "401 Unauthorized"
- Email or API token is incorrect
- API token may have been regenerated/revoked
- Create a new API token and update configuration

### "Network error" or "Connection timeout"
- Not connected to Red Hat VPN
- Firewall blocking access to redhat.atlassian.net
- Network connectivity issues

### "MCP server not found"
- MCP configuration not loaded properly
- Restart AI tool
- Check settings.json syntax (valid JSON)

### "No results found" (but no error)
- This is actually **success** — user has no assigned tickets in BIFROST/RHEL
- Connection is working properly

---

## Important Notes

1. **One-time setup:** This configuration only needs to be done once per machine
2. **Security:** Never commit API tokens to git repositories
3. **Token management:** If token is compromised, regenerate at https://id.atlassian.com/manage-profile/security/api-tokens
4. **Project access:** Users must have appropriate permissions in BIFROST and RHEL projects
5. **MCP priority:** This skill configures MCP tools as the primary method. The wrapper script at `~/Claude Policy & Scripts/scripts/jira_api.sh` remains available as fallback only.

---

## After Setup

Once Jira MCP tools are configured, users should:
1. Run `/process-interview` to configure Bootc team-specific workflow conventions
2. Begin using Jira-powered agents and skills
3. Refer to global Jira policy for usage guidelines (comment visibility, project filters, etc.)
