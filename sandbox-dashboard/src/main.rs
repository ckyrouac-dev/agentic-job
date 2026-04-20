use axum::{
    extract::Path,
    http::StatusCode,
    response::IntoResponse,
    routing::{get, post},
    Json, Router,
};
use askama::Template;
use serde::Deserialize;
use serde_json::Value;
use std::collections::HashSet;
use std::path::PathBuf;
use tokio::process::Command;

// --- Data Model ---

#[derive(Debug, Clone)]
struct ProjectStatus {
    name: String,
    has_uncommitted_changes: bool,
    sandbox_head: String,
    host_head: String,
    commits_differ: bool,
}

impl ProjectStatus {
    fn status_label(&self) -> &'static str {
        if self.sandbox_head == "?" {
            return "unknown";
        }
        if self.has_uncommitted_changes && self.commits_differ {
            return "dirty + diverged";
        }
        if self.has_uncommitted_changes {
            return "dirty";
        }
        if self.commits_differ {
            return "diverged";
        }
        "clean"
    }

    fn status_class(&self) -> &'static str {
        if self.sandbox_head == "?" {
            return "proj-unknown";
        }
        if self.has_uncommitted_changes || self.commits_differ {
            return "proj-changed";
        }
        "proj-clean"
    }
}

#[derive(Debug, Clone)]
struct SandboxSession {
    name: String,
    projects: String,
    project_statuses: Vec<ProjectStatus>,
    status: String,
    status_class: String,
    prompt: String,
    tmux_active: bool,
}

// --- Templates ---

#[derive(Template)]
#[template(path = "index.html")]
struct IndexTemplate {
    sessions: Vec<SandboxSession>,
    projects: Vec<String>,
}

#[derive(Template)]
#[template(path = "session_list.html")]
struct SessionListTemplate {
    sessions: Vec<SandboxSession>,
}

#[derive(Deserialize)]
struct CreateRequest {
    name: String,
    projects: Vec<String>,
    #[serde(default)]
    prompt: String,
}

// --- Session Discovery ---

fn sandboxes_dir() -> PathBuf {
    PathBuf::from(std::env::var("HOME").unwrap_or_else(|_| "/root".into())).join("sandboxes")
}

async fn active_tmux_sessions() -> HashSet<String> {
    let output = Command::new("tmux")
        .args(["list-sessions", "-F", "#S"])
        .output()
        .await;

    match output {
        Ok(o) if o.status.success() => String::from_utf8_lossy(&o.stdout)
            .lines()
            .map(|s| s.to_string())
            .collect(),
        _ => HashSet::new(),
    }
}

// --- JSONL Log-Based Status Detection (primary, structured) ---

/// Parse the last JSONL log entry to determine Claude's state.
/// This is the most reliable detection method — structured data, no scraping.
fn status_from_log_entry(entry: &str, file_age_secs: u64) -> Option<(String, String)> {
    let json: Value = serde_json::from_str(entry).ok()?;

    // File modified in last 5 seconds = actively streaming/working
    if file_age_secs < 5 {
        return Some(("Thinking".into(), "status-thinking".into()));
    }

    let entry_type = json.get("type")?.as_str()?;

    match entry_type {
        "user" => {
            // User just sent a message — Claude should be processing it
            Some(("Thinking".into(), "status-thinking".into()))
        }
        "assistant" => {
            // Check if assistant response contains tool_use
            if let Some(content) = json.pointer("/message/content").and_then(|c| c.as_array()) {
                for item in content {
                    if item.get("type").and_then(|t| t.as_str()) == Some("tool_use") {
                        let tool = item.get("name").and_then(|n| n.as_str()).unwrap_or("");
                        if tool == "AskUserQuestion" {
                            return Some((
                                "Waiting for Input".into(),
                                "status-input".into(),
                            ));
                        }
                        // Any other tool_use = Claude is executing
                        return Some(("Thinking".into(), "status-thinking".into()));
                    }
                }
            }
            // No tool_use — check stop_reason
            let stop = json
                .pointer("/message/stop_reason")
                .and_then(|s| s.as_str())
                .unwrap_or("");
            if stop == "end_turn" {
                Some(("Done".into(), "status-done".into()))
            } else {
                Some(("Done".into(), "status-done".into()))
            }
        }
        _ => None,
    }
}

/// Read Claude session status from JSONL logs inside the sandbox via SSH.
/// Runs a single SSH command that finds the latest session file, outputs
/// its age in seconds and the last JSON line.
async fn sandbox_log_status(sandbox_name: &str) -> Option<(String, String)> {
    let script = concat!(
        "f=$(find ~/.claude/projects -name '*.jsonl' -type f -printf '%T@ %p\\n' 2>/dev/null ",
        "| sort -rn | head -1 | cut -d' ' -f2-); ",
        "[ -n \"$f\" ] || exit 1; ",
        "echo $(( $(date +%s) - $(stat -c '%Y' \"$f\") )); ",
        "tail -1 \"$f\""
    );

    let output = Command::new("ssh")
        .args([
            "-o", "StrictHostKeyChecking=no",
            "-o", "UserKnownHostsFile=/dev/null",
            "-o", "GlobalKnownHostsFile=/dev/null",
            "-o", "LogLevel=ERROR",
            "-o", "ConnectTimeout=5",
            "-o",
            &format!(
                "ProxyCommand=openshell ssh-proxy --gateway-name openshell --name {}",
                sandbox_name
            ),
            &format!("sandbox@openshell-{}", sandbox_name),
            "bash", "-c", script,
        ])
        .output()
        .await
        .ok()?;

    if !output.status.success() {
        return None;
    }

    let stdout = String::from_utf8_lossy(&output.stdout);
    let mut lines = stdout.lines();
    let age: u64 = lines.next()?.trim().parse().ok()?;
    // Remaining lines are the JSON entry (may contain newlines in theory, but JSONL is single-line)
    let entry = lines.next()?;

    status_from_log_entry(entry, age)
}

/// Extract the initial user prompt from the JSONL session logs via SSH.
async fn sandbox_log_prompt(sandbox_name: &str) -> String {
    let script = concat!(
        "f=$(find ~/.claude/projects -name '*.jsonl' -type f -printf '%T@ %p\\n' 2>/dev/null ",
        "| sort -rn | head -1 | cut -d' ' -f2-); ",
        "[ -n \"$f\" ] || exit 1; ",
        // Find the first user message with actual text content
        "grep '\"type\":\"user\"' \"$f\" | head -1"
    );

    let output = Command::new("ssh")
        .args([
            "-o", "StrictHostKeyChecking=no",
            "-o", "UserKnownHostsFile=/dev/null",
            "-o", "GlobalKnownHostsFile=/dev/null",
            "-o", "LogLevel=ERROR",
            "-o", "ConnectTimeout=5",
            "-o",
            &format!(
                "ProxyCommand=openshell ssh-proxy --gateway-name openshell --name {}",
                sandbox_name
            ),
            &format!("sandbox@openshell-{}", sandbox_name),
            "bash", "-c", script,
        ])
        .output()
        .await;

    let Ok(o) = output else {
        return String::new();
    };
    if !o.status.success() {
        return String::new();
    }

    let stdout = String::from_utf8_lossy(&o.stdout);
    extract_prompt_from_jsonl(stdout.trim())
}

/// Extract the user's prompt text from a JSONL user entry.
fn extract_prompt_from_jsonl(entry: &str) -> String {
    let Ok(json) = serde_json::from_str::<Value>(entry) else {
        return String::new();
    };

    // Try message.content as string first
    if let Some(content) = json.pointer("/message/content").and_then(|c| c.as_str()) {
        let mut prompt = content.to_string();
        if prompt.len() > 300 {
            prompt.truncate(300);
            prompt.push_str("...");
        }
        return prompt;
    }

    // Try message.content as array (tool_result entries have structured content)
    if let Some(content) = json.pointer("/message/content").and_then(|c| c.as_array()) {
        for item in content {
            if item.get("type").and_then(|t| t.as_str()) == Some("text") {
                if let Some(text) = item.get("text").and_then(|t| t.as_str()) {
                    let mut prompt = text.to_string();
                    if prompt.len() > 300 {
                        prompt.truncate(300);
                        prompt.push_str("...");
                    }
                    return prompt;
                }
            }
        }
    }

    String::new()
}

// --- Pane-Based Status Detection (fallback) ---

/// Fallback: detect Claude state from tmux pane content.
/// Used when JSONL log parsing is unavailable.
async fn pane_status(session_name: &str) -> (String, String) {
    let pane = format!("{}:1.2", session_name);
    let output = Command::new("tmux")
        .args(["capture-pane", "-t", &pane, "-p"])
        .output()
        .await;

    let Ok(o) = output else {
        return ("Unknown".into(), "status-unknown".into());
    };
    if !o.status.success() {
        return ("Unknown".into(), "status-unknown".into());
    }

    let content = String::from_utf8_lossy(&o.stdout);
    let lines: Vec<&str> = content.lines().collect();
    let tail_20: String = lines.iter().rev().take(20).cloned().collect::<Vec<_>>().join("\n");
    let tail_5: String = lines.iter().rev().take(5).cloned().collect::<Vec<_>>().join("\n");

    // Permission/action prompts
    if tail_20.contains("Allow?")
        || tail_20.contains("Esc to cancel")
        || tail_20.contains("Esc to interrupt")
        || tail_20.contains("(Y/n)")
        || tail_20.contains("[Y/n]")
        || tail_20.contains("Press Enter")
    {
        return ("Waiting for Input".into(), "status-input".into());
    }

    // Thinking indicators
    if tail_5.contains("(esc to interrupt)")
        || tail_5.contains("⠋") || tail_5.contains("⠙")
        || tail_5.contains("⠹") || tail_5.contains("⠸")
        || tail_5.contains("⠼") || tail_5.contains("⠴")
        || tail_5.contains("⠦") || tail_5.contains("⠧")
        || tail_5.contains("⠇") || tail_5.contains("⠏")
    {
        return ("Thinking".into(), "status-thinking".into());
    }
    for line in lines.iter().rev().take(5) {
        let t = line.trim();
        if (t.starts_with('*') || t.starts_with('✢') || t.starts_with("✻"))
            && t.contains('…')
        {
            return ("Thinking".into(), "status-thinking".into());
        }
    }

    // Tool execution
    if tail_20.contains("Running") || tail_20.contains("Executing") || tail_20.contains('█') {
        return ("Thinking".into(), "status-thinking".into());
    }

    // Idle prompt
    for line in lines.iter().rev().take(10) {
        if line.starts_with('>') {
            return ("Done".into(), "status-done".into());
        }
    }

    ("Unknown".into(), "status-unknown".into())
}

// --- Combined Status Detection ---

/// Determine Claude status for a sandbox session.
/// Priority: claude-session-status script > JSONL logs via SSH > pane scraping.
async fn claude_status(session_name: &str) -> (String, String) {
    // 1. Try the claude-session-status script (works for host sessions,
    //    uses both log files and terminal detection)
    if let Ok(output) = Command::new("claude-session-status")
        .arg(session_name)
        .output()
        .await
    {
        if output.status.success() {
            match String::from_utf8_lossy(&output.stdout).trim() {
                "[!]" => return ("Waiting for Input".into(), "status-input".into()),
                "[I]" => return ("Done".into(), "status-done".into()),
                "[W]" => return ("Thinking".into(), "status-thinking".into()),
                _ => {} // empty — fall through to SSH log approach
            }
        }
    }

    // 2. For sandbox sessions, SSH in and read the JSONL session logs directly
    if session_name.starts_with("sandbox/") {
        let sandbox_name = &session_name["sandbox/".len()..];
        if let Some(status) = sandbox_log_status(sandbox_name).await {
            return status;
        }
    }

    // 3. Fallback: pane content scraping
    pane_status(session_name).await
}

// --- Prompt Extraction ---

async fn session_prompt(session_name: &str) -> String {
    // For sandbox sessions, get prompt from JSONL logs via SSH
    if session_name.starts_with("sandbox/") {
        let sandbox_name = &session_name["sandbox/".len()..];
        let prompt = sandbox_log_prompt(sandbox_name).await;
        if !prompt.is_empty() {
            return prompt;
        }
    }

    // Fallback: extract from pane content
    pane_prompt(session_name).await
}

async fn pane_prompt(session_name: &str) -> String {
    let pane = format!("{}:1.2", session_name);
    let output = Command::new("tmux")
        .args(["capture-pane", "-t", &pane, "-p", "-S", "-100"])
        .output()
        .await;

    let Ok(o) = output else {
        return String::new();
    };
    if !o.status.success() {
        return String::new();
    }

    let content = String::from_utf8_lossy(&o.stdout);
    extract_prompt_from_pane(&content)
}

fn extract_prompt_from_pane(content: &str) -> String {
    let mut last_prompt_lines: Vec<String> = Vec::new();
    let mut in_prompt = false;

    for line in content.lines() {
        if let Some(text) = line.strip_prefix("> ") {
            if !in_prompt {
                last_prompt_lines.clear();
                in_prompt = true;
            }
            last_prompt_lines.push(text.to_string());
        } else if line == ">" {
            continue;
        } else {
            in_prompt = false;
        }
    }

    let mut prompt = last_prompt_lines.join(" ");
    if prompt.len() > 300 {
        prompt.truncate(300);
        prompt.push_str("...");
    }
    prompt
}

// --- Per-Project Git Status ---

/// Get the HEAD commit SHA for a local host project.
async fn host_project_head(project_name: &str) -> String {
    let projects_dir =
        PathBuf::from(std::env::var("HOME").unwrap_or_else(|_| "/root".into())).join("projects");
    let project_path = projects_dir.join(project_name);

    let output = Command::new("git")
        .args(["-C", &project_path.to_string_lossy(), "rev-parse", "--short", "HEAD"])
        .output()
        .await;

    match output {
        Ok(o) if o.status.success() => String::from_utf8_lossy(&o.stdout).trim().to_string(),
        _ => "?".into(),
    }
}

/// SSH into a sandbox and get per-project git status.
/// Returns (project_name, short_head_sha, dirty_file_count) for each project.
async fn sandbox_project_statuses(sandbox_name: &str) -> Vec<(String, String, bool)> {
    let script = concat!(
        "for d in /sandbox/*/; do ",
        "[ -d \"$d/.git\" ] || continue; ",
        "name=$(basename \"$d\"); ",
        "head=$(git -C \"$d\" rev-parse --short HEAD 2>/dev/null || echo '?'); ",
        "dirty=$(git -C \"$d\" status --porcelain 2>/dev/null | head -1); ",
        "if [ -n \"$dirty\" ]; then df=1; else df=0; fi; ",
        "echo \"$name|$head|$df\"; ",
        "done"
    );

    let output = Command::new("ssh")
        .args([
            "-o", "StrictHostKeyChecking=no",
            "-o", "UserKnownHostsFile=/dev/null",
            "-o", "GlobalKnownHostsFile=/dev/null",
            "-o", "LogLevel=ERROR",
            "-o", "ConnectTimeout=5",
            "-o",
            &format!(
                "ProxyCommand=openshell ssh-proxy --gateway-name openshell --name {}",
                sandbox_name
            ),
            &format!("sandbox@openshell-{}", sandbox_name),
            "bash", "-c", script,
        ])
        .output()
        .await;

    let Ok(o) = output else {
        return Vec::new();
    };
    if !o.status.success() {
        return Vec::new();
    }

    let stdout = String::from_utf8_lossy(&o.stdout);
    stdout
        .lines()
        .filter_map(|line| {
            let parts: Vec<&str> = line.splitn(3, '|').collect();
            if parts.len() == 3 {
                let name = parts[0].to_string();
                let head = parts[1].to_string();
                let dirty = parts[2].trim() == "1";
                Some((name, head, dirty))
            } else {
                None
            }
        })
        .collect()
}

/// Build full ProjectStatus list for a sandbox by comparing sandbox HEADs with host HEADs.
async fn build_project_statuses(sandbox_name: &str, project_names: &[String]) -> Vec<ProjectStatus> {
    let sandbox_statuses = sandbox_project_statuses(sandbox_name).await;

    let mut result = Vec::new();

    for (sb_name, sb_head, sb_dirty) in &sandbox_statuses {
        let h_head = host_project_head(sb_name).await;
        let differs = *sb_head != "?" && h_head != "?" && sb_head != &h_head;
        result.push(ProjectStatus {
            name: sb_name.clone(),
            has_uncommitted_changes: *sb_dirty,
            sandbox_head: sb_head.clone(),
            host_head: h_head,
            commits_differ: differs,
        });
    }

    // Include any projects from the metadata file that weren't found via SSH
    for pname in project_names {
        if !result.iter().any(|p| &p.name == pname) {
            result.push(ProjectStatus {
                name: pname.clone(),
                has_uncommitted_changes: false,
                sandbox_head: "?".into(),
                host_head: host_project_head(pname).await,
                commits_differ: false,
            });
        }
    }

    result
}

// --- Session Discovery ---

async fn discover_sessions() -> Vec<SandboxSession> {
    let dir = sandboxes_dir();
    let active = active_tmux_sessions().await;

    let Ok(mut entries) = tokio::fs::read_dir(&dir).await else {
        return Vec::new();
    };

    let mut sandbox_names = Vec::new();
    while let Ok(Some(entry)) = entries.next_entry().await {
        if entry.path().is_dir() {
            sandbox_names.push(entry.file_name().to_string_lossy().to_string());
        }
    }

    let mut tasks = tokio::task::JoinSet::new();

    for name in sandbox_names {
        let active = active.clone();
        let dir = dir.clone();
        tasks.spawn(async move {
            let path = dir.join(&name);

            // Only show openshell sandboxes
            let type_file = path.join("type");
            if let Ok(t) = tokio::fs::read_to_string(&type_file).await {
                if t.trim() != "openshell" {
                    return None;
                }
            }

            // Read projects
            let project_names: Vec<String> = tokio::fs::read_to_string(path.join("projects"))
                .await
                .unwrap_or_default()
                .lines()
                .filter(|l| !l.is_empty())
                .map(|l| l.to_string())
                .collect();
            let projects = project_names.join(", ");

            let session_name = format!("sandbox/{}", name);
            let tmux_active = active.contains(&session_name);

            let (status, status_class) = if tmux_active {
                claude_status(&session_name).await
            } else {
                ("No Session".into(), "status-none".into())
            };

            let prompt = if tmux_active {
                session_prompt(&session_name).await
            } else {
                String::new()
            };

            // Get per-project git status via SSH
            let project_statuses = if tmux_active {
                build_project_statuses(&name, &project_names).await
            } else {
                // For inactive sandboxes, just show project names without live status
                let mut statuses = Vec::new();
                for pname in &project_names {
                    statuses.push(ProjectStatus {
                        name: pname.clone(),
                        has_uncommitted_changes: false,
                        sandbox_head: "?".into(),
                        host_head: host_project_head(pname).await,
                        commits_differ: false,
                    });
                }
                statuses
            };

            Some(SandboxSession {
                name,
                projects,
                project_statuses,
                status,
                status_class,
                prompt,
                tmux_active,
            })
        });
    }

    let mut sessions = Vec::new();
    while let Some(Ok(result)) = tasks.join_next().await {
        if let Some(session) = result {
            sessions.push(session);
        }
    }

    sessions.sort_by(|a, b| a.name.cmp(&b.name));
    sessions
}

// --- Project Discovery ---

async fn list_projects() -> Vec<String> {
    let projects_dir =
        PathBuf::from(std::env::var("HOME").unwrap_or_else(|_| "/root".into())).join("projects");

    let Ok(mut entries) = tokio::fs::read_dir(&projects_dir).await else {
        return Vec::new();
    };

    let mut projects = Vec::new();
    while let Ok(Some(entry)) = entries.next_entry().await {
        let path = entry.path();
        if path.is_dir() && path.join(".git").exists() {
            if let Some(name) = path.file_name().and_then(|n| n.to_str()) {
                projects.push(name.to_string());
            }
        }
    }
    projects.sort();
    projects
}

// --- Handlers ---

async fn index_handler() -> impl IntoResponse {
    let (sessions, projects) = tokio::join!(discover_sessions(), list_projects());
    IndexTemplate { sessions, projects }
}

async fn sessions_handler() -> impl IntoResponse {
    let sessions = discover_sessions().await;
    SessionListTemplate { sessions }
}

async fn delete_handler(Path(name): Path<String>) -> impl IntoResponse {
    let output = Command::new("tmux-sandbox")
        .args(["delete", &name])
        .output()
        .await;

    match output {
        Ok(o) if o.status.success() => (
            StatusCode::OK,
            [("HX-Trigger", "sessionDeleted")],
            format!("Deleted sandbox '{}'", name),
        )
            .into_response(),
        Ok(o) => {
            let stderr = String::from_utf8_lossy(&o.stderr);
            (StatusCode::INTERNAL_SERVER_ERROR, format!("Failed: {}", stderr)).into_response()
        }
        Err(e) => {
            (StatusCode::INTERNAL_SERVER_ERROR, format!("Failed: {}", e)).into_response()
        }
    }
}

async fn create_handler(Json(req): Json<CreateRequest>) -> impl IntoResponse {
    if req.name.is_empty() || req.name.contains('/') || req.name.contains(' ') {
        return (StatusCode::BAD_REQUEST, "Invalid sandbox name").into_response();
    }
    if req.projects.is_empty() {
        return (StatusCode::BAD_REQUEST, "At least one project is required").into_response();
    }

    let name = req.name.clone();
    let projects = req.projects.clone();
    let prompt = req.prompt.clone();

    // Spawn creation in background — it can take minutes.
    // Calls tmux-sandbox directly with non-interactive arguments.
    tokio::spawn(async move {
        let mut args = vec![name.clone()];
        if !prompt.is_empty() {
            args.push("--prompt".into());
            args.push(prompt);
        }
        args.push("--".into());
        args.extend(projects);

        let result = Command::new("tmux-sandbox")
            .args(&args)
            .output()
            .await;

        match result {
            Ok(o) if o.status.success() => {
                eprintln!("Sandbox '{}' created successfully", name);
            }
            Ok(o) => {
                eprintln!(
                    "Sandbox '{}' creation failed: {}",
                    name,
                    String::from_utf8_lossy(&o.stderr)
                );
            }
            Err(e) => {
                eprintln!("Sandbox '{}' creation error: {}", name, e);
            }
        }
    });

    (
        StatusCode::ACCEPTED,
        [("HX-Trigger", "sandboxCreating")],
        format!("Creating sandbox '{}'...", req.name),
    )
        .into_response()
}

async fn switch_handler(Path(name): Path<String>) -> impl IntoResponse {
    let session_name = format!("sandbox/{}", name);

    let result = Command::new("tmux")
        .args(["switch-client", "-t", &session_name])
        .output()
        .await;

    match result {
        Ok(o) if o.status.success() => (
            StatusCode::OK,
            [("HX-Trigger", "sessionSwitched")],
            "Switched",
        )
            .into_response(),
        _ => (StatusCode::INTERNAL_SERVER_ERROR, "Failed to switch").into_response(),
    }
}

// --- Main ---

#[tokio::main]
async fn main() {
    let port = std::env::var("PORT").unwrap_or_else(|_| "3000".into());
    let addr = format!("127.0.0.1:{}", port);

    let app = Router::new()
        .route("/", get(index_handler))
        .route("/sessions", get(sessions_handler))
        .route("/switch/:name", post(switch_handler))
        .route("/delete/:name", axum::routing::delete(delete_handler))
        .route("/create", post(create_handler));

    println!("Sandbox Dashboard: http://{}", addr);

    let listener = tokio::net::TcpListener::bind(&addr).await.unwrap();
    axum::serve(listener, app).await.unwrap();
}
