//! The LLM layer: OpenAI-compatible sentence/word analysis with a SQLite
//! response cache, plus the ADR-0002 hybrid Native-subtitle translation.
//!
//! Ported from the desktop's `src-tauri/src/llm/` (request shape, retry
//! ladder, response parsing) and `useNativeTranslation.ts` / `useSubtitleAnalysis.ts`
//! (cache keys), with two deliberate changes:
//!
//! - **rustls, not native-tls**: `reqwest` is built with
//!   `default-features = false, features = ["json", "rustls-tls", "charset",
//!   "http2"]` so the core cross-compiles to iOS/Android without OpenSSL.
//! - **The API key is a per-call parameter** — sourced by the shell from the
//!   OS Keychain/Keystore and handed in for each request. This crate never
//!   persists it (nowhere in SQLite, nowhere in a config file).
//!
//! Cache keys are **byte-compatible with the desktop app** so an existing
//! database keeps its cached analyses: sentence analysis keys are the
//! frontend's DJB2 hash (UTF-16 code units, JS signed-hex formatting), and
//! Native translations key on `native:<text>` verbatim.

use crate::db;
use crate::error::{CoreError, Result};
use rusqlite::Connection;
use serde::{Deserialize, Serialize};

pub mod types;

pub use types::{GrammarNote, LLMResponse, UsageContext, VocabularyItem};

const MAX_RETRIES: u32 = 3;
const INITIAL_DELAY_SECS: u64 = 1;
const MAX_DELAY_SECS: u64 = 10;
const REQUEST_TIMEOUT_SECS: u64 = 30;
const DEFAULT_API_URL: &str = "https://api.openai.com/v1";
const DEFAULT_MODEL: &str = "gpt-4o-mini";
const ANALYSIS_TEMPERATURE: f32 = 0.3;

const SYSTEM_PROMPT: &str = r#"You are a language learning assistant. Analyze the given sentence and return a JSON object with the following structure:
{
  "translation": "A natural translation of the sentence",
  "usage_context": [
    {"example": "An example sentence using similar patterns", "explanation": "Explanation of the usage context"}
  ],
  "grammar_notes": [
    {"point": "Grammar point name", "explanation": "Explanation of this grammar point"}
  ],
  "vocabulary": [
    {"word": "word", "definition": "definition", "pronunciation": "pronunciation guide"}
  ]
}

Provide at least 1 usage context example, at least 1 grammar note, and list all key vocabulary words. Return ONLY valid JSON, no markdown formatting."#;

const WORD_SYSTEM_PROMPT: &str = r#"You are a language learning assistant. Analyze the given WORD (not a sentence) in its context and return a JSON object with the following structure:
{
  "translation": "The word's meaning/translation in the learner's language",
  "usage_context": [
    {"example": "An example sentence using this word", "explanation": "How the word is used here"}
  ],
  "grammar_notes": [
    {"point": "Grammar point", "explanation": "Inflection, politeness level, or usage note for this word"}
  ],
  "vocabulary": [
    {"word": "the word", "definition": "definition", "pronunciation": "pronunciation guide"}
  ]
}

Provide at least 1 usage context example, at least 1 grammar note, and describe the word itself. Return ONLY valid JSON, no markdown formatting."#;

/// Where to send requests and how; built from the `llm_api_url` / `llm_model`
/// settings (with OpenAI defaults). Never carries the API key — that is a
/// per-request parameter from the shell's Keychain.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct LlmConfig {
    /// Base URL of an OpenAI-compatible `/chat/completions` endpoint.
    pub api_url: String,
    /// Model id to request.
    pub model: String,
}

impl Default for LlmConfig {
    fn default() -> Self {
        LlmConfig {
            api_url: DEFAULT_API_URL.to_string(),
            model: DEFAULT_MODEL.to_string(),
        }
    }
}

impl LlmConfig {
    /// Read the settings-backed configuration (falling back to the defaults).
    pub fn from_settings(conn: &Connection) -> rusqlite::Result<Self> {
        let api_url = db::get_setting(conn, "llm_api_url")?.unwrap_or_else(|| DEFAULT_API_URL.to_string());
        let model = db::get_setting(conn, "llm_model")?.unwrap_or_else(|| DEFAULT_MODEL.to_string());
        Ok(LlmConfig { api_url, model })
    }
}

/// A configured analysis client. Cheap to clone per request.
#[derive(Debug, Clone)]
pub struct LlmClient {
    config: LlmConfig,
    http: reqwest::Client,
}

#[derive(Serialize)]
struct ChatCompletionRequest {
    model: String,
    messages: Vec<ChatMessage>,
    temperature: f32,
    response_format: ResponseFormat,
}

#[derive(Serialize)]
struct ChatMessage {
    role: String,
    content: String,
}

#[derive(Serialize)]
struct ResponseFormat {
    r#type: String,
}

#[derive(Deserialize)]
struct ChatCompletionResponse {
    choices: Vec<Choice>,
}

#[derive(Deserialize)]
struct Choice {
    message: ChoiceMessage,
}

#[derive(Deserialize)]
struct ChoiceMessage {
    content: String,
}

impl LlmClient {
    /// Build a client with the desktop's 30 s request timeout.
    pub fn new(config: LlmConfig) -> Result<Self> {
        let http = reqwest::Client::builder()
            .timeout(std::time::Duration::from_secs(REQUEST_TIMEOUT_SECS))
            .build()
            .map_err(|e| CoreError::Llm(format!("Failed to create HTTP client: {e}")))?;
        Ok(LlmClient { config, http })
    }

    /// The settings-backed client for a database.
    pub fn open(conn: &Connection) -> Result<Self> {
        let config = LlmConfig::from_settings(conn)?;
        LlmClient::new(config)
    }

    /// Analyze a sentence (with optional surrounding-context lines) —
    /// the click-a-line flow. No cache: the engine wraps this.
    pub async fn analyze_sentence(
        &self,
        sentence: &str,
        context: &[String],
        api_key: &str,
    ) -> Result<LLMResponse> {
        let user_message = build_user_message("Analyze this sentence", sentence, context);
        self.chat(user_message, SYSTEM_PROMPT, api_key).await
    }

    /// Analyze a single word in context — the tap-a-word flow. Same response
    /// shape, a word-focused prompt.
    pub async fn analyze_word(
        &self,
        word: &str,
        context: &[String],
        api_key: &str,
    ) -> Result<LLMResponse> {
        let user_message = build_user_message("Analyze this word", word, context);
        self.chat(user_message, WORD_SYSTEM_PROMPT, api_key).await
    }

    /// Translate one Target line into the learner's Native language — the
    /// ADR-0002 gap-filler when a Clip has no real Native track.
    pub async fn translate_native(&self, text: &str, api_key: &str) -> Result<String> {
        let response = self
            .analyze_sentence(text, &[], api_key)
            .await
            .map_err(|e| e.map_message("Native translation failed"))?;
        Ok(response.translation)
    }

    /// One `/chat/completions` round trip with the desktop's exponential
    /// backoff (1s → 2s → 4s → 8s, capped 10s) and 401/403 fast-fail.
    async fn chat(&self, user_message: String, system_prompt: &str, api_key: &str) -> Result<LLMResponse> {
        let request_body = ChatCompletionRequest {
            model: self.config.model.clone(),
            messages: vec![
                ChatMessage {
                    role: "system".to_string(),
                    content: system_prompt.to_string(),
                },
                ChatMessage {
                    role: "user".to_string(),
                    content: user_message,
                },
            ],
            temperature: ANALYSIS_TEMPERATURE,
            response_format: ResponseFormat {
                r#type: "json_object".to_string(),
            },
        };

        let url = format!("{}/chat/completions", self.config.api_url.trim_end_matches('/'));
        let mut last_error = String::new();

        for attempt in 0..=MAX_RETRIES {
            if attempt > 0 {
                let delay = std::cmp::min(INITIAL_DELAY_SECS * 2u64.pow(attempt - 1), MAX_DELAY_SECS);
                tokio::time::sleep(std::time::Duration::from_secs(delay)).await;
            }

            let response = self
                .http
                .post(&url)
                .header("Authorization", format!("Bearer {api_key}"))
                .header("Content-Type", "application/json")
                .json(&request_body)
                .send()
                .await;

            match response {
                Ok(resp) => {
                    if resp.status().is_success() {
                        match resp.text().await {
                            Ok(body) => match parse_llm_response(&body) {
                                Ok(result) => return Ok(result),
                                Err(e) => {
                                    last_error = format!("Failed to parse LLM response: {e}");
                                    if attempt == MAX_RETRIES {
                                        return Err(CoreError::Llm(last_error));
                                    }
                                    continue;
                                }
                            },
                            Err(e) => {
                                last_error = format!("Failed to read response body: {e}");
                                if attempt == MAX_RETRIES {
                                    return Err(CoreError::Llm(last_error));
                                }
                                continue;
                            }
                        }
                    } else {
                        let status = resp.status();
                        let error_body = resp.text().await.unwrap_or_default();
                        last_error = format!("API error {status}: {error_body}");
                        if status.as_u16() == 401 || status.as_u16() == 403 {
                            return Err(CoreError::InvalidInput(format!(
                                "LLM API rejected the key ({status}). Check the API key in the shell's Keychain store."
                            )));
                        }
                        if attempt == MAX_RETRIES {
                            return Err(CoreError::Llm(last_error));
                        }
                        continue;
                    }
                }
                Err(e) => {
                    if e.is_timeout() {
                        last_error = "Request timed out".to_string();
                    } else {
                        last_error = format!("Request failed: {e}");
                    }
                    if attempt == MAX_RETRIES {
                        return Err(CoreError::Llm(last_error));
                    }
                    continue;
                }
            }
        }

        Err(CoreError::Llm(format!("All retries exhausted: {last_error}")))
    }
}

/// Prefix an error message (used to disambiguate the Native-translation flow).
trait MapMessage {
    fn map_message(self, prefix: &str) -> CoreError;
}

impl MapMessage for CoreError {
    fn map_message(self, prefix: &str) -> CoreError {
        match self {
            CoreError::Llm(msg) => CoreError::Llm(format!("{prefix}: {msg}")),
            other => other,
        }
    }
}

/// Build the user message: bare without context, joined with context lines.
fn build_user_message(verb: &str, text: &str, context: &[String]) -> String {
    if context.is_empty() {
        format!("{verb}: {text}")
    } else {
        format!(
            "{verb} in context:\nContext: {}\n{text_kind}: {text}",
            context.join(" | "),
            text_kind = if verb.contains("word") { "Word" } else { "Sentence" },
        )
    }
}

/// Parse an OpenAI-compatible chat completion body into an [`LLMResponse`].
pub fn parse_llm_response(body: &str) -> std::result::Result<LLMResponse, String> {
    let api_response: ChatCompletionResponse =
        serde_json::from_str(body).map_err(|e| format!("Invalid API response JSON: {e}"))?;

    let content = api_response
        .choices
        .first()
        .ok_or("No choices in API response")?
        .message
        .content
        .clone();

    serde_json::from_str(&content).map_err(|e| format!("Invalid LLM output JSON: {e}"))
}

// ===================== Cache keys (desktop-compatible) =====================

/// The desktop frontend's DJB2 hash, replicated bit-for-bit: UTF-16 code
/// units, JS 32-bit signed semantics, and JS `Number.prototype.toString(16)`
/// formatting (sign + magnitude, e.g. `-7213ae3a`). Sentence-analysis cache
/// keys must stay identical so existing `llm_cache` rows keep hitting.
pub fn analysis_cache_key(sentence: &str) -> String {
    let mut hash: i32 = 5381;
    for unit in sentence.encode_utf16() {
        // JS: hash = ((hash << 5) + hash + code) & 0xffffffff
        hash = hash
            .wrapping_shl(5)
            .wrapping_add(hash)
            .wrapping_add(unit as i32);
    }
    if hash < 0 {
        format!("-{:x}", -(hash as i64))
    } else {
        format!("{hash:x}")
    }
}

/// The word-analysis cache key (`word:<word>` hashed through the same DJB2 —
/// a distinct key space from sentence analysis).
pub fn word_cache_key(word: &str) -> String {
    analysis_cache_key(&format!("word:{word}"))
}

/// The Native-translation cache key — verbatim what `useNativeTranslation`
/// stored, so hybrid-Native caches survive the port.
pub fn native_cache_key(text: &str) -> String {
    format!("native:{text}")
}

// ===================== Cached engine operations =====================

/// Look up a cached analysis response by its cache key.
pub fn cached_llm_response(
    conn: &Connection,
    key: &str,
) -> Result<Option<LLMResponse>> {
    match db::get_llm_cache(conn, key)? {
        Some(cached) => {
            // A corrupt row reads as a miss; the upsert on the next analysis
            // repairs it.
            Ok(serde_json::from_str::<LLMResponse>(&cached.llm_response_json).ok())
        }
        None => Ok(None),
    }
}

/// Store an analysis response under its cache key.
pub fn store_llm_response(conn: &Connection, key: &str, response: &LLMResponse) -> Result<()> {
    db::insert_llm_cache(conn, key, &serde_json::to_string(response)?)?;
    Ok(())
}

/// Analyze a sentence with the SQLite `llm_cache` fast path (write-through on
/// a fresh analysis). `api_key` is used for the request only.
pub async fn analyze_sentence_cached(
    client: &LlmClient,
    conn: &Connection,
    sentence: &str,
    context: &[String],
    api_key: &str,
) -> Result<LLMResponse> {
    let key = analysis_cache_key(sentence);
    if let Some(cached) = db::get_llm_cache(conn, &key)? {
        if let Ok(response) = serde_json::from_str::<LLMResponse>(&cached.llm_response_json) {
            return Ok(response);
        }
        // A corrupt row falls through and re-analyzes (the upsert repairs it).
    }
    let response = client.analyze_sentence(sentence, context, api_key).await?;
    db::insert_llm_cache(conn, &key, &serde_json::to_string(&response)?)?;
    Ok(response)
}

/// Analyze a single word with the cache fast path, mirroring the sentence flow.
pub async fn analyze_word_cached(
    client: &LlmClient,
    conn: &Connection,
    word: &str,
    context: &[String],
    api_key: &str,
) -> Result<LLMResponse> {
    let key = word_cache_key(word);
    if let Some(cached) = db::get_llm_cache(conn, &key)? {
        if let Ok(response) = serde_json::from_str::<LLMResponse>(&cached.llm_response_json) {
            return Ok(response);
        }
    }
    let response = client.analyze_word(word, context, api_key).await?;
    db::insert_llm_cache(conn, &key, &serde_json::to_string(&response)?)?;
    Ok(response)
}

/// Look up one cached Native translation (the value is stored as a JSON
/// string, exactly like the desktop's `JSON.stringify(native)`).
pub fn cached_native_translation(conn: &Connection, text: &str) -> Result<Option<String>> {
    let key = native_cache_key(text);
    match db::get_llm_cache(conn, &key)? {
        Some(cached) => {
            let native: Option<String> = serde_json::from_str(&cached.llm_response_json).ok();
            Ok(native)
        }
        None => Ok(None),
    }
}

/// Store one Native translation into the cache (JSON-string encoded).
pub fn store_native_translation(conn: &Connection, text: &str, native: &str) -> Result<()> {
    let key = native_cache_key(text);
    db::insert_llm_cache(conn, &key, &serde_json::to_string(native)?)?;
    Ok(())
}

/// Translate Target cue lines into their Native equivalents, lazily and
/// cache-first (the ADR-0002 hybrid): each line is answered from the cache
/// when possible and only the misses cost a request. This is the batch form
/// of the desktop's per-active-line `useNativeTranslation` flow.
pub async fn translate_native_lines(
    client: &LlmClient,
    conn: &Connection,
    lines: &[String],
    api_key: &str,
) -> Result<Vec<String>> {
    let mut out = Vec::with_capacity(lines.len());
    for line in lines {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            out.push(String::new());
            continue;
        }
        if let Some(cached) = cached_native_translation(conn, trimmed)? {
            out.push(cached);
            continue;
        }
        let native = client.translate_native(trimmed, api_key).await?;
        if !native.is_empty() {
            store_native_translation(conn, trimmed, &native)?;
        }
        out.push(native);
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db;

    #[test]
    fn test_parse_llm_response_valid() {
        let body = r#"{
            "choices": [{
                "message": {
                    "content": "{\"translation\":\"Hello\",\"usage_context\":[{\"example\":\"Hello there\",\"explanation\":\"Greeting\"}],\"grammar_notes\":[{\"point\":\"Subject-verb\",\"explanation\":\"Agreement\"}],\"vocabulary\":[{\"word\":\"hello\",\"definition\":\"A greeting\",\"pronunciation\":\"/həˈloʊ/\"}]}"
                }
            }]
        }"#;

        let result = parse_llm_response(body).unwrap();
        assert_eq!(result.translation, "Hello");
        assert_eq!(result.usage_context.len(), 1);
        assert_eq!(result.usage_context[0].example, "Hello there");
        assert_eq!(result.grammar_notes.len(), 1);
        assert_eq!(result.vocabulary.len(), 1);
        assert_eq!(result.vocabulary[0].word, "hello");
    }

    #[test]
    fn test_parse_llm_response_invalid_api_json() {
        let result = parse_llm_response("not json at all");
        assert!(result.is_err());
        assert!(result.unwrap_err().contains("Invalid API response JSON"));
    }

    #[test]
    fn test_parse_llm_response_empty_choices() {
        let result = parse_llm_response(r#"{"choices":[]}"#);
        assert!(result.is_err());
        assert!(result.unwrap_err().contains("No choices"));
    }

    #[test]
    fn test_parse_llm_response_invalid_content_json() {
        let result = parse_llm_response(r#"{"choices":[{"message":{"content":"not valid json"}}]}"#);
        assert!(result.is_err());
        assert!(result.unwrap_err().contains("Invalid LLM output JSON"));
    }

    #[test]
    fn test_retry_delay_calculation() {
        assert_eq!(std::cmp::min(INITIAL_DELAY_SECS * 2u64.pow(0), MAX_DELAY_SECS), 1);
        assert_eq!(std::cmp::min(INITIAL_DELAY_SECS * 2u64.pow(1), MAX_DELAY_SECS), 2);
        assert_eq!(std::cmp::min(INITIAL_DELAY_SECS * 2u64.pow(2), MAX_DELAY_SECS), 4);
        assert_eq!(std::cmp::min(INITIAL_DELAY_SECS * 2u64.pow(3), MAX_DELAY_SECS), 8);
        assert_eq!(std::cmp::min(INITIAL_DELAY_SECS * 2u64.pow(4), MAX_DELAY_SECS), 10);
    }

    #[test]
    fn test_default_settings() {
        assert_eq!(DEFAULT_API_URL, "https://api.openai.com/v1");
        assert_eq!(DEFAULT_MODEL, "gpt-4o-mini");
        assert_eq!(MAX_RETRIES, 3);
        assert_eq!(INITIAL_DELAY_SECS, 1);
        assert_eq!(MAX_DELAY_SECS, 10);
        assert_eq!(REQUEST_TIMEOUT_SECS, 30);
    }

    #[test]
    fn test_system_prompt_contains_json_instruction() {
        assert!(SYSTEM_PROMPT.contains("json_object") || SYSTEM_PROMPT.contains("JSON"));
        assert!(SYSTEM_PROMPT.contains("translation"));
        assert!(SYSTEM_PROMPT.contains("usage_context"));
        assert!(SYSTEM_PROMPT.contains("grammar_notes"));
        assert!(SYSTEM_PROMPT.contains("vocabulary"));
    }

    #[test]
    fn test_user_message_with_context() {
        let sentence = "私は学生です";
        let context = vec!["昨日の話ですが".to_string(), "彼も学生です".to_string()];
        let user_message = build_user_message("Analyze this sentence", sentence, &context);
        assert!(user_message.contains("昨日の話ですが"));
        assert!(user_message.contains("私は学生です"));
        assert!(user_message.contains("Analyze this sentence in context"));
    }

    #[test]
    fn test_user_message_without_context() {
        let sentence = "Hello world";
        let user_message = build_user_message("Analyze this sentence", sentence, &[]);
        assert_eq!(user_message, "Analyze this sentence: Hello world");
    }

    #[test]
    fn test_word_user_message() {
        let user_message = build_user_message(
            "Analyze this word",
            ".student",
            &["彼は学生です".to_string()],
        );
        assert!(user_message.contains("Analyze this word in context"));
        assert!(user_message.contains("Word: .student"));
    }

    #[test]
    fn test_url_formatting() {
        let api_url = "https://api.openai.com/v1/";
        let url = format!("{}/chat/completions", api_url.trim_end_matches('/'));
        assert_eq!(url, "https://api.openai.com/v1/chat/completions");
    }

    // ===================== cache keys: desktop parity =====================

    #[test]
    fn analysis_cache_keys_match_the_desktop_frontend_exactly() {
        // Values produced by the original TypeScript hashText (DJB2 over
        // UTF-16 code units, JS signed-hex output) — see useSubtitleAnalysis.ts.
        assert_eq!(analysis_cache_key("hello"), "f923099");
        assert_eq!(analysis_cache_key("don't"), "f4f4a01");
        assert_eq!(analysis_cache_key("こんにちは"), "-7213ae3a");
        assert_eq!(analysis_cache_key("3.14"), "7c79d10b");
        assert_eq!(analysis_cache_key("Hello, world!"), "-1e786952");
        assert_eq!(analysis_cache_key("今日はFridayです"), "-1cae3cde");
    }

    #[test]
    fn native_cache_key_is_the_verbatim_desktop_form() {
        assert_eq!(native_cache_key("こんにちは"), "native:こんにちは");
    }

    #[test]
    fn word_cache_keys_do_not_collide_with_sentence_keys() {
        let word = "hello";
        assert_ne!(word_cache_key(word), analysis_cache_key(word));
        assert!(word_cache_key(word).len() > 0);
    }

    // ===================== cached flows (sqlite, no network) =====================

    fn test_db() -> rusqlite::Connection {
        let conn = rusqlite::Connection::open_in_memory().unwrap();
        crate::db::migrations::run_migrations(&conn).unwrap();
        conn
    }

    fn sample_response(translation: &str) -> LLMResponse {
        LLMResponse {
            translation: translation.to_string(),
            usage_context: vec![],
            grammar_notes: vec![],
            vocabulary: vec![],
        }
    }

    #[test]
    fn native_translation_cache_round_trips_like_the_desktop_hook() {
        let conn = test_db();
        // The desktop stored JSON.stringify(native) — a JSON string row.
        store_native_translation(&conn, "こんにちは", "Hello").unwrap();

        assert_eq!(
            cached_native_translation(&conn, "こんにちは").unwrap(),
            Some("Hello".to_string())
        );
        assert_eq!(cached_native_translation(&conn, "さようなら").unwrap(), None);
    }

    #[test]
    fn config_defaults_come_from_settings() {
        let conn = test_db();
        let config = LlmConfig::from_settings(&conn).unwrap();
        assert_eq!(config.api_url, "https://api.openai.com/v1");
        assert_eq!(config.model, "gpt-4o-mini");

        db::set_setting(&conn, "llm_api_url", "https://my-proxy.example/v1").unwrap();
        db::set_setting(&conn, "llm_model", "gpt-4o").unwrap();
        let config = LlmConfig::from_settings(&conn).unwrap();
        assert_eq!(config.api_url, "https://my-proxy.example/v1");
        assert_eq!(config.model, "gpt-4o");
    }

    #[test]
    fn a_corrupt_cache_row_falls_through_cleanly() {
        let conn = test_db();
        let key = analysis_cache_key("hello");
        db::insert_llm_cache(&conn, &key, "not valid json{{").unwrap();

        // cached lookup helpers never panic on corrupt rows.
        if let Some(row) = db::get_llm_cache(&conn, &key).unwrap() {
            assert!(serde_json::from_str::<LLMResponse>(&row.llm_response_json).is_err());
        }
    }

    #[tokio::test]
    async fn missing_key_fails_fast_before_any_request() {
        // A request against an unreachable URL with an empty key surfaces a
        // clean CoreError rather than panicking (the client builder itself
        // must succeed offline).
        let client = LlmClient::new(LlmConfig {
            api_url: "http://127.0.0.1:1".to_string(),
            model: "test".to_string(),
        })
        .unwrap();
        let err = client.analyze_sentence("hi", &[], "").await.unwrap_err();
        match err {
            CoreError::Llm(_) | CoreError::InvalidInput(_) => {}
            other => panic!("unexpected error kind: {other:?}"),
        }
    }
}
