//! Admin API routes and WebSocket handler.
//!
//! WebSocket chat now uses AgentRunner for real LLM generation via the gateway.

use crate::SharedState;
use agn_core::*;
use axum::extract::{Path, State, Query, WebSocketUpgrade, ws::Message as WsMessage};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post, put, delete};
use axum::{Json, Router};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use tracing::{info, error};

/// Build the admin API router.
pub fn admin_router() -> Router<SharedState> {
    Router::new()
        // Conversations
        .route("/api/conversations", get(list_conversations).post(create_conversation))
        .route("/api/conversations/{id}", get(get_conversation).put(update_conversation).delete(delete_conversation))
        .route("/api/conversations/{id}/messages", post(send_message))
        .route("/api/conversations/{id}/messages/{msg_id}", delete(delete_message))
        .route("/api/conversations/{id}/group", put(update_group))
        // Config
        .route("/api/config", get(get_config).put(update_config))
        // Gateway
        .route("/api/gateway", get(get_gateway).put(update_gateway))
        .route("/api/gateway/providers", get(list_providers).post(add_provider))
        .route("/api/gateway/providers/{id}", put(update_provider).delete(delete_provider))
        .route("/api/gateway/providers/{id}/keys", post(add_keys))
        .route("/api/gateway/import", post(import_gateway))
        .route("/api/gateway/status", get(key_status))
        // Skills
        .route("/api/skills", get(list_skills).post(install_skill))
        .route("/api/skills/{name}", delete(remove_skill).put(toggle_skill))
        // Stats
        .route("/api/stats", get(get_stats))
        // Models
        .route("/api/models", get(list_models))
}

// === Conversations ===

async fn list_conversations(State(state): State<SharedState>) -> Response {
    let convs = state.storage.list();
    Json(convs).into_response()
}

async fn create_conversation(State(state): State<SharedState>, Json(body): Json<Value>) -> Response {
    let title = body.get("title").and_then(|t| t.as_str()).unwrap_or("New Chat");
    let conv = Conversation::new(title);
    state.storage.create(conv.clone());
    Json(conv).into_response()
}

async fn get_conversation(State(state): State<SharedState>, Path(id): Path<String>) -> Response {
    match state.storage.get(&id) {
        Some(c) => Json(c).into_response(),
        None => (StatusCode::NOT_FOUND, "Conversation not found").into_response(),
    }
}

async fn update_conversation(State(state): State<SharedState>, Path(id): Path<String>, Json(body): Json<Conversation>) -> Response {
    let mut conv = body;
    conv.id = id;
    conv.updated_at = chrono::Utc::now().to_rfc3339();
    state.storage.save(&conv);
    Json(conv).into_response()
}

async fn delete_conversation(State(state): State<SharedState>, Path(id): Path<String>) -> Response {
    state.storage.delete(&id);
    StatusCode::OK.into_response()
}

async fn send_message(State(state): State<SharedState>, Path(id): Path<String>, Json(body): Json<Value>) -> Response {
    let content = body.get("content").and_then(|c| c.as_str()).unwrap_or("");
    if content.is_empty() {
        return (StatusCode::BAD_REQUEST, "Empty message").into_response();
    }

    let mut conv = match state.storage.get(&id) {
        Some(c) => c,
        None => return (StatusCode::NOT_FOUND, "Conversation not found").into_response(),
    };

    // Add user message
    conv.messages.push(ChatMessage::user(content));
    conv.updated_at = chrono::Utc::now().to_rfc3339();
    state.storage.save(&conv);

    // Return the updated conversation. Actual generation happens via WebSocket.
    Json(conv).into_response()
}

async fn delete_message(State(state): State<SharedState>, Path((conv_id, msg_id)): Path<(String, String)>) -> Response {
    if let Some(mut conv) = state.storage.get(&conv_id) {
        conv.messages.retain(|m| m.id != msg_id);
        conv.updated_at = chrono::Utc::now().to_rfc3339();
        state.storage.save(&conv);
        return StatusCode::OK.into_response();
    }
    (StatusCode::NOT_FOUND, "Conversation not found").into_response()
}

async fn update_group(State(state): State<SharedState>, Path(id): Path<String>, Json(body): Json<Value>) -> Response {
    let group = body.get("group").and_then(|g| g.as_str()).unwrap_or("");
    match state.storage.update_group(&id, group) {
        Some(conv) => Json(conv).into_response(),
        None => (StatusCode::NOT_FOUND, "Not found").into_response(),
    }
}

// === Config ===

async fn get_config(State(state): State<SharedState>) -> Response {
    let cfg = state.config.read().unwrap();
    Json(cfg.clone()).into_response()
}

async fn update_config(State(state): State<SharedState>, Json(cfg): Json<AgnConfig>) -> Response {
    let mut config = state.config.write().unwrap();
    *config = cfg;
    let path = AgnConfig::config_path();
    let _ = config.save(&path);
    Json(config.clone()).into_response()
}

// === Gateway ===

async fn get_gateway(State(state): State<SharedState>) -> Response {
    let cfg = state.gateway.read_config();
    Json(cfg).into_response()
}

async fn update_gateway(State(state): State<SharedState>, Json(cfg): Json<GatewayConfig>) -> Response {
    state.gateway.reload_config(cfg.clone());
    let _ = state.gateway.save_config();
    Json(cfg).into_response()
}

async fn list_providers(State(state): State<SharedState>) -> Response {
    let cfg = state.gateway.read_config();
    Json(&cfg.providers).into_response()
}

#[derive(Deserialize)]
struct ProviderInput {
    name: String,
    base_url: String,
    protocol: Option<String>,
}

async fn add_provider(State(state): State<SharedState>, Json(body): Json<ProviderInput>) -> Response {
    let mut cfg = state.gateway.read_config();
    let provider = Provider {
        id: agn_core::new_id(),
        name: body.name,
        base_url: body.base_url,
        keys: Vec::new(),
        models: Vec::new(),
        model_allowlist_only: false,
        protocol: body.protocol.as_deref().map(Protocol::parse).unwrap_or_default(),
        aliases: Default::default(),
    };
    cfg.providers.push(provider.clone());
    state.gateway.reload_config(cfg.clone());
    let _ = state.gateway.save_config();
    Json(provider).into_response()
}

async fn update_provider(State(state): State<SharedState>, Path(id): Path<String>, Json(body): Json<Provider>) -> Response {
    let mut cfg = state.gateway.read_config();
    if let Some(p) = cfg.providers.iter_mut().find(|p| p.id == id) {
        *p = body;
        let updated = p.clone();
        state.gateway.reload_config(cfg);
        let _ = state.gateway.save_config();
        return Json(updated).into_response();
    }
    (StatusCode::NOT_FOUND, "Provider not found").into_response()
}

async fn delete_provider(State(state): State<SharedState>, Path(id): Path<String>) -> Response {
    let mut cfg = state.gateway.read_config();
    cfg.providers.retain(|p| p.id != id);
    state.gateway.reload_config(cfg);
    let _ = state.gateway.save_config();
    StatusCode::OK.into_response()
}

#[derive(Deserialize)]
struct AddKeysInput {
    keys: String,
}

async fn add_keys(State(state): State<SharedState>, Path(provider_id): Path<String>, Json(body): Json<AddKeysInput>) -> Response {
    let mut cfg = state.gateway.read_config();
    if let Some(p) = cfg.providers.iter_mut().find(|p| p.id == provider_id) {
        for line in body.keys.lines() {
            let key = line.trim();
            if !key.is_empty() {
                p.keys.push(ApiKey {
                    id: agn_core::new_id(),
                    key: key.to_string(),
                    label: String::new(),
                    cooldown_secs: None,
                    learned_cooldown: None,
                });
            }
        }
        let keys_count = p.keys.len();
        state.gateway.reload_config(cfg);
        let _ = state.gateway.save_config();
        return Json(serde_json::json!({"keys_added": keys_count})).into_response();
    }
    (StatusCode::NOT_FOUND, "Provider not found").into_response()
}

async fn import_gateway(State(state): State<SharedState>, Json(body): Json<Value>) -> Response {
    let path = body.get("path").and_then(|p| p.as_str());
    if let Some(path) = path {
        match GatewayConfig::load(std::path::Path::new(path)) {
            Ok(cfg) => {
                state.gateway.reload_config(cfg.clone());
                let _ = state.gateway.save_config();
                return Json(serde_json::json!({"success": true, "providers": cfg.providers.len()})).into_response();
            }
            Err(e) => return (StatusCode::BAD_REQUEST, format!("Import failed: {}", e)).into_response(),
        }
    }
    if let Some(cfg) = body.get("config") {
        match serde_json::from_value::<GatewayConfig>(cfg.clone()) {
            Ok(cfg) => {
                state.gateway.reload_config(cfg.clone());
                let _ = state.gateway.save_config();
                return Json(serde_json::json!({"success": true, "providers": cfg.providers.len()})).into_response();
            }
            Err(e) => return (StatusCode::BAD_REQUEST, format!("Parse failed: {}", e)).into_response(),
        }
    }
    (StatusCode::BAD_REQUEST, "No path or config provided").into_response()
}

async fn key_status(State(state): State<SharedState>) -> Response {
    let statuses = state.gateway.pool.status_list();
    Json(statuses).into_response()
}

// === Skills ===

async fn list_skills(State(state): State<SharedState>) -> Response {
    let skills = state.skills.list();
    Json(skills).into_response()
}

#[derive(Deserialize)]
struct InstallSkillInput {
    url: Option<String>,
    path: Option<String>,
}

async fn install_skill(State(state): State<SharedState>, Json(body): Json<InstallSkillInput>) -> Response {
    if let Some(url) = &body.url {
        match state.skills.install_from_github(url).await {
            Ok(name) => return Json(serde_json::json!({"success": true, "name": name})).into_response(),
            Err(e) => return (StatusCode::BAD_REQUEST, format!("Install failed: {}", e)).into_response(),
        }
    }
    if let Some(path) = &body.path {
        match state.skills.install_from_local(std::path::Path::new(path)) {
            Ok(name) => return Json(serde_json::json!({"success": true, "name": name})).into_response(),
            Err(e) => return (StatusCode::BAD_REQUEST, format!("Install failed: {}", e)).into_response(),
        }
    }
    (StatusCode::BAD_REQUEST, "No URL or path provided").into_response()
}

async fn remove_skill(State(state): State<SharedState>, Path(name): Path<String>) -> Response {
    match state.skills.remove(&name) {
        Ok(_) => StatusCode::OK.into_response(),
        Err(e) => (StatusCode::NOT_FOUND, e.to_string()).into_response(),
    }
}

async fn toggle_skill(State(state): State<SharedState>, Path(name): Path<String>, Json(body): Json<Value>) -> Response {
    let enabled = body.get("enabled").and_then(|e| e.as_bool()).unwrap_or(true);
    match state.skills.toggle(&name, enabled) {
        Ok(_) => StatusCode::OK.into_response(),
        Err(e) => (StatusCode::NOT_FOUND, e.to_string()).into_response(),
    }
}

// === Stats ===

async fn get_stats(State(state): State<SharedState>) -> Response {
    let stats = state.gateway.stats.snapshot();
    Json(stats).into_response()
}

// === Models ===

async fn list_models(State(state): State<SharedState>) -> Response {
    let cfg = state.gateway.read_config();
    let models: Vec<Value> = cfg.providers.iter().flat_map(|p| {
        p.models.iter().filter(|m| m.enabled).map(|m| {
            serde_json::json!({
                "id": m.id,
                "provider": p.name,
                "context_length": m.context_length,
                "supports_images": m.supports_images,
            })
        })
    }).collect();
    Json(serde_json::json!({"models": models})).into_response()
}

// === WebSocket ===

pub async fn ws_handler(
    ws: WebSocketUpgrade,
    State(state): State<SharedState>,
) -> Response {
    ws.on_upgrade(move |socket| handle_ws(socket, state))
}

async fn handle_ws(mut socket: axum::extract::ws::WebSocket, state: SharedState) {
    use futures_util::SinkExt;

    info!("WebSocket connected");

    while let Some(Ok(msg)) = socket.recv().await {
        match msg {
            WsMessage::Text(text) => {
                if let Ok(req) = serde_json::from_str::<Value>(&text) {
                    let msg_type = req.get("type").and_then(|t| t.as_str()).unwrap_or("");

                    match msg_type {
                        "chat" => {
                            let conv_id = req.get("conversation_id").and_then(|c| c.as_str()).unwrap_or("").to_string();
                            let content = req.get("content").and_then(|c| c.as_str()).unwrap_or("").to_string();
                            let model = req.get("model").and_then(|m| m.as_str());

                            // Load conversation from storage
                            let mut conv = match state.storage.get(&conv_id) {
                                Some(c) => c,
                                None => {
                                    let _ = socket.send(WsMessage::Text(
                                        serde_json::json!({"type": "error", "message": "Conversation not found"}).to_string().into()
                                    )).await;
                                    continue;
                                }
                            };

                            // Add user message
                            conv.messages.push(ChatMessage::user(&content));
                            conv.updated_at = chrono::Utc::now().to_rfc3339();
                            state.storage.save(&conv);

                            // Send acknowledgment
                            let _ = socket.send(WsMessage::Text(
                                serde_json::json!({"type": "status", "state": "generating", "message": "正在生成回复..."}).to_string().into()
                            )).await;

                            // Build AgentRunner
                            let config = state.config.read().unwrap().clone();
                            let mut agent_settings = config.agent.clone();

                            // Override model if specified in the WS message
                            if let Some(m) = model {
                                if !m.is_empty() {
                                    agent_settings.selected_model = m.to_string();
                                }
                            }

                            // If no model configured, send error
                            if agent_settings.selected_model.is_empty() {
                                let _ = socket.send(WsMessage::Text(
                                    serde_json::json!({"type": "error", "message": "No model configured. Please set a model in settings."}).to_string().into()
                                )).await;
                                continue;
                            }

                            let tool_executor = agn_agent::tools::ToolExecutor::new(PermissionLevel::FullAccess);
                            let gateway_url = format!("http://127.0.0.1:{}", config.server.api_port);

                            let runner = agn_agent::runner::AgentRunner::new(
                                agent_settings,
                                tool_executor,
                                state.skills.clone(),
                                gateway_url,
                            );

                            // Run the agent loop with event streaming
                            let (event_tx, mut event_rx) = tokio::sync::mpsc::unbounded_channel();

                            let conv_clone = conv.clone();
                            let runner_handle = tokio::spawn(async move {
                                let mut conv = conv_clone;
                                match runner.run(&mut conv, event_tx).await {
                                    Ok(_) => Ok(conv),
                                    Err(e) => {
                                        error!("Agent runner error: {}", e);
                                        Err(e)
                                    }
                                }
                            });

                            // Stream events to WebSocket
                            while let Some(event) = event_rx.recv().await {
                                let ws_msg = match &event {
                                    agn_agent::runner::AgentEvent::TextChunk(text) => {
                                        serde_json::json!({"type": "text_chunk", "content": text}).to_string()
                                    }
                                    agn_agent::runner::AgentEvent::ToolCall(tc) => {
                                        serde_json::json!({"type": "tool_call", "name": tc.name, "arguments": tc.arguments}).to_string()
                                    }
                                    agn_agent::runner::AgentEvent::ToolResult(id, result) => {
                                        serde_json::json!({"type": "tool_result", "id": id, "success": result.success, "output": result.output}).to_string()
                                    }
                                    agn_agent::runner::AgentEvent::FileWrite(info) => {
                                        serde_json::json!({"type": "file_write", "info": info}).to_string()
                                    }
                                    agn_agent::runner::AgentEvent::Status(status) => {
                                        serde_json::json!({"type": "status", "state": status.state, "message": status.message}).to_string()
                                    }
                                    agn_agent::runner::AgentEvent::Done { content, usage, tool_calls } => {
                                        // Save the updated conversation
                                        // The runner already pushed assistant message into conv
                                        let mut conv = match state.storage.get(&conv_id) {
                                            Some(c) => c,
                                            None => continue,
                                        };

                                        // The runner modified conv in-place, but we need to
                                        // reconstruct from the runner handle result.
                                        // For now, add assistant message manually if not already present
                                        let already_has = conv.messages.iter().any(|m| {
                                            m.role == MessageRole::Assistant && m.content == *content
                                        });
                                        if !already_has && !content.is_empty() {
                                            let mut msg = ChatMessage::assistant(content);
                                            msg.usage = usage.clone();
                                            conv.messages.push(msg);
                                            conv.updated_at = chrono::Utc::now().to_rfc3339();
                                            state.storage.save(&conv);
                                        }

                                        serde_json::json!({
                                            "type": "done",
                                            "content": content,
                                            "usage": usage,
                                            "tool_calls": tool_calls,
                                        }).to_string()
                                    }
                                    agn_agent::runner::AgentEvent::Error(msg) => {
                                        serde_json::json!({"type": "error", "message": msg}).to_string()
                                    }
                                };

                                let _ = socket.send(WsMessage::Text(ws_msg.into())).await;
                            }

                            // Wait for the runner to finish and get the updated conversation
                            match runner_handle.await {
                                Ok(Ok(updated_conv)) => {
                                    state.storage.save(&updated_conv);
                                }
                                Ok(Err(e)) => {
                                    let _ = socket.send(WsMessage::Text(
                                        serde_json::json!({"type": "error", "message": format!("{}", e)}).to_string().into()
                                    )).await;
                                }
                                Err(e) => {
                                    let _ = socket.send(WsMessage::Text(
                                        serde_json::json!({"type": "error", "message": format!("Task failed: {}", e)}).to_string().into()
                                    )).await;
                                }
                            }
                        }
                        "ping" => {
                            let _ = socket.send(WsMessage::Text(
                                serde_json::json!({"type": "pong"}).to_string().into()
                            )).await;
                        }
                        _ => {}
                    }
                }
            }
            WsMessage::Close(_) => {
                info!("WebSocket closed");
                break;
            }
            _ => {}
        }
    }
}