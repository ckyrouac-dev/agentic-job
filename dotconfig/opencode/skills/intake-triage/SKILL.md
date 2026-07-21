---
name: intake-triage
description: Classify, assess, and route incoming Jira tickets for Bootc team — determines issue types, identifies duplicates, suggests priorities and metadata
---

# Intake Triage Skill

**Purpose:** Provides a structured workflow for triaging new or unrefined Jira tickets by classifying issue types, identifying duplicates, and suggesting metadata.

**When to Use:** When new tickets arrive, during backlog grooming, or when tickets need proper classification before team refinement.

---

## Triage Workflow

### Step 1: Ticket Review

Gather complete ticket information:

1. **Read the ticket** using MCP tools:
   ```
   mcp__mcp-atlassian__jira_get_issue
   ```

2. **Collect details:**
   - Summary
   - Description
   - Reporter
   - Comments (if any)
   - Attachments
   - Current fields (Priority, Component, Labels, etc.)
   - Project (BIFROST or RHEL)

3. **Understand context:**
   - What problem is being reported?
   - Who is affected?
   - When did this happen?
   - Is there customer context?

---

### Step 2: Issue Type Classification

Apply decision logic to determine the correct issue type:

#### Classification Rules

**Bug** - Broken or incorrect functionality
- System behaves incorrectly
- Expected behavior not working
- Regression from previous version
- Error messages or failures
- **Project:** RHEL (with AssignedTeam = "rhel-image-mode")

**Story** - Specific deliverable work item
- New capability or enhancement
- Single, well-defined piece of work
- Part of a larger epic
- Typically 1-2 weeks of effort
- **Project:** BIFROST (features) or RHEL (improvements)

**Epic** - Group of related work
- Large initiative requiring breakdown
- Multiple stories needed
- Cross-component or complex
- Strategic initiative
- Requires planning and coordination
- **Project:** BIFROST

**Task** - Non-development work
- Documentation updates
- Process improvements
- Administrative work
- Infrastructure setup
- **Project:** BIFROST or RHEL (based on context)

**Feature** - High-level product capability
- Strategic product direction
- Requires multiple epics
- Quarters of work
- Business-driven initiative
- **Project:** BIFROST

#### Classification Decision Tree

```
Is it broken functionality?
  YES → Bug (RHEL project)
  NO  → Continue

Does it need breakdown into multiple work items?
  YES → Epic or Feature (BIFROST project)
        - Feature if strategic/multi-quarter
        - Epic if tactical/single quarter
  NO  → Continue

Is it development work (new capability)?
  YES → Story (BIFROST or RHEL project)
  NO  → Task (BIFROST or RHEL project)
```

---

### Step 3: Duplicate Detection

Search for similar existing tickets to avoid duplication:

1. **Summary similarity search:**
   ```jql
   project IN (BIFROST, RHEL) AND summary ~ "key words from ticket"
   ORDER BY created DESC
   ```

2. **Description keyword search:**
   - Extract key technical terms from description
   - Search for those terms in existing tickets
   ```jql
   project IN (BIFROST, RHEL) AND (summary ~ "keyword1" OR description ~ "keyword1")
   ORDER BY created DESC
   ```

3. **Reporter history search:**
   ```jql
   project IN (BIFROST, RHEL) AND reporter = "reporter-email"
   ORDER BY created DESC
   ```

4. **Time-bounded search** (last 90 days):
   ```jql
   project IN (BIFROST, RHEL) AND created >= -90d 
   AND (summary ~ "keywords" OR description ~ "keywords")
   ORDER BY created DESC
   ```

#### Duplicate Assessment

For each potential duplicate found:
- **High confidence:** Nearly identical summary, same component, same reporter
- **Medium confidence:** Similar summary, related component, recent creation
- **Low confidence:** Shared keywords but different context

**IMPORTANT:** Flag potential duplicates for Product Owner review. **Never close tickets unilaterally.**

---

### Step 4: Field Recommendations

Suggest values for required and optional fields:

#### Required Fields

**1. Priority** (Standard Jira priorities)

Assess based on urgency and impact language:

- **Blocker:** System down, complete work stoppage, critical customer impact
  - Keywords: "broken", "down", "not working", "blocking", "urgent", "critical"
  
- **Critical:** Major functionality impaired, significant customer impact, workaround exists
  - Keywords: "major issue", "serious problem", "important customer"
  
- **Major:** Normal bugs or important features, standard priority for most work
  - Keywords: "should", "needed", "improvement", "enhancement"
  
- **Minor:** Small improvements, cosmetic issues, nice-to-have features
  - Keywords: "minor", "small", "cosmetic", "polish"
  
- **Trivial:** Documentation, typos, very minor issues
  - Keywords: "typo", "documentation", "cleanup"

**Default if unclear:** Major

**2. AssignedTeam**

- **For RHEL project tickets:** Always set to `"rhel-image-mode"`
- **For BIFROST project tickets:** Not required (leave empty)

**3. Labels**

**CRITICAL:** Follow team label policy from `/jira` skill.

- **Default:** Empty array `[]`
- **Only add labels if explicitly requested** by user
- Never auto-extract keywords as labels
- Never add technology stack labels unless requested

#### Optional Fields

**4. Component**

Recommend based on ticket content:

- **bootc:** Core bootc functionality, CLI, installation, updates
- **image-mode:** Image-based RHEL, OSTree, image deployment
- **Multiple:** If ticket spans both areas (note this in recommendation)

**5. Epic Link**

Search for related epics:

```jql
project IN (BIFROST, RHEL) AND issuetype = Epic 
AND status != Closed AND summary ~ "related keywords"
ORDER BY updated DESC
```

Recommend epic link if:
- Clear thematic alignment
- Same component/area
- Active epic accepting work

**6. Customer Context**

If customer names mentioned:
- **Action:** Ensure visibility is set to `rhel-sst-bootc` for future comments
- **Note:** Customer context should be in description, not separate comment
- **Flag:** This affects priority and visibility going forward

---

### Step 5: Triage Summary Output

Present a structured summary for Product Owner review:

```markdown
## Triage Summary: [TICKET-KEY]

### Current State
- **Project:** [BIFROST/RHEL]
- **Issue Type:** [Current type]
- **Priority:** [Current priority or "Not set"]
- **Component:** [Current component or "Not set"]
- **AssignedTeam:** [Current team or "Not set"]
- **Labels:** [Current labels or "[]"]
- **Epic Link:** [Current epic or "Not linked"]

### Recommended Changes

**Issue Type:** [Recommended type]
- Reasoning: [Why this type is appropriate]

**Priority:** [Recommended priority]
- Reasoning: [Based on urgency/impact assessment]
- Keywords found: [List relevant keywords]

**Component:** [Recommended component]
- Reasoning: [Based on ticket content]

**AssignedTeam:** [rhel-image-mode if RHEL, N/A if BIFROST]

**Labels:** [] (empty per team policy)
- Note: Labels only added if explicitly requested

**Epic Link:** [Recommended epic if found, or "None found"]
- Reasoning: [Thematic alignment explanation]

### Missing Information

[List any critical information gaps that prevent proper triage]
- Example: "Description lacks reproduction steps"
- Example: "No version information provided"
- Example: "Customer context unclear"

### Potential Duplicates

[List potential duplicates with confidence levels]

**High Confidence:**
- [TICKET-123]: [Summary] - [Reason for duplicate suspicion]

**Medium Confidence:**
- [TICKET-456]: [Summary] - [Reason for potential relation]

**Low Confidence:**
- [TICKET-789]: [Summary] - [Reason for weak relation]

**IMPORTANT:** These are candidates for review. Do NOT close without PO approval.

### Customer Context

[If customer names present]
- **Detected:** [Customer name]
- **Visibility Required:** rhel-sst-bootc for future comments
- **Priority Impact:** [May warrant higher priority]

### Next Actions

**For Product Owner:**
1. Review recommended issue type and priority
2. Confirm or adjust component assignment
3. Verify potential duplicates (close or link as appropriate)
4. Approve field updates or provide corrections
5. Address missing information gaps

**Approval Required:** Please approve recommended changes before applying to ticket.
```

---

## Policy Integration

This skill integrates with the `/jira` policy enforcement skill:

### Commenting
- **Never post triage results as comment without approval**
- Use `/jira` skill when posting triage summary
- Apply visibility rules (Red Hat Employee vs rhel-sst-bootc)
- Use narrative format, not bullet-heavy lists

### Labels
- **Default to empty labels `[]`**
- Only add if explicitly requested
- Never auto-extract from summaries or descriptions

### Project Selection
- **Bugs → RHEL** (with AssignedTeam = "rhel-image-mode")
- **Features/Stories/Epics → BIFROST** (typically)
- **RHEL improvements → RHEL** (with AssignedTeam = "rhel-image-mode")

### Visibility
- **Customer names → rhel-sst-bootc visibility** for comments
- **Internal only → Red Hat Employee visibility**

---

## MCP Tools Used

This skill uses the following Jira MCP tools:

- `mcp__mcp-atlassian__jira_get_issue` - Fetch ticket details
- `mcp__mcp-atlassian__jira_search` - Search for duplicates and epics
- `mcp__mcp-atlassian__jira_update_issue` - Apply approved changes (after PO approval)

---

## Workflow Example

### Example Triage Session

**User:** "Triage ticket BIFROST-500"

**Agent:**
1. Fetches BIFROST-500 details
2. Reads summary: "bootc install fails with error on RHEL 9.5"
3. Classifies as Bug (broken functionality)
4. Searches for duplicates with "bootc install fails" keywords
5. Finds 2 potential duplicates (medium confidence)
6. Assesses priority as Major (install failure, but not system-wide)
7. Recommends component: bootc
8. Recommends AssignedTeam: N/A (BIFROST project)
9. Notes: Should be moved to RHEL project (bug classification)
10. Generates triage summary
11. Awaits PO approval

**Agent Output:**
```markdown
## Triage Summary: BIFROST-500

### Current State
- Project: BIFROST
- Issue Type: Task
- Priority: Not set
- Component: Not set

### Recommended Changes

**Project:** RHEL (currently BIFROST, but this is a bug)
- Reasoning: Broken functionality - bootc install fails

**Issue Type:** Bug
- Reasoning: Install failure is broken functionality

**Priority:** Major
- Reasoning: Install failures block users, but workarounds may exist
- Keywords found: "fails", "error"

**Component:** bootc
- Reasoning: Ticket specifically mentions bootc install

**AssignedTeam:** rhel-image-mode
- Required for RHEL project tickets

**Labels:** []
- Per team policy: empty unless requested

### Potential Duplicates

**Medium Confidence:**
- RHEL-12345: bootc install error on RHEL 9.4 (similar issue, older version)

### Next Actions

**For Product Owner:**
1. ⚠️ **Project Change:** Move from BIFROST to RHEL
2. Approve issue type: Bug
3. Approve priority: Major
4. Review potential duplicate RHEL-12345
5. Approve field updates

**Approval Required:** Should I proceed with recommended changes?
```

---

## Common Triage Scenarios

### Scenario 1: Feature Request

**Input:** "Add support for container signing in bootc"

**Classification:**
- Issue Type: Story (or Epic if very large)
- Project: BIFROST
- Priority: Major (default for features)
- Component: bootc
- Labels: [] (empty per policy)

### Scenario 2: Bug Report

**Input:** "bootc upgrade fails with rpm-ostree error"

**Classification:**
- Issue Type: Bug
- Project: RHEL
- Priority: Major (functionality broken)
- Component: bootc
- AssignedTeam: rhel-image-mode
- Labels: [] (empty per policy)

### Scenario 3: Customer Escalation

**Input:** "Goldman Sachs reports bootc install timeout"

**Classification:**
- Issue Type: Bug
- Project: RHEL
- Priority: Critical (customer escalation)
- Component: bootc
- AssignedTeam: rhel-image-mode
- Labels: [] (empty per policy)
- **Special:** Customer name detected → rhel-sst-bootc visibility required

### Scenario 4: Epic/Large Initiative

**Input:** "Implement offline bootc installation capability"

**Classification:**
- Issue Type: Epic (requires multiple stories)
- Project: BIFROST
- Priority: Major
- Component: bootc
- Labels: [] (empty per policy)
- Requires breakdown into stories

---

## Tips for Effective Triage

1. **Read the full ticket** - Don't classify based on summary alone
2. **Check for context** - Customer names, urgency indicators, impact scope
3. **Search thoroughly** - Use multiple search strategies for duplicates
4. **Be conservative** - When uncertain, ask PO rather than guessing
5. **Flag gaps** - Incomplete information should be noted prominently
6. **Follow policy** - Always integrate with `/jira` skill for label/visibility rules
7. **Recommend, don't decide** - PO approval required before changes

---

## Quality Checklist

Before presenting triage summary:

- [ ] Ticket fully read (including description, comments, attachments)
- [ ] Issue type classified using decision tree
- [ ] Priority assessed based on urgency/impact keywords
- [ ] Duplicate search completed (summary, description, reporter)
- [ ] Component recommended based on content
- [ ] AssignedTeam set correctly (rhel-image-mode for RHEL)
- [ ] Labels kept empty per policy (unless explicitly requested)
- [ ] Epic link searched and recommended if applicable
- [ ] Customer names checked (visibility implications)
- [ ] Missing information gaps identified
- [ ] Summary structured and complete
- [ ] PO approval requested (no automatic changes)

---

## When This Skill Should Be Invoked

Invoke this skill (via `/triage`) when:

- New tickets arrive in BIFROST or RHEL without proper classification
- Tickets need metadata before grooming/refinement
- Duplicate detection needed before creating new work
- Backlog cleanup requires proper categorization
- Reporter submitted ticket but didn't set required fields
- PO asks for triage recommendations on specific tickets

---

**Remember:** This skill provides recommendations for PO review. Never make changes to tickets without explicit approval. Always integrate with `/jira` policy skill for final operations.
