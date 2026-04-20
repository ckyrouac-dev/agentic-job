use axum::{
    extract::Path,
    http::StatusCode,
    response::IntoResponse,
    routing::{get, post},
    Router,
};
use askama::Template;
use std::collections::HashSet;
use std::path::PathBuf;
use tokio::process::Command;

// --- Data Model ---

#[derive(Debug, Clone)]
struct SandboxSession {
    name: String,
    projects: String,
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
}

#[derive(Template)]
#[template(path = "session_list.html")]
struct SessionListTemplate {
    sessions: Vec<SandboxSession>,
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

async fn claude_status(session_name: &str) -> (String, String) {
    let output = Command::new("claude-session-status")
        .arg(session_name)
        .output()
        .await;

    match output {
        Ok(o) if o.status.success() => {
            match String::from_utf8_lossy(&o.stdout).trim() {
                "[!]" => ("Waiting for Input".into(), "status-input".into()),
                "[I]" => ("Done".into(), "status-done".into()),
                "[W]" => ("Thinking".into(), "status-thinking".into()),
                _ => pane_status(session_name).await,
            }
        }
        _ => pane_status(session_name).await,
    }
}

/// Fallback: detect Claude state directly from tmux pane content when
/// claude-session-status returns empty or fails. Mirrors the detection
/// logic in bin/claude-session-status detect_state_from_terminal().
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

    // Last 20 lines for action/execution detection
    let tail_20: String = lines.iter().rev().take(20).cloned().collect::<Vec<_>>().join("\n");

    // Last 5 lines for status indicator detection
    let tail_5: String = lines.iter().rev().take(5).cloned().collect::<Vec<_>>().join("\n");

    // 1. Permission/action prompts (highest priority)
    //    Matches: Allow?, Esc to cancel, Esc to interrupt (capital E),
    //    (Y/n), [Y/n], Press Enter, numbered choices, Select:
    if tail_20.contains("Allow?")
        || tail_20.contains("Esc to cancel")
        || tail_20.contains("Esc to interrupt")
        || tail_20.contains("(Y/n)")
        || tail_20.contains("[Y/n]")
        || tail_20.contains("Press Enter")
    {
        return ("Waiting for Input".into(), "status-input".into());
    }

    // 2. Thinking/processing indicators (last 5 lines only)
    //    (esc to interrupt) with parens = thinking hint text
    //    * or ✢ followed by … = thinking status line
    //    Braille spinner characters: ⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏
    if tail_5.contains("(esc to interrupt)")
        || tail_5.contains("⠋")
        || tail_5.contains("⠙")
        || tail_5.contains("⠹")
        || tail_5.contains("⠸")
        || tail_5.contains("⠼")
        || tail_5.contains("⠴")
        || tail_5.contains("⠦")
        || tail_5.contains("⠧")
        || tail_5.contains("⠇")
        || tail_5.contains("⠏")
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

    // 3. Tool execution indicators
    if tail_20.contains("Running") || tail_20.contains("Executing") || tail_20.contains('█') {
        return ("Thinking".into(), "status-thinking".into());
    }

    // 4. Idle prompt — ">" at start of line means Claude is waiting for input
    for line in lines.iter().rev().take(10) {
        if line.starts_with('>') {
            return ("Done".into(), "status-done".into());
        }
    }

    ("Unknown".into(), "status-unknown".into())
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
    extract_prompt(&content)
}

fn extract_prompt(content: &str) -> String {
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
            // Empty prompt line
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
            let projects = tokio::fs::read_to_string(path.join("projects"))
                .await
                .unwrap_or_default()
                .lines()
                .filter(|l| !l.is_empty())
                .collect::<Vec<_>>()
                .join(", ");

            let session_name = format!("sandbox/{}", name);
            let tmux_active = active.contains(&session_name);

            let (status, status_class) = if tmux_active {
                claude_status(&session_name).await
            } else {
                ("No Session".into(), "status-none".into())
            };

            let prompt = if tmux_active {
                pane_prompt(&session_name).await
            } else {
                String::new()
            };

            Some(SandboxSession {
                name,
                projects,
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

// --- Handlers ---

async fn index_handler() -> impl IntoResponse {
    let sessions = discover_sessions().await;
    IndexTemplate { sessions }
}

async fn sessions_handler() -> impl IntoResponse {
    let sessions = discover_sessions().await;
    SessionListTemplate { sessions }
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
        .route("/switch/:name", post(switch_handler));

    println!("Sandbox Dashboard: http://{}", addr);

    let listener = tokio::net::TcpListener::bind(&addr).await.unwrap();
    axum::serve(listener, app).await.unwrap();
}
