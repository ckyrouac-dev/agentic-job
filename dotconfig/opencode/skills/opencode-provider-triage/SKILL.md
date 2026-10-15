---
name: opencode-provider-triage
description: Diagnose and fix OpenCode agent/model provider failures — subagents erroring with service_tier, model_not_found, or auth errors when providers are routed through a gateway (e.g. EnMaaS)
---

# OpenCode Provider Triage Skill

**Purpose:** Diagnose OpenCode sessions where subagents or utility agents (explore, general, title, summary, plan) fail with provider API errors such as `Invalid service_tier argument`, `model_not_found`, or `401 missing API key`, especially when built-in providers are overridden to route through an OpenAI-compatible gateway.

**When to Use:** Invoke this skill when an OpenCode agent fails with a provider error mentioning service tiers, missing models, or authentication, or when agent behavior differs between the main model and subagents.

---

## Workflow

### Step 1: Find the failure in the server log

```sh
grep -n "<error text or sessionID>" ~/.local/share/opencode/log/opencode.log | head
```

- Each `ERROR ... role=server sessionID=...` entry maps to one failed session.
- The log does **not** record the model per request at INFO level — derive it from the agent config (step 2).

### Step 2: Map the failing agent to its configured model

Read `~/.config/opencode/opencode.json(c)` (and any project-level configs on ancestor directories):

- `agent`/`agents` entries give each agent's model (explore, general, title, summary, compaction, plan, architect...).
- `providers` entries show which providers are overridden with a custom `baseURL`/`env` — e.g. `openai` and `anthropic` pointed at a gateway. Models from an overridden provider send their requests to the gateway, not to the vendor.
- The root `model` (the main/build agent) often uses a different provider than subagents — which is why the main agent can work while subagents fail.

### Step 3: Check the models.dev catalog for mode-suffixed IDs

Model IDs like `<model>-fast` or `<model>-pro` are usually **not real models**. OpenCode loads catalog metadata from models.dev; some models define experimental *modes* that inject request-body parameters:

```sh
curl -s https://models.dev/api.json -o /tmp/modelsdev.json
jq '.<provider>.models["<model-id>"].experimental' /tmp/modelsdev.json
```

- A `fast` mode injects `body: {"service_tier": "priority"}` — gateways that don't support service tiers reject it with `Invalid service_tier argument`.
- A `pro` mode injects `body: {"reasoning": {"mode": "pro"}}`.
- Defining the model explicitly under `providers.<id>.models` in config overrides the catalog entry and drops the mode body.

### Step 4: Test the gateway directly

```sh
# What does the gateway actually serve?
curl -s https://<gateway>/v1/models -H "Authorization: Bearer $KEY" | jq -r '.data[].id'

# Does a suspect model work? (note: newer OpenAI-style models need max_completion_tokens)
curl -s -X POST https://<gateway>/v1/chat/completions \
  -H "Authorization: Bearer $KEY" -H "Content-Type: application/json" \
  -d '{"model": "<model>", "messages": [{"role": "user", "content": "say ok"}], "max_completion_tokens": 200}'
```

- A `service_tier` or `model_not_found` error here confirms the diagnosis independent of OpenCode.
- Gateways may serve models they don't list (test explicitly before assuming absence).
- For Anthropic-protocol overrides, test `POST <baseURL>/messages` with `x-api-key` + `anthropic-version` headers — many gateways serve both protocols.

### Step 5: Fix the config

Point affected agents at model IDs the gateway actually serves (verify in step 4):

- Prefer base model IDs (`openai/gpt-6-luna`) over mode-suffixed ones (`openai/gpt-6-luna-fast`).
- Reasoning-effort variants (`openai/gpt-6-luna#low`) are an alternative to `-fast`/`-pro` modes if the gateway accepts `reasoning_effort` (test with step 4's curl plus `"reasoning_effort": "low"`).
- Validate JSON afterwards: `jq -e . <config>`.

### Step 6: Verify and restart sessions

- Config reloads are picked up by **new** sessions only; sessions already running keep the agent models they started with.
- Verify end-to-end with a fresh standalone run (inherits shell env, so the provider key must be exported):

```sh
opencode run --standalone "Use the explore subagent to read <some file> and report its top-level keys."
```

- `opencode run --standalone --agent <agent>` does not apply that agent's configured model (primary agents use the session model); test subagent-mode agents by having the build agent dispatch them, as above.

---

## Known pitfalls

- **`-fast` mode = `service_tier: priority`** — rejected by gateways that don't allow service tiers, even before model lookup. The model ID may also not exist on the gateway at all, so removing just the parameter is not enough.
- **Multiple servers**: TUI instances spawn their own servers (with the launching shell's env); the shared background service (`opencode serve --service`) may lack provider keys, making `opencode run`/`opencode api` fail with `401 missing API key` while TUI sessions work. Fix with `opencode service restart` from a shell that has the key exported.
- **Per-location config discovery**: OpenCode merges configs from ancestor directories plus `~/.config/opencode`; a symlinked dotfiles config is loaded once globally but also appears as its real path's location.
- Never edit or delete the opencode database or service registration while diagnosing; only edit configuration files.
