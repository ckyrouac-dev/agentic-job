---
name: triage
description: Triage incoming Jira tickets - classify issue type, detect duplicates, recommend priority and metadata
---

# /triage Command

Runs the `intake-triage` skill to classify and assess incoming Jira tickets for the Bootc team.

**When to run:** When new tickets arrive, during backlog grooming, or when tickets need proper classification before refinement.

**What it does:**
- ✅ Classifies issue type (Bug, Story, Epic, Task, Feature)
- ✅ Detects potential duplicate tickets
- ✅ Recommends priority based on urgency/impact
- ✅ Suggests component (bootc, image-mode)
- ✅ Sets AssignedTeam for RHEL tickets
- ✅ Identifies missing information
- ✅ Flags customer context and visibility requirements
- ✅ Generates PO review summary

---

## Usage

### Basic Triage

```
/triage BIFROST-500
```

Triages a specific ticket and provides recommendations.

### Batch Triage

```
/triage
Show me untriaged tickets from the last week
```

Finds and triages multiple tickets requiring attention.

---

## Classification Logic

The skill uses simple decision rules:

| Condition | Issue Type | Project |
|-----------|------------|---------|
| Broken functionality | Bug | RHEL |
| New capability (single item) | Story | BIFROST or RHEL |
| Group of related work | Epic | BIFROST |
| Non-development work | Task | BIFROST or RHEL |
| Strategic initiative | Feature | BIFROST |

---

## Priority Assessment

Based on urgency and impact keywords:

- **Blocker** - System down, complete stoppage, critical customer impact
- **Critical** - Major functionality impaired, significant impact
- **Major** - Normal bugs or important features (default)
- **Minor** - Small improvements, cosmetic issues
- **Trivial** - Documentation, typos, very minor issues

---

## Duplicate Detection

Searches for similar tickets using:
- Summary text similarity
- Description keyword matching
- Reporter history
- Time-bounded search (last 90 days)

**Confidence levels:**
- High: Nearly identical summary, same component, same reporter
- Medium: Similar summary, related component
- Low: Shared keywords but different context

---

## Required Fields

The skill ensures these fields are set:

- **Priority** - Assessed from ticket content
- **AssignedTeam** - Set to "rhel-image-mode" for RHEL tickets
- **Labels** - Default to `[]` (empty per team policy)

---

## Output Format

The skill generates a structured triage summary:

```markdown
## Triage Summary: [TICKET-KEY]

### Current State
[Current field values]

### Recommended Changes
[Proposed updates with reasoning]

### Potential Duplicates
[Similar tickets by confidence level]

### Missing Information
[Gaps preventing proper triage]

### Next Actions
[PO approval required]
```

---

## Policy Integration

This skill enforces team standards:

- **Labels:** Default to empty `[]` unless explicitly requested
- **Projects:** BIFROST (features), RHEL (bugs with AssignedTeam)
- **Visibility:** Customer names trigger `rhel-sst-bootc` group
- **Approval:** Never applies changes without PO approval

---

## Example Workflow

```
User: /triage BIFROST-500

Agent:
1. Fetches ticket details
2. Reads: "bootc install fails with error on RHEL 9.5"
3. Classifies as Bug (broken functionality)
4. Searches for duplicates
5. Recommends: Move to RHEL project, Priority: Major
6. Suggests: Component: bootc, AssignedTeam: rhel-image-mode
7. Generates summary for PO review
8. Awaits approval before making changes

Output:
"Ticket should be moved from BIFROST to RHEL (bug classification).
Priority: Major (install failure). Component: bootc. Found 1 potential 
duplicate (medium confidence). Approval required to proceed."
```

---

## Common Use Cases

### New Bug Report
```
/triage BIFROST-123
# Classifies as Bug, recommends RHEL project
```

### Feature Request
```
/triage BIFROST-456
# Classifies as Story or Epic, confirms BIFROST project
```

### Customer Escalation
```
/triage RHEL-789
# Detects customer name, flags visibility requirements
```

### Duplicate Detection
```
/triage BIFROST-999
# Searches for similar tickets, recommends review
```

---

## Integration with Other Skills

Works seamlessly with:

- **`/jira`** - Policy enforcement for final ticket updates
- **`/jira-setup`** - Requires configured Jira MCP tools

---

**Remember:** This skill provides recommendations only. Product Owner approval is required before applying any changes to tickets.
