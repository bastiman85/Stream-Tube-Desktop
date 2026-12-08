//! Stream Tube's core for the iOS prototype: search, and the HLS manifest that
//! AVPlayer plays. The Innertube calls follow the desktop app's `src/api`
//! (`innertube::search`, `streams::ios`); this is a trimmed copy for the
//! prototype, not yet the shared crate a real port would use.
//!
//! Swift calls the C functions at the bottom. Every result is a JSON string,
//! `{"ok": …}` or `{"error": "…"}`, freed with `st_free`.

use anyhow::{Result, anyhow};
use serde::Serialize;
use serde_json::{Value, json};
use std::ffi::{CStr, CString, c_char};
use std::time::Duration;

const WEB_VERSION: &str = "2.20251120.01.00";
const BROWSER_UA: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

const IOS_VERSION: &str = "20.10.4";
const IOS_UA: &str = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)";

#[derive(Serialize, Debug, Clone, PartialEq)]
pub struct Video {
    pub id: String,
    pub title: String,
    pub channel: String,
    pub length: String,
    pub views: String,
    pub thumbnail: String,
}

#[derive(Serialize, Debug, Clone)]
pub struct Playback {
    pub id: String,
    pub title: String,
    pub channel: String,
    pub seconds: u64,
    pub is_live: bool,
    pub hls_url: String,
}

fn agent() -> &'static ureq::Agent {
    static AGENT: std::sync::OnceLock<ureq::Agent> = std::sync::OnceLock::new();
    AGENT.get_or_init(|| {
        ureq::Agent::config_builder()
            .timeout_global(Some(Duration::from_secs(20)))
            .http_status_as_error(false)
            .user_agent(BROWSER_UA)
            .build()
            .into()
    })
}

fn post_json(url: &str, body: &Value, headers: &[(&str, &str)]) -> Result<Value> {
    let mut req = agent().post(url).header("Content-Type", "application/json");
    for (k, v) in headers {
        req = req.header(*k, *v);
    }
    let mut resp = req.send_json(body)?;
    let status = resp.status().as_u16();
    let v: Value = resp.body_mut().read_json()?;
    if status >= 400 {
        return Err(anyhow!("HTTP {status}"));
    }
    Ok(v)
}

fn text(v: Option<&Value>) -> String {
    let Some(v) = v else { return String::new() };
    if let Some(s) = v.get("simpleText").and_then(Value::as_str) {
        return s.to_string();
    }
    v.get("runs")
        .and_then(Value::as_array)
        .map(|runs| runs.iter().filter_map(|r| r.get("text").and_then(Value::as_str)).collect())
        .unwrap_or_default()
}

/// Every `videoRenderer` in a response, in order (search results nest them in
/// sections and shelves).
fn collect_videos(v: &Value, out: &mut Vec<Video>) {
    match v {
        Value::Object(m) => {
            if let Some(r) = m.get("videoRenderer") {
                if let Some(id) = r.get("videoId").and_then(Value::as_str) {
                    if !out.iter().any(|x| x.id == id) {
                        out.push(Video {
                            id: id.to_string(),
                            title: text(r.get("title")),
                            channel: text(r.get("ownerText")),
                            length: text(r.get("lengthText")),
                            views: text(r.get("shortViewCountText")),
                            thumbnail: r
                                .pointer("/thumbnail/thumbnails")
                                .and_then(Value::as_array)
                                .and_then(|t| t.last())
                                .and_then(|t| t.get("url"))
                                .and_then(Value::as_str)
                                .unwrap_or_default()
                                .to_string(),
                        });
                    }
                }
                return;
            }
            m.values().for_each(|c| collect_videos(c, out));
        }
        Value::Array(a) => a.iter().for_each(|c| collect_videos(c, out)),
        _ => {}
    }
}

/// YouTube search, videos only.
pub fn search(query: &str) -> Result<Vec<Video>> {
    let body = json!({
        "query": query,
        "context": { "client": { "clientName": "WEB", "clientVersion": WEB_VERSION, "hl": "en", "gl": "US" } }
    });
    let r = post_json("https://www.youtube.com/youtubei/v1/search?prettyPrint=false", &body, &[])?;
    let mut out = Vec::new();
    collect_videos(&r, &mut out);
    Ok(out)
}

fn playability_error(r: &Value) -> Option<anyhow::Error> {
    let status = r.pointer("/playabilityStatus/status").and_then(Value::as_str).unwrap_or("");
    if status == "OK" {
        return None;
    }
    let reason = r.pointer("/playabilityStatus/reason").and_then(Value::as_str).unwrap_or(status);
    Some(anyhow!("{reason}"))
}

/// Anonymous visitor id (player requests with one are less often bot-checked).
fn visitor_data() -> Option<String> {
    static VD: parking_lot::Mutex<Option<String>> = parking_lot::Mutex::new(None);
    if let Some(v) = VD.lock().clone() {
        return Some(v);
    }
    let body = json!({ "context": { "client": { "clientName": "WEB", "clientVersion": WEB_VERSION, "hl": "en", "gl": "US" } } });
    let r = post_json("https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false", &body, &[]).ok()?;
    let v = r.pointer("/responseContext/visitorData")?.as_str()?.to_string();
    *VD.lock() = Some(v.clone());
    Some(v)
}

/// An Apple Innertube client whose player response carries an HLS manifest
/// (the desktop app's `streams::HlsClient`).
struct HlsClient {
    label: &'static str,
    id: &'static str,
    version: &'static str,
    ua: &'static str,
    client: Value,
    /// iOS leaves the manifest out of responses tied to the app's visitor id
    visitor: bool,
}

const VISION_VERSION: &str = "1.02";
const VISION_UA: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15";

fn visionos() -> HlsClient {
    HlsClient {
        label: "visionOS",
        id: "101",
        version: VISION_VERSION,
        ua: VISION_UA,
        client: json!({
            "clientName": "VISIONOS", "clientVersion": VISION_VERSION,
            "deviceMake": "Apple", "deviceModel": "RealityDevice17,1",
            "osName": "visionOS", "osVersion": "26.5.23O471",
        }),
        visitor: true,
    }
}

fn ios() -> HlsClient {
    HlsClient {
        label: "iOS",
        id: "5",
        version: IOS_VERSION,
        ua: IOS_UA,
        client: json!({
            "clientName": "IOS", "clientVersion": IOS_VERSION,
            "deviceMake": "Apple", "deviceModel": "iPhone16,2",
            "osName": "iPhone", "osVersion": "18.3.2.22D82",
        }),
        visitor: false,
    }
}

/// The visitor id that last got the iOS client an HLS manifest (YouTube leaves
/// it out for visitors in a SABR-only experiment, so one that works is kept).
static IOS_VISITOR: parking_lot::Mutex<String> = parking_lot::Mutex::new(String::new());

fn hls_client(video_id: &str, c: HlsClient) -> Result<Playback> {
    let label = c.label;
    let call = |vd: &str| -> Result<Value> {
        let mut client = c.client.clone();
        client["userAgent"] = json!(c.ua);
        client["hl"] = json!("en");
        client["gl"] = json!("US");
        if !vd.is_empty() {
            client["visitorData"] = json!(vd);
        }
        let body = json!({
            "videoId": video_id, "contentCheckOk": true, "racyCheckOk": true,
            "context": { "client": client }
        });
        let mut headers = vec![
            ("User-Agent", c.ua),
            ("X-YouTube-Client-Name", c.id),
            ("X-YouTube-Client-Version", c.version),
            ("Origin", "https://www.youtube.com"),
        ];
        if !vd.is_empty() {
            headers.push(("X-Goog-Visitor-Id", vd));
        }
        let r = post_json("https://www.youtube.com/youtubei/v1/player?prettyPrint=false", &body, &headers)?;
        if let Some(e) = playability_error(&r) {
            return Err(anyhow!("{label}: {e}"));
        }
        Ok(r)
    };
    let has_hls = |r: &Value| r.pointer("/streamingData/hlsManifestUrl").is_some();
    let r = if c.visitor {
        call(&visitor_data().unwrap_or_default())?
    } else {
        // the kept visitor first, then fresh ones (each request without one is a new visitor)
        let mut last = None;
        for attempt in 0..5 {
            let kept = IOS_VISITOR.lock().clone();
            let vd = if attempt % 2 == 0 { kept.clone() } else { String::new() };
            let r = call(&vd)?;
            if has_hls(&r) {
                if vd.is_empty() {
                    if let Some(v) = r.pointer("/responseContext/visitorData").and_then(Value::as_str) {
                        *IOS_VISITOR.lock() = v.to_string();
                    }
                }
                last = Some(r);
                break;
            }
            if !kept.is_empty() && vd == kept && attempt >= 2 {
                IOS_VISITOR.lock().clear();
            }
            last = Some(r);
        }
        last.ok_or_else(|| anyhow!("{label}: no response"))?
    };
    let hls_url = r
        .pointer("/streamingData/hlsManifestUrl")
        .and_then(Value::as_str)
        .ok_or_else(|| anyhow!("{label}: no HLS manifest"))?
        .to_string();
    let d = |p: &str| r.pointer(p).and_then(Value::as_str).unwrap_or_default().to_string();
    Ok(Playback {
        id: video_id.to_string(),
        title: d("/videoDetails/title"),
        channel: d("/videoDetails/author"),
        seconds: d("/videoDetails/lengthSeconds").parse().unwrap_or(0),
        is_live: r.pointer("/videoDetails/isLive").and_then(Value::as_bool).unwrap_or(false),
        hls_url,
    })
}

/// What AVPlayer plays for a video: an HLS master playlist, from the visionOS
/// client and else the iOS one (the desktop app's default order).
pub fn playback(video_id: &str) -> Result<Playback> {
    hls_client(video_id, visionos())
        .or_else(|e| hls_client(video_id, ios()).map_err(|e2| anyhow!("{e}\n{e2}")))
}

// ---- C interface for Swift ----

fn respond<T: Serialize>(result: Result<T>) -> *mut c_char {
    let v = match result {
        Ok(ok) => json!({ "ok": ok }),
        Err(e) => json!({ "error": e.to_string() }),
    };
    CString::new(v.to_string()).unwrap_or_default().into_raw()
}

fn arg(p: *const c_char) -> Result<String> {
    if p.is_null() {
        return Err(anyhow!("null argument"));
    }
    // SAFETY: Swift passes a valid NUL-terminated C string that outlives the call.
    Ok(unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned())
}

/// Search results as `{"ok": [Video]}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_search(query: *const c_char) -> *mut c_char {
    respond(arg(query).and_then(|q| search(&q)))
}

/// What to play as `{"ok": Playback}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_playback(video_id: *const c_char) -> *mut c_char {
    respond(arg(video_id).and_then(|id| playback(&id)))
}

/// Frees a string returned by the functions above.
#[unsafe(no_mangle)]
pub extern "C" fn st_free(s: *mut c_char) {
    if !s.is_null() {
        // SAFETY: `s` came from `CString::into_raw` in `respond` and is freed once.
        drop(unsafe { CString::from_raw(s) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn collects_video_renderers_once_in_order() {
        let r = json!({ "contents": [
            { "videoRenderer": { "videoId": "a", "title": { "runs": [{ "text": "First" }] },
                "ownerText": { "runs": [{ "text": "Chan" }] }, "lengthText": { "simpleText": "1:02" },
                "thumbnail": { "thumbnails": [{ "url": "s" }, { "url": "l" }] } } },
            { "shelf": { "items": [{ "videoRenderer": { "videoId": "b" } }, { "videoRenderer": { "videoId": "a" } }] } }
        ]});
        let mut out = Vec::new();
        collect_videos(&r, &mut out);
        assert_eq!(out.iter().map(|v| v.id.as_str()).collect::<Vec<_>>(), ["a", "b"]);
        assert_eq!((out[0].title.as_str(), out[0].channel.as_str(), out[0].length.as_str(), out[0].thumbnail.as_str()), ("First", "Chan", "1:02", "l"));
    }

    #[test]
    #[ignore = "live network"]
    fn live_search_and_playback() {
        let found = search("big buck bunny").unwrap();
        assert!(!found.is_empty());
        let p = playback("aqz-KE-bpKQ").unwrap();
        assert!(p.hls_url.starts_with("https://"), "{p:?}");
        println!("{} / {} -> {}", p.title, p.channel, &p.hls_url[..60.min(p.hls_url.len())]);
    }
}
