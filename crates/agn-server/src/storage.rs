//! Conversation persistence — stores conversations as JSON files on disk.
//!
//! Each conversation is stored as a separate JSON file in `conversations/` under the data dir.
//! This ensures conversations survive server restarts.

use agn_core::Conversation;
use std::path::{Path, PathBuf};
use std::sync::RwLock;
use tracing::{info, warn, error};

/// Thread-safe conversation storage backed by filesystem.
pub struct ConversationStorage {
    /// Directory where conversation JSON files are stored.
    conv_dir: PathBuf,
    /// In-memory cache of conversation metadata (id, title, group, timestamps).
    /// Full message data is loaded on demand.
    cache: RwLock<Vec<Conversation>>,
}

impl ConversationStorage {
    /// Create a new storage instance, loading existing conversations from disk.
    pub fn new(data_dir: &Path) -> Self {
        let conv_dir = data_dir.join("conversations");
        if !conv_dir.exists() {
            let _ = std::fs::create_dir_all(&conv_dir);
        }

        let mut cache = Vec::new();
        // Load all conversations from disk on startup
        if let Ok(entries) = std::fs::read_dir(&conv_dir) {
            for entry in entries.flatten() {
                let path = entry.path();
                if path.extension().map_or(false, |e| e == "json") {
                    if let Ok(data) = std::fs::read_to_string(&path) {
                        match serde_json::from_str::<Conversation>(&data) {
                            Ok(conv) => cache.push(conv),
                            Err(e) => warn!("Failed to parse conversation {}: {}", path.display(), e),
                        }
                    }
                }
            }
        }
        // Sort by updated_at descending
        cache.sort_by(|a, b| b.updated_at.cmp(&a.updated_at));

        info!("Loaded {} conversations from {}", cache.len(), conv_dir.display());

        Self {
            conv_dir,
            cache: RwLock::new(cache),
        }
    }

    /// List all conversations (metadata only, no messages for large ones).
    /// Returns full conversation objects but with messages potentially truncated
    /// for list view. The Flutter client only needs id/title/group/timestamps for the list.
    pub fn list(&self) -> Vec<Conversation> {
        let cache = self.cache.read().unwrap();
        // Return conversations without messages for the list view
        cache.iter().map(|c| {
            let mut c = c.clone();
            // Keep only last few messages for preview
            if c.messages.len() > 3 {
                c.messages = c.messages[c.messages.len()-3..].to_vec();
            }
            c.clone()
        }).collect()
    }

    /// Get a single conversation by ID (with full message history).
    pub fn get(&self, id: &str) -> Option<Conversation> {
        // Try cache first
        {
            let cache = self.cache.read().unwrap();
            if let Some(c) = cache.iter().find(|c| c.id == id) {
                return Some(c.clone());
            }
        }
        // Fallback: load from disk
        let path = self.conv_dir.join(format!("{}.json", id));
        if path.exists() {
            if let Ok(data) = std::fs::read_to_string(&path) {
                if let Ok(conv) = serde_json::from_str::<Conversation>(&data) {
                    return Some(conv);
                }
            }
        }
        None
    }

    /// Save a conversation (upsert). Writes to disk and updates cache.
    pub fn save(&self, conv: &Conversation) {
        let path = self.conv_dir.join(format!("{}.json", conv.id));
        match serde_json::to_string_pretty(conv) {
            Ok(data) => {
                if let Err(e) = std::fs::write(&path, data) {
                    error!("Failed to save conversation {}: {}", conv.id, e);
                }
            }
            Err(e) => error!("Failed to serialize conversation {}: {}", conv.id, e),
        }

        // Update cache
        let mut cache = self.cache.write().unwrap();
        if let Some(existing) = cache.iter_mut().find(|c| c.id == conv.id) {
            *existing = conv.clone();
        } else {
            cache.push(conv.clone());
        }
        // Re-sort
        cache.sort_by(|a, b| b.updated_at.cmp(&a.updated_at));
    }

    /// Create a new conversation.
    pub fn create(&self, conv: Conversation) -> Conversation {
        self.save(&conv);
        conv
    }

    /// Delete a conversation by ID.
    pub fn delete(&self, id: &str) -> bool {
        let path = self.conv_dir.join(format!("{}.json", id));
        let mut deleted = false;
        if path.exists() {
            deleted = std::fs::remove_file(&path).is_ok();
        }

        let mut cache = self.cache.write().unwrap();
        cache.retain(|c| c.id != id);
        deleted || cache.is_empty() // return true if no error
    }

    /// Update the group of a conversation.
    pub fn update_group(&self, id: &str, group: &str) -> Option<Conversation> {
        let mut cache = self.cache.write().unwrap();
        if let Some(conv) = cache.iter_mut().find(|c| c.id == id) {
            conv.group = group.to_string();
            conv.updated_at = chrono::Utc::now().to_rfc3339();
            let conv = conv.clone();
            drop(cache);
            self.save(&conv);
            return Some(conv);
        }
        None
    }
}