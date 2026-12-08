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

#[derive(Serialize, Debug, Clone, PartialEq, Default)]
pub struct Video {
    pub id: String,
    pub title: String,
    pub channel: String,
    pub channel_id: String,
    pub avatar: String,
    pub length: String,
    pub views: String,
    pub published: String,
    pub thumbnail: String,
    pub is_live: bool,
}

/// The watch page around the player (the desktop app's `innertube::watch_next`).
#[derive(Serialize, Debug, Clone, Default)]
pub struct Watch {
    pub title: String,
    pub views: String,
    pub date: String,
    pub likes: String,
    pub channel: String,
    pub channel_id: String,
    pub avatar: String,
    pub subscribers: String,
    pub description: String,
    pub comment_count: String,
    pub related: Vec<Video>,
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
    if let Some(s) = v.get("content").and_then(Value::as_str) {
        return s.to_string();
    }
    v.get("runs")
        .and_then(Value::as_array)
        .map(|runs| runs.iter().filter_map(|r| r.get("text").and_then(Value::as_str)).collect())
        .unwrap_or_default()
}

fn https(u: &str) -> String {
    if u.starts_with("//") { format!("https:{u}") } else { u.to_string() }
}

/// The largest of a `thumbnails` / `sources` list.
fn best_thumb(v: Option<&Value>) -> String {
    let Some(v) = v else { return String::new() };
    let list = v.get("thumbnails").or_else(|| v.get("sources")).and_then(Value::as_array);
    list.and_then(|l| l.iter().max_by_key(|t| t.get("width").and_then(Value::as_u64).unwrap_or(0)))
        .and_then(|t| t.get("url"))
        .and_then(Value::as_str)
        .map(https)
        .unwrap_or_default()
}

fn find<'a>(v: &'a Value, key: &str) -> Option<&'a Value> {
    match v {
        Value::Object(m) => m.get(key).or_else(|| m.values().find_map(|c| find(c, key))),
        Value::Array(a) => a.iter().find_map(|c| find(c, key)),
        _ => None,
    }
}

fn is_ad(v: &Value) -> bool {
    find(v, "adClientParams").is_some() || find(v, "adSlotRenderer").is_some()
}

fn from_video_renderer(r: &Value) -> Option<Video> {
    let id = r.get("videoId")?.as_str()?.to_string();
    let badges = r.get("badges").map(|b| b.to_string()).unwrap_or_default();
    Some(Video {
        id,
        title: text(r.get("title")),
        channel: text(r.get("ownerText").or_else(|| r.get("longBylineText")).or_else(|| r.get("shortBylineText"))),
        channel_id: r
            .pointer("/ownerText/runs/0/navigationEndpoint/browseEndpoint/browseId")
            .or_else(|| r.pointer("/longBylineText/runs/0/navigationEndpoint/browseEndpoint/browseId"))
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_string(),
        avatar: best_thumb(
            r.pointer("/channelThumbnailSupportedRenderers/channelThumbnailWithLinkRenderer/thumbnail")
                .or_else(|| r.get("channelThumbnail")),
        ),
        length: text(r.get("lengthText")),
        views: text(r.get("shortViewCountText")),
        published: text(r.get("publishedTimeText")),
        thumbnail: best_thumb(r.get("thumbnail")),
        is_live: badges.contains("BADGE_STYLE_TYPE_LIVE_NOW"),
    })
}

/// Modern `lockupViewModel` cards (related videos, home): the desktop app's `parse_lockup`, videos only.
fn from_lockup(l: &Value) -> Option<Video> {
    if is_ad(l) {
        return None;
    }
    let ctype = l.get("contentType").and_then(Value::as_str).unwrap_or("");
    if !matches!(ctype, "LOCKUP_CONTENT_TYPE_VIDEO" | "LOCKUP_CONTENT_TYPE_MUSIC") {
        return None;
    }
    let id = l.get("contentId")?.as_str()?.to_string();
    let meta = l.pointer("/metadata/lockupMetadataViewModel")?;
    let thumb_vm = l.pointer("/contentImage/thumbnailViewModel");
    let mut v = Video {
        id,
        title: meta.pointer("/title/content").and_then(Value::as_str).unwrap_or_default().to_string(),
        thumbnail: best_thumb(thumb_vm.and_then(|t| t.get("image"))),
        avatar: best_thumb(meta.pointer("/image/decoratedAvatarViewModel/avatar/avatarViewModel/image")),
        ..Default::default()
    };
    if let Some(t) = thumb_vm {
        let mut badges = Vec::new();
        find_all(t, "thumbnailBadgeViewModel", &mut badges);
        for b in badges {
            let tx = b.get("text").and_then(Value::as_str).unwrap_or_default();
            if tx.eq_ignore_ascii_case("live") {
                v.is_live = true;
            } else if tx.contains(':') && v.length.is_empty() {
                v.length = tx.to_string();
            }
        }
    }
    let mut others = Vec::new();
    for row in meta.pointer("/metadata/contentMetadataViewModel/metadataRows").and_then(Value::as_array).into_iter().flatten() {
        for part in row.get("metadataParts").and_then(Value::as_array).into_iter().flatten() {
            let Some(tx) = part.pointer("/text/content").and_then(Value::as_str).map(str::trim) else { continue };
            if tx.is_empty() {
                continue;
            }
            let low = tx.to_lowercase();
            if let Some(b) = find(part, "browseEndpoint").and_then(|b| b.get("browseId")).and_then(Value::as_str).filter(|b| b.starts_with("UC")) {
                v.channel = tx.to_string();
                v.channel_id = b.to_string();
            } else if low.contains("view") || low.contains("watching") {
                v.views = tx.to_string();
            } else if low.contains("ago") || low.contains("streamed") {
                v.published = tx.to_string();
            } else {
                others.push(tx.to_string());
            }
        }
    }
    if v.channel.is_empty() {
        v.channel = others.first().cloned().unwrap_or_default();
    }
    Some(v)
}

fn find_all<'a>(v: &'a Value, key: &str, out: &mut Vec<&'a Value>) {
    match v {
        Value::Object(m) => {
            if let Some(x) = m.get(key) {
                out.push(x);
            }
            m.values().for_each(|c| find_all(c, key, out));
        }
        Value::Array(a) => a.iter().for_each(|c| find_all(c, key, out)),
        _ => {}
    }
}

/// Every video card in a response, in order and once (search results and related
/// videos nest them in sections, shelves and lockups).
fn collect_videos(v: &Value, out: &mut Vec<Video>) {
    match v {
        Value::Object(m) => {
            let found = if let Some(r) = m.get("videoRenderer").or_else(|| m.get("compactVideoRenderer")) {
                Some(from_video_renderer(r))
            } else {
                m.get("lockupViewModel").map(from_lockup)
            };
            if let Some(found) = found {
                if let Some(video) = found.filter(|x| !out.iter().any(|o| o.id == x.id)) {
                    out.push(video);
                }
                return;
            }
            // shelves of Shorts carry no channel or length: leave them out, as the desktop app does
            if m.contains_key("reelShelfRenderer") || m.contains_key("adSlotRenderer") {
                return;
            }
            m.values().for_each(|c| collect_videos(c, out));
        }
        Value::Array(a) => a.iter().for_each(|c| collect_videos(c, out)),
        _ => {}
    }
}

fn web_call(endpoint: &str, mut body: Value) -> Result<Value> {
    body["context"] = json!({ "client": { "clientName": "WEB", "clientVersion": WEB_VERSION, "hl": "en", "gl": "US" } });
    post_json(
        &format!("https://www.youtube.com/youtubei/v1/{endpoint}?prettyPrint=false"),
        &body,
        &[("X-YouTube-Client-Name", "1"), ("X-YouTube-Client-Version", WEB_VERSION), ("Origin", "https://www.youtube.com")],
    )
}

/// YouTube search, videos only.
pub fn search(query: &str) -> Result<Vec<Video>> {
    let r = web_call("search", json!({ "query": query }))?;
    let mut out = Vec::new();
    collect_videos(&r, &mut out);
    Ok(out)
}

/// The watch page's details and related videos.
pub fn watch(video_id: &str) -> Result<Watch> {
    let r = web_call("next", json!({ "videoId": video_id, "contentCheckOk": true, "racyCheckOk": true }))?;
    let results = r.pointer("/contents/twoColumnWatchNextResults").cloned().unwrap_or(Value::Null);
    let mut w = Watch::default();
    if let Some(p) = find(&results, "videoPrimaryInfoRenderer") {
        w.title = text(p.get("title"));
        w.views = p.pointer("/viewCount/videoViewCountRenderer/shortViewCount").map(|v| text(Some(v))).filter(|s| !s.is_empty())
            .or_else(|| p.pointer("/viewCount/videoViewCountRenderer/viewCount").map(|v| text(Some(v))))
            .unwrap_or_default();
        w.date = text(p.get("relativeDateText")).to_string();
        if w.date.is_empty() {
            w.date = text(p.get("dateText"));
        }
        if let Some(like) = find(p, "likeButtonViewModel") {
            w.likes = find(like, "defaultButtonViewModel")
                .and_then(|b| b.pointer("/buttonViewModel/title"))
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_string();
        }
    }
    if let Some(sec) = find(&results, "videoSecondaryInfoRenderer") {
        if let Some(o) = sec.pointer("/owner/videoOwnerRenderer") {
            w.channel = text(o.get("title"));
            w.channel_id = o
                .pointer("/navigationEndpoint/browseEndpoint/browseId")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_string();
            w.avatar = best_thumb(o.get("thumbnail"));
            w.subscribers = text(o.get("subscriberCountText"));
        }
        w.description = sec
            .pointer("/attributedDescription/content")
            .and_then(Value::as_str)
            .map(str::to_string)
            .unwrap_or_else(|| text(sec.get("description")));
    }
    if let Some(cnt) = find(&results, "commentsEntryPointHeaderRenderer") {
        w.comment_count = text(cnt.get("commentCount"));
    }
    if let Some(sr) = results.pointer("/secondaryResults") {
        collect_videos(sr, &mut w.related);
    }
    w.related.retain(|v| v.id != video_id);
    Ok(w)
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

/// The watch page as `{"ok": Watch}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_watch(video_id: *const c_char) -> *mut c_char {
    respond(arg(video_id).and_then(|id| watch(&id)))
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
        assert!(found.iter().any(|v| !v.avatar.is_empty() && !v.published.is_empty()), "{:?}", found.first());
        let w = watch("aqz-KE-bpKQ").unwrap();
        assert!(!w.channel.is_empty() && !w.subscribers.is_empty() && !w.avatar.is_empty(), "{w:?}");
        assert!(w.related.len() >= 5 && w.related.iter().all(|v| !v.title.is_empty()), "{:?}", w.related.first());
        println!("watch: {} | {} | {} | {} likes | {} related", w.views, w.date, w.subscribers, w.likes, w.related.len());
        let p = playback("aqz-KE-bpKQ").unwrap();
        assert!(p.hls_url.starts_with("https://"), "{p:?}");
        println!("{} / {} -> {}", p.title, p.channel, &p.hls_url[..60.min(p.hls_url.len())]);
    }
}
