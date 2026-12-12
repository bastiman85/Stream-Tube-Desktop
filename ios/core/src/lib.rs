//! Stream Tube's core for the iOS prototype: search, and the HLS manifest that
//! AVPlayer plays. The Innertube calls follow the desktop app's `src/api`
//! (`innertube::search`, `streams::ios`); this is a trimmed copy for the
//! prototype, not yet the shared crate a real port would use.
//!
//! Swift calls the C functions at the bottom. Every result is a JSON string,
//! `{"ok": …}` or `{"error": "…"}`, freed with `st_free`.
//!
//! Sign-in and the signed-in account's feeds are in `account` (the desktop app's
//! `auth.rs`); the core keeps no state on disk, so those calls take the access token.
//! Downloads (`downloads`) fetch a video's streams into files the app names and keeps.
//! Captions and the audio tracks of dubbed videos are in `captions`.
//! A channel's page (header, tabs, Home shelves, paging) is in `channel`.
//! IPv4 only and the proxy of every HTTP call (Settings > Network) are in `network`.
//! `hls_proxy` serves AVPlayer a manifest bound to the family the core was held to.

mod account;
mod captions;
mod chapters;
mod channel;
mod comments;
mod downloads;
mod hls_proxy;
mod network;
mod tracking;

use anyhow::{Result, anyhow};
use serde::Serialize;
use serde_json::{Value, json};
use std::ffi::{CStr, CString, c_char};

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
    /// How much of it the account has watched, 0 to 100 (YouTube's red bar under the
    /// thumbnail; 100 also for its "Watched" label). 0 when not watched or not known.
    pub progress: u8,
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
    /// the first page of comments, for `comments::comments`
    pub comments_token: Option<String>,
    /// the player bar's chapters, else the description's
    pub chapters: Vec<chapters::Chapter>,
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
    /// the player response's caption tracks: the HLS manifest has only the uploaded ones,
    /// so the app draws them itself (`st_captions`)
    pub captions: Vec<captions::CaptionTrack>,
    /// thumbnail sheets for the seek bar's scrub preview
    pub storyboard: Option<Storyboard>,
}

/// One level of a video's storyboard: sheets of `cols` x `rows` frames of `width` x
/// `height` pixels, a frame every `interval_ms` (0: spread over the length).
#[derive(Serialize, Debug, Clone, PartialEq)]
pub struct Storyboard {
    /// a sheet's URL, `$M` standing for the sheet's number
    pub url: String,
    pub width: u32,
    pub height: u32,
    pub count: u32,
    pub cols: u32,
    pub rows: u32,
    pub interval_ms: u32,
}

/// The player response's storyboard spec, "base|level|level…" with each level
/// "width#height#count#cols#rows#interval#name#sigh" (the desktop app's
/// `parse_storyboard`); the level closest to 200 px wide, as the Android app picks.
fn storyboard(r: &Value) -> Option<Storyboard> {
    let spec = r.pointer("/storyboards/playerStoryboardSpecRenderer/spec")?.as_str()?;
    let mut parts = spec.split('|');
    let base = parts.next()?;
    parts
        .enumerate()
        .filter_map(|(level, l)| {
            let f: Vec<&str> = l.split('#').collect();
            if f.len() < 8 {
                return None;
            }
            Some(Storyboard {
                url: base.replace("$L", &level.to_string()).replace("$N", f[6]) + "&sigh=" + f[7],
                width: f[0].parse().ok()?,
                height: f[1].parse().ok()?,
                count: f[2].parse().ok()?,
                cols: f[3].parse().ok()?,
                rows: f[4].parse().ok()?,
                interval_ms: f[5].parse().ok()?,
            })
        })
        .filter(|s| s.width > 0 && s.height > 0 && s.count > 0 && s.cols > 0 && s.rows > 0)
        .min_by_key(|s| s.width.abs_diff(200))
}

/// The content language and region of every Innertube call (Settings > General >
/// Content language), set by the app; English and US until then.
static LOCALE: parking_lot::RwLock<(String, String)> = parking_lot::const_rwlock((String::new(), String::new()));

fn hl() -> String {
    Some(LOCALE.read().0.clone()).filter(|s| !s.is_empty()).unwrap_or_else(|| "en".into())
}

fn gl() -> String {
    Some(LOCALE.read().1.clone()).filter(|s| !s.is_empty()).unwrap_or_else(|| "US".into())
}

/// Which IP family the core talks over: 0 any, 1 IPv4 only, 2 IPv6 only. YouTube can
/// bot-check a network over one family and not the other (and it changes from day to
/// day), so a bot check switches families for the rest of the run, as the desktop app's
/// `http::switch_family` does.
static FAMILY: std::sync::atomic::AtomicU8 = std::sync::atomic::AtomicU8::new(0);

/// The HTTP agent of every core call: over `FAMILY`, or IPv4 with IPv4 only on, and
/// through the proxy set in Settings > Network (an error when that proxy is invalid).
fn agent() -> Result<ureq::Agent> {
    network::agent(FAMILY.load(std::sync::atomic::Ordering::Relaxed))
}

fn post_json(url: &str, body: &Value, headers: &[(&str, &str)]) -> Result<Value> {
    let (status, v) = post_json_status(url, body, headers)?;
    if status >= 400 {
        // YouTube says why in `error.message` (e.g. a call the client may not make)
        return Err(match v.pointer("/error/message").and_then(Value::as_str) {
            Some(why) => anyhow!("HTTP {status}: {why}"),
            None => anyhow!("HTTP {status}"),
        });
    }
    Ok(v)
}

/// The status and the JSON body, also for an error status (OAuth answers 400 / 428 while it waits).
fn post_json_status(url: &str, body: &Value, headers: &[(&str, &str)]) -> Result<(u16, Value)> {
    let mut req = agent()?.post(url).header("Content-Type", "application/json");
    for (k, v) in headers {
        req = req.header(*k, *v);
    }
    let mut resp = req.send_json(body)?;
    let status = resp.status().as_u16();
    let v: Value = resp.body_mut().read_json().unwrap_or(Value::Null);
    Ok((status, v))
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
    let title = Some(text(r.get("title"))).filter(|t| !t.is_empty()).unwrap_or_else(|| text(r.get("headline")));
    Some(Video {
        id,
        title,
        channel: text(r.get("ownerText").or_else(|| r.get("longBylineText")).or_else(|| r.get("shortBylineText"))),
        channel_id: r
            .pointer("/ownerText/runs/0/navigationEndpoint/browseEndpoint/browseId")
            .or_else(|| r.pointer("/longBylineText/runs/0/navigationEndpoint/browseEndpoint/browseId"))
            .or_else(|| r.pointer("/shortBylineText/runs/0/navigationEndpoint/browseEndpoint/browseId"))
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
        progress: progress(r),
    })
}

/// How much of a card's video the account has watched, from its thumbnail overlays:
/// the resume bar (`percentDurationWatched`, or `startPercent` on newer cards), or 100
/// for the "Watched" status label; 0 when it has neither.
fn progress(card: &Value) -> u8 {
    let percent = find(card, "thumbnailOverlayResumePlaybackRenderer")
        .and_then(|o| o.get("percentDurationWatched"))
        .or_else(|| find(card, "thumbnailOverlayProgressBarViewModel").and_then(|o| o.get("startPercent")))
        .and_then(|p| p.as_f64().or_else(|| p.as_str()?.parse().ok()))
        .filter(|p| p.is_finite());
    match percent {
        Some(p) => p.clamp(0.0, 100.0).round() as u8,
        None if find(card, "thumbnailOverlayPlaybackStatusRenderer").is_some() => 100,
        None => 0,
    }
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
    if v.channel.is_empty() && !others.is_empty() {
        v.channel = others.remove(0);
    }
    // another content language: views and date come as "1,2 mn visningar" and "för 3
    // dagar sedan", in that order after the channel
    if v.views.is_empty() {
        if let Some(i) = others.iter().position(|o| o.starts_with(|c: char| c.is_ascii_digit())) {
            v.views = others.remove(i);
        }
    }
    if v.published.is_empty() {
        v.published = others.pop().unwrap_or_default();
    }
    v.progress = progress(l);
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
            const RENDERERS: [&str; 6] = [
                "videoRenderer", "compactVideoRenderer", "gridVideoRenderer",
                "playlistVideoRenderer", "playlistPanelVideoRenderer", "videoWithContextRenderer",
            ];
            let found = if let Some(r) = RENDERERS.iter().find_map(|k| m.get(*k)) {
                Some(from_video_renderer(r))
            } else if let Some(t) = m.get("tileRenderer") {
                Some(account::from_tile(t))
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

/// A page of videos and where the next one starts.
#[derive(Serialize, Debug, Clone, Default)]
pub struct Feed {
    pub videos: Vec<Video>,
    pub continuation: Option<String>,
    /// the subscriptions feed's own shelves on its first page (`account::subscriptions`):
    /// YouTube's "Most relevant" picks and the Shorts; `videos` then holds the latest
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub relevant: Vec<Video>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub shorts: Vec<Video>,
}

/// The last continuation token in a response (the desktop app's `walk_items` cases).
fn continuation(v: &Value) -> Option<String> {
    let mut last = None;
    fn walk(v: &Value, last: &mut Option<String>) {
        match v {
            Value::Object(m) => {
                for (k, c) in m {
                    let found = match k.as_str() {
                        "nextContinuationData" => c.get("continuation").and_then(Value::as_str).map(str::to_string),
                        "continuationItemRenderer" => c
                            .pointer("/continuationEndpoint/continuationCommand/token")
                            .or_else(|| c.pointer("/button/buttonRenderer/command/continuationCommand/token"))
                            .or_else(|| find(c, "continuationCommand").and_then(|x| x.get("token")))
                            .and_then(Value::as_str)
                            .map(str::to_string),
                        "continuationItemViewModel" => c.get("continuationCommand").and_then(|x| find(x, "token")).and_then(Value::as_str).map(str::to_string),
                        // UI chrome that repeats items or holds unrelated tokens
                        "frameworkUpdates" | "topbar" | "header" | "engagementPanels" | "playerOverlays" | "menu" => continue,
                        _ => {
                            walk(c, last);
                            continue;
                        }
                    };
                    if found.is_some() {
                        *last = found;
                    }
                }
            }
            Value::Array(a) => a.iter().for_each(|c| walk(c, last)),
            _ => {}
        }
    }
    walk(v, &mut last);
    last
}

/// The videos of a response and its continuation.
fn feed(r: &Value) -> Feed {
    let mut videos = Vec::new();
    collect_videos(r, &mut videos);
    Feed { videos, continuation: continuation(r), ..Default::default() }
}

fn web_call(endpoint: &str, body: Value) -> Result<Value> {
    web_call_as(None, endpoint, body)
}

/// `web_call`, as the signed-in account when given its (TV sign-in) access token.
fn web_call_as(access_token: Option<&str>, endpoint: &str, mut body: Value) -> Result<Value> {
    body["context"] = json!({ "client": { "clientName": "WEB", "clientVersion": WEB_VERSION, "hl": hl(), "gl": gl() } });
    let auth = access_token.map(|t| format!("Bearer {t}"));
    let mut headers = vec![("X-YouTube-Client-Name", "1"), ("X-YouTube-Client-Version", WEB_VERSION), ("Origin", "https://www.youtube.com")];
    if let Some(auth) = &auth {
        headers.push(("Authorization", auth));
    }
    post_json(&format!("https://www.youtube.com/youtubei/v1/{endpoint}?prettyPrint=false"), &body, &headers)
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
    if w.comment_count.is_empty() {
        // Shorts: only the comments panel's header has the count
        w.comment_count = r
            .get("engagementPanels")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .filter_map(|p| p.get("engagementPanelSectionListRenderer"))
            .find(|p| p.get("panelIdentifier").and_then(Value::as_str) == Some("engagement-panel-comments-section"))
            .map(|p| text(p.pointer("/header/engagementPanelTitleHeaderRenderer/contextualInfo")))
            .unwrap_or_default();
    }
    w.comments_token = comments_token(&results);
    w.chapters = chapters::parse(&r, &w.description);
    if let Some(sr) = results.pointer("/secondaryResults") {
        collect_videos(sr, &mut w.related);
    }
    w.related.retain(|v| v.id != video_id);
    Ok(w)
}

/// Where the watch page's comments start: the `comment-item-section`'s continuation
/// (the desktop app's `innertube::watch_next`).
fn comments_token(results: &Value) -> Option<String> {
    let mut sections = Vec::new();
    find_all(results, "itemSectionRenderer", &mut sections);
    sections
        .into_iter()
        .find(|s| s.get("sectionIdentifier").and_then(Value::as_str) == Some("comment-item-section"))
        .and_then(|s| s.get("contents"))
        .and_then(continuation)
}

/// Channel avatars come as 900×900 but are drawn at 24–48 pt: ask for 240 px
/// (the desktop app's `json::limit_avatar`).
fn limit_avatar(u: &str) -> String {
    if !(u.contains("yt3.ggpht.com") || u.contains("yt3.googleusercontent.com")) {
        return u.to_string();
    }
    // "...=s900-c-k-c0x00ffffff-no-rj" -> "...=s240-c-k-c0x00ffffff-no-rj"
    if let Some(i) = u.rfind("=s") {
        let rest = &u[i + 2..];
        let digits = rest.chars().take_while(|c| c.is_ascii_digit()).count();
        if digits > 0 && rest[..digits].parse::<u32>().map(|n| n > 240).unwrap_or(false) {
            return format!("{}=s240{}", &u[..i], &rest[digits..]);
        }
    }
    u.to_string()
}

/// Just a channel's avatar, for feeds whose cards have none (the desktop app's
/// `innertube::channel_avatar`).
pub(crate) fn channel_avatar(channel_id: &str) -> Result<Option<String>> {
    let r = web_call("browse", json!({ "browseId": channel_id }))?;
    let a = best_thumb(r.pointer("/metadata/channelMetadataRenderer/avatar"));
    let a = if a.is_empty() {
        best_thumb(r.pointer("/header/pageHeaderRenderer/content/pageHeaderViewModel/image/decoratedAvatarViewModel/avatar/avatarViewModel/image"))
    } else {
        a
    };
    Ok(Some(a).filter(|a| !a.is_empty()).map(|a| limit_avatar(&a)))
}

/// A channel found by its exact display name: (channel id, avatar) (the desktop app's
/// `innertube::channel_by_name`).
pub(crate) fn channel_by_name(name: &str) -> Result<Option<(String, String)>> {
    // the search's "Channels" filter
    let r = web_call("search", json!({ "query": name, "params": "EgIQAg%3D%3D" }))?;
    let mut found = Vec::new();
    find_all(&r, "channelRenderer", &mut found);
    let want = name.trim().to_lowercase();
    Ok(found.into_iter().find_map(|c| {
        if text(c.get("title")).trim().to_lowercase() != want {
            return None;
        }
        let id = c.get("channelId")?.as_str()?.to_string();
        Some((id, limit_avatar(&best_thumb(c.get("thumbnail")))))
    }))
}

/// A Short as the feed gives it: only its id (title and channel come with `playback`).
fn short(id: &str) -> Video {
    Video { id: id.to_string(), thumbnail: format!("https://i.ytimg.com/vi/{id}/oar2.jpg"), ..Default::default() }
}

/// The ids of a `reel_watch_sequence` reply, once each, and where it goes on.
fn reel_sequence(r: &Value) -> (Vec<String>, Option<String>) {
    let mut ids: Vec<String> = Vec::new();
    for e in r.get("entries").and_then(Value::as_array).into_iter().flatten() {
        if let Some(id) = e.pointer("/command/reelWatchEndpoint/videoId").and_then(Value::as_str) {
            if !ids.iter().any(|x| x == id) {
                ids.push(id.to_string());
            }
        }
    }
    let cont = r.pointer("/continuationEndpoint/continuationCommand/token").and_then(Value::as_str).map(str::to_string);
    (ids, cont)
}

/// The Shorts player's feed, signed out (the desktop app's `innertube::shorts_feed`
/// without the browser sign-in or a seed): the first page is the seedless Short
/// YouTube picks and the sequence after it; `token` is the returned continuation.
pub fn shorts_feed(token: Option<&str>) -> Result<Feed> {
    let mut videos = Vec::new();
    let seq = match token {
        Some(t) => t.to_string(),
        None => {
            let body = json!({ "params": "CA8%3D", "disablePlayerResponse": true, "inputType": "REEL_WATCH_INPUT_TYPE_SEEDLESS" });
            let r = web_call("reel/reel_item_watch", body)?;
            let seq = r.get("sequenceContinuation").and_then(Value::as_str).ok_or_else(|| anyhow!("no Shorts sequence"))?.to_string();
            if let Some(id) = r.pointer("/replacementEndpoint/reelWatchEndpoint/videoId").and_then(Value::as_str).filter(|id| !id.is_empty()) {
                videos.push(short(id));
            }
            seq
        }
    };
    let r = match web_call("reel/reel_watch_sequence", json!({ "sequenceParams": seq })) {
        Ok(r) => r,
        // the seed alone still plays; the sequence is asked for again with the next page
        Err(_) if !videos.is_empty() => return Ok(Feed { videos, continuation: Some(seq), ..Default::default() }),
        Err(e) => return Err(e),
    };
    let (ids, continuation) = reel_sequence(&r);
    for id in ids {
        if !videos.iter().any(|v| v.id == id) {
            videos.push(short(&id));
        }
    }
    Ok(Feed { videos, continuation, ..Default::default() })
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
    let body = json!({ "context": { "client": { "clientName": "WEB", "clientVersion": WEB_VERSION, "hl": hl(), "gl": gl() } } });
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

/// One player request as an Apple client, with a visitor id unless `vd` is empty; an
/// error when the video doesn't play (a bot check says "not a bot").
fn player_call(video_id: &str, c: &HlsClient, vd: &str) -> Result<Value> {
    let mut client = c.client.clone();
    client["userAgent"] = json!(c.ua);
    client["hl"] = json!(hl());
    client["gl"] = json!(gl());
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
        return Err(anyhow!("{}: {e}", c.label));
    }
    Ok(r)
}

fn hls_client(video_id: &str, c: HlsClient) -> Result<Playback> {
    let label = c.label;
    let call = |vd: &str| player_call(video_id, &c, vd);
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
        captions: captions::caption_tracks(&r),
        storyboard: storyboard(&r),
    })
}

/// What AVPlayer plays for a video: an HLS master playlist, from the visionOS
/// client and else the iOS one (the desktop app's default order).
pub fn playback(video_id: &str) -> Result<Playback> {
    on_any_family(|| hls_client(video_id, visionos()).or_else(|e| hls_client(video_id, ios()).map_err(|e2| anyhow!("{e}\n{e2}"))))
}

/// Runs a player request; when it is bot-checked, tries the other IP families and
/// keeps the one that works for the rest of the run.
fn on_any_family<T>(f: impl Fn() -> Result<T>) -> Result<T> {
    let err = match f() {
        Ok(p) => return Ok(p),
        Err(e) => e,
    };
    // IPv4 only (Settings > Network) keeps to IPv4
    if !err.to_string().contains("not a bot") || network::ipv4_only() {
        return Err(err);
    }
    use std::sync::atomic::Ordering::Relaxed;
    let was = FAMILY.load(Relaxed);
    for family in [1u8, 2].into_iter().filter(|f| *f != was) {
        FAMILY.store(family, Relaxed);
        if let Ok(p) = f() {
            return Ok(p);
        }
    }
    FAMILY.store(was, Relaxed);
    Err(err)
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
    // AVPlayer can't pick the IP family the manifest is bound to, nor follow YouTube's
    // live playlists as they are: `hls_proxy` can
    respond(arg(video_id).and_then(|id| playback(&id)).map(|mut p| {
        p.hls_url = hls_proxy::player_url(&p.hls_url, p.is_live);
        p
    }))
}

/// The cues of a caption track (a `Playback` caption's `url`): `{"ok": [Cue]}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_captions(url: *const c_char) -> *mut c_char {
    respond(arg(url).and_then(|u| captions::cues(&u)))
}

/// The audio renditions of a `Playback`'s HLS manifest, which marks the original among
/// the dubs: `{"ok": [AudioTrack]}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_audio_tracks(hls_url: *const c_char) -> *mut c_char {
    respond(arg(hls_url).and_then(|u| captions::audio_tracks(&u)))
}

/// The watch page as `{"ok": Watch}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_watch(video_id: *const c_char) -> *mut c_char {
    respond(arg(video_id).and_then(|id| watch(&id)))
}

/// The Shorts feed as `{"ok": Feed}`; `token` is null for the first page.
#[unsafe(no_mangle)]
pub extern "C" fn st_shorts(token: *const c_char) -> *mut c_char {
    let token = if token.is_null() { None } else { arg(token).ok() };
    respond(shorts_feed(token.as_deref()))
}

/// Starts a sign-in: `{"ok": DeviceCode}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_login_start() -> *mut c_char {
    respond(account::login_start())
}

/// Polls a sign-in: `{"ok": {"status": "pending" | "slow_down" | "denied" | "expired" | "approved", …}}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_login_poll(device_code: *const c_char) -> *mut c_char {
    respond(arg(device_code).and_then(|c| account::login_poll(&c)))
}

/// A new access token: `{"ok": {"access_token", "expires_in"}}`, or `{"error": "revoked"}`
/// when the grant is gone (signed out from the Google account).
#[unsafe(no_mangle)]
pub extern "C" fn st_refresh(refresh_token: *const c_char) -> *mut c_char {
    respond(arg(refresh_token).and_then(|t| account::refresh(&t)))
}

/// The signed-in account: `{"ok": {"name", "handle", "avatar"}}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_account(access_token: *const c_char) -> *mut c_char {
    respond(arg(access_token).and_then(|t| account::account(&t)))
}

/// The account's home feed: `{"ok": Feed}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_home(access_token: *const c_char) -> *mut c_char {
    respond(arg(access_token).and_then(|t| account::home(&t)))
}

/// The account's subscriptions feed: `{"ok": Feed}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_subscriptions(access_token: *const c_char) -> *mut c_char {
    respond(arg(access_token).and_then(|t| account::subscriptions(&t)))
}

/// The next page of a signed-in feed or playlist: `{"ok": Feed}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_continue(access_token: *const c_char, token: *const c_char) -> *mut c_char {
    respond(arg(access_token).and_then(|a| arg(token).and_then(|t| account::browse_continue(&a, &t))))
}

/// The account's playlists: `{"ok": [Playlist]}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_playlists(access_token: *const c_char) -> *mut c_char {
    respond(arg(access_token).and_then(|t| account::playlists(&t)))
}

/// One playlist as the account sees it (also WL and LL): `{"ok": PlaylistPage}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_playlist(access_token: *const c_char, playlist_id: *const c_char) -> *mut c_char {
    respond(arg(access_token).and_then(|a| arg(playlist_id).and_then(|id| account::playlist(&a, &id))))
}

/// A page of comments or replies: `{"ok": CommentPage}`; `token` is the watch page's
/// `comments_token`, a page's `continuation` or a comment's `replies_token`.
#[unsafe(no_mangle)]
pub extern "C" fn st_comments(token: *const c_char, access_token: *const c_char) -> *mut c_char {
    let access = if access_token.is_null() { None } else { arg(access_token).ok().filter(|t| !t.is_empty()) };
    respond(arg(token).and_then(|t| comments::comments(&t, access.as_deref())))
}

/// Likes, dislikes or takes back a reaction to a comment: a comment's `like_actions`,
/// `unlike_actions`, `dislike_actions` or `undislike_actions` as a JSON array: `{"ok": null}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_comment_react(access_token: *const c_char, actions_json: *const c_char) -> *mut c_char {
    respond(arg(access_token).and_then(|a| {
        let actions: Vec<String> = serde_json::from_str(&arg(actions_json)?)?;
        comments::react(&a, &actions)
    }))
}

/// Posts a comment (a page's `create_params`) or a reply (a comment's `reply_params`,
/// `reply` non-zero): `{"ok": CommentPage}` with the new comment when YouTube returns it.
#[unsafe(no_mangle)]
pub extern "C" fn st_comment_post(access_token: *const c_char, params: *const c_char, text: *const c_char, reply: i32) -> *mut c_char {
    respond(arg(access_token).and_then(|a| arg(params).and_then(|p| arg(text).and_then(|t| comments::post(&a, &p, &t, reply != 0)))))
}

/// Likes, dislikes or clears the rating of a video for the account: `{"ok": null}`;
/// `kind` is "like", "dislike" or "removelike".
#[unsafe(no_mangle)]
pub extern "C" fn st_rate(access_token: *const c_char, video_id: *const c_char, kind: *const c_char) -> *mut c_char {
    respond(arg(access_token).and_then(|a| arg(video_id).and_then(|id| arg(kind).and_then(|k| account::rate(&a, &id, &k)))))
}

/// The account's watch history, most recent first: `{"ok": Feed}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_history(access_token: *const c_char) -> *mut c_char {
    respond(arg(access_token).and_then(|t| account::history(&t)))
}

/// The next page of the watch history (keeps its videos removable): `{"ok": Feed}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_history_continue(access_token: *const c_char, token: *const c_char) -> *mut c_char {
    respond(arg(access_token).and_then(|a| arg(token).and_then(|t| account::history_continue(&a, &t))))
}

/// Removes a video from the account's watch history: `{"ok": null}`. The video must be
/// on a history page loaded since the app started (its removal token comes from there).
#[unsafe(no_mangle)]
pub extern "C" fn st_history_remove(access_token: *const c_char, video_id: *const c_char) -> *mut c_char {
    respond(arg(access_token).and_then(|a| arg(video_id).and_then(|id| account::remove_from_history(&a, &id))))
}

/// Removes videos from one of the account's playlists (also "WL"): `video_ids` is a JSON
/// array of ids. `{"ok": null}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_playlist_remove(access_token: *const c_char, playlist_id: *const c_char, video_ids: *const c_char) -> *mut c_char {
    respond(arg(access_token).and_then(|a| {
        arg(playlist_id).and_then(|pl| {
            arg(video_ids).and_then(|ids| {
                let ids: Vec<String> = serde_json::from_str(&ids)?;
                account::remove_from_playlist(&a, &pl, &ids)
            })
        })
    }))
}

/// Adds (`add` non-zero) a video to one of the account's playlists, "WL" too: `{"ok": null}`.
/// Taking videos out is `st_playlist_remove`.
#[unsafe(no_mangle)]
pub extern "C" fn st_playlist_add(access_token: *const c_char, playlist_id: *const c_char, video_id: *const c_char) -> *mut c_char {
    respond(arg(access_token).and_then(|a| arg(playlist_id).and_then(|p| arg(video_id).and_then(|id| account::add_to_playlist(&a, &p, &id)))))
}

/// The account's playlists for "Save video to...", each with whether it holds the video:
/// `{"ok": [{"id", "title", "contains"}]}` (empty when YouTube sends none).
#[unsafe(no_mangle)]
pub extern "C" fn st_save_options(access_token: *const c_char, video_id: *const c_char) -> *mut c_char {
    respond(arg(access_token).and_then(|a| arg(video_id).and_then(|id| account::save_options(&a, &id))))
}

/// Saves a video to Watch later, or takes it out when it is there: `{"ok": true}` when saved.
#[unsafe(no_mangle)]
pub extern "C" fn st_watch_later(access_token: *const c_char, video_id: *const c_char) -> *mut c_char {
    respond(arg(access_token).and_then(|a| arg(video_id).and_then(|id| account::toggle_watch_later(&a, &id))))
}

/// A new private playlist with a video in it: `{"ok": "<playlist id>"}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_playlist_create(access_token: *const c_char, title: *const c_char, video_id: *const c_char) -> *mut c_char {
    respond(arg(access_token).and_then(|a| arg(title).and_then(|t| arg(video_id).and_then(|id| account::create_playlist(&a, &t, &id)))))
}

/// Starts reporting a playback to the account's watch history: `{"ok": Tracker}`, kept
/// by the app for `st_track_report`.
#[unsafe(no_mangle)]
pub extern "C" fn st_track_start(access_token: *const c_char, video_id: *const c_char, position: f64, len: f64) -> *mut c_char {
    respond(arg(access_token).and_then(|a| arg(video_id).and_then(|id| tracking::start(&a, &id, position, len))))
}

/// Reports watched time: `tracker` is the JSON `st_track_start` gave, `report` a JSON
/// `{"cmt", "st", "playing", "rt", "last"}`. `{"ok": null}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_track_report(access_token: *const c_char, tracker: *const c_char, report: *const c_char) -> *mut c_char {
    respond(arg(access_token).and_then(|a| {
        let t: tracking::Tracker = serde_json::from_str(&arg(tracker)?)?;
        let r: tracking::Report = serde_json::from_str(&arg(report)?)?;
        tracking::report(&a, &t, &r)
    }))
}

/// A channel's header, tabs and Home tab: `{"ok": Channel}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_channel(channel_id: *const c_char) -> *mut c_char {
    respond(arg(channel_id).and_then(|id| channel::channel(&id)))
}

/// A channel tab's first page (a tab's `params`): `{"ok": ChannelItems}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_channel_tab(channel_id: *const c_char, params: *const c_char) -> *mut c_char {
    respond(arg(channel_id).and_then(|id| arg(params).and_then(|p| channel::channel_tab(&id, &p))))
}

/// A channel tab's next page: `{"ok": ChannelItems}`; the channel's id, name and avatar go
/// on the cards that don't name their channel.
#[unsafe(no_mangle)]
pub extern "C" fn st_channel_continue(token: *const c_char, channel_id: *const c_char, name: *const c_char, avatar: *const c_char) -> *mut c_char {
    respond((|| channel::channel_continue(&arg(token)?, &arg(channel_id)?, &arg(name)?, &arg(avatar)?))())
}

/// A channel found by its exact name: `{"ok": {"id", "name", "avatar", "subscribers"}}` or
/// `{"ok": null}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_channel_lookup(name: *const c_char) -> *mut c_char {
    respond(arg(name).and_then(|n| channel::lookup(&n)))
}

/// A public playlist, signed out: `{"ok": PlaylistPage}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_public_playlist(playlist_id: *const c_char) -> *mut c_char {
    respond(arg(playlist_id).and_then(|id| channel::playlist(&id)))
}

/// The next page of a public playlist: `{"ok": Feed}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_public_playlist_continue(token: *const c_char) -> *mut c_char {
    respond(arg(token).and_then(|t| channel::playlist_continue(&t)))
}

/// Whether the account is subscribed to a channel: `{"ok": true | false | null}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_subscribed(access_token: *const c_char, channel_id: *const c_char) -> *mut c_char {
    respond(arg(access_token).and_then(|a| arg(channel_id).and_then(|id| account::subscribed(&a, &id))))
}

/// Subscribes the account to a channel (`on` non-zero) or unsubscribes it: `{"ok": null}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_subscribe(access_token: *const c_char, channel_id: *const c_char, on: i32) -> *mut c_char {
    respond(arg(access_token).and_then(|a| arg(channel_id).and_then(|id| account::subscribe(&a, &id, on != 0))))
}

/// Sets the content language (`hl`, e.g. "sv", "zh-CN") and region (`gl`, e.g. "SE")
/// of every later call; empty keeps English / US.
#[unsafe(no_mangle)]
pub extern "C" fn st_set_locale(hl: *const c_char, gl: *const c_char) {
    if let (Ok(h), Ok(g)) = (arg(hl), arg(gl)) {
        *LOCALE.write() = (h, g);
    }
}

/// Sets IPv4 only and the proxy of every later call (Settings > Network): a JSON
/// `{"ipv4_only", "proxy_type": "none" | "http" | "socks", "proxy_host", "proxy_port"}`.
/// `{"ok": null}`, or an error for JSON that isn't that (the settings are then kept).
#[unsafe(no_mangle)]
pub extern "C" fn st_set_network(json: *const c_char) -> *mut c_char {
    respond(arg(json).and_then(|j| network::parse(&j)).map(network::set))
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
    fn collects_playlist_renderers_and_the_continuation() {
        let r = json!({
            "header": { "continuationItemRenderer": { "continuationEndpoint": { "continuationCommand": { "token": "not this" } } } },
            "contents": [
                { "playlistVideoRenderer": { "videoId": "p1", "title": { "runs": [{ "text": "One" }] },
                    "shortBylineText": { "runs": [{ "text": "Chan", "navigationEndpoint": { "browseEndpoint": { "browseId": "UCx" } } }] } } },
                { "videoWithContextRenderer": { "videoId": "p2", "headline": { "runs": [{ "text": "Two" }] } } },
                { "continuationItemRenderer": { "continuationEndpoint": { "continuationCommand": { "token": "next" } } } }
            ]
        });
        let f = feed(&r);
        assert_eq!(f.videos.iter().map(|v| (v.id.as_str(), v.title.as_str())).collect::<Vec<_>>(), [("p1", "One"), ("p2", "Two")]);
        assert_eq!(f.videos[0].channel_id, "UCx");
        assert_eq!(f.continuation.as_deref(), Some("next"));
    }

    #[test]
    fn reads_a_shorts_sequence() {
        let r = json!({
            "entries": [
                { "command": { "reelWatchEndpoint": { "videoId": "s1" } } },
                { "command": { "reelWatchEndpoint": { "videoId": "s2" } } },
                { "command": { "reelWatchEndpoint": { "videoId": "s1" } } },
                { "command": { "browseEndpoint": { "browseId": "x" } } }
            ],
            "continuationEndpoint": { "continuationCommand": { "token": "more" } }
        });
        let (ids, cont) = reel_sequence(&r);
        assert_eq!(ids, ["s1", "s2"]);
        assert_eq!(cont.as_deref(), Some("more"));
        assert_eq!(short("s1").thumbnail, "https://i.ytimg.com/vi/s1/oar2.jpg");
    }

    #[test]
    #[ignore = "live network"]
    fn live_shorts_and_sign_in_code() {
        let code = account::login_start().unwrap();
        assert!(!code.user_code.is_empty() && !code.device_code.is_empty(), "{code:?}");
        assert!(code.verification_url.contains(&code.user_code.replace(' ', "+")), "{code:?}");
        println!("sign-in code {} at {} (every {} s, {} s)", code.user_code, code.verification_url, code.interval, code.expires_in);
        // the code isn't approved, so polling it waits
        assert_eq!(account::login_poll(&code.device_code).unwrap(), account::LoginPoll::Pending);

        let first = shorts_feed(None).unwrap();
        assert!(first.videos.len() >= 5 && first.videos.iter().all(|v| v.id.len() == 11), "{first:?}");
        assert!(first.continuation.is_some());
        let more = shorts_feed(first.continuation.as_deref()).unwrap();
        assert!(!more.videos.is_empty(), "{more:?}");
        println!("{} Shorts, then {} more", first.videos.len(), more.videos.len());
        let p = playback(&first.videos[0].id).unwrap();
        assert!(p.hls_url.starts_with("https://"), "{p:?}");
        println!("Short {}: {} / {} ({} s)", p.id, p.title, p.channel, p.seconds);
    }

    #[test]
    #[ignore = "live network"]
    fn live_search_in_another_language() {
        *LOCALE.write() = ("sv".into(), "SE".into());
        let found = search("big buck bunny");
        let related = watch("aqz-KE-bpKQ").map(|w| w.related);
        *LOCALE.write() = (String::new(), String::new());
        let (found, related) = (found.unwrap(), related.unwrap());
        for list in [&found, &related] {
            let with_meta = list.iter().filter(|v| !v.views.is_empty() && !v.published.is_empty() && !v.channel.is_empty()).count();
            assert!(with_meta * 2 > list.len(), "{:?}", list.iter().take(3).collect::<Vec<_>>());
        }
        println!("sv: {} | {} | {}", related[0].channel, related[0].views, related[0].published);
    }

    #[test]
    #[ignore = "live network"]
    fn live_comments_and_channel_lookups() {
        // a Short's watch page has its comments too
        let first = shorts_feed(None).unwrap();
        let w = watch(&first.videos[0].id).unwrap();
        println!("Short {}: {} likes, {} comments", first.videos[0].id, w.likes, w.comment_count);
        assert!(w.comments_token.is_some() && !w.comment_count.is_empty() && !w.likes.is_empty(), "{w:?}");
        let w = watch("aqz-KE-bpKQ").unwrap();
        let page = comments::comments(w.comments_token.as_deref().expect("comments token"), None).unwrap();
        assert!(page.comments.len() >= 5, "{page:?}");
        // an author can come without a name (only the picture), so only most have one
        assert!(page.comments.iter().all(|c| !c.text.is_empty() && !c.author_avatar.is_empty()), "{page:?}");
        assert!(page.comments.iter().filter(|c| !c.author.is_empty()).count() * 2 > page.comments.len(), "{page:?}");
        assert!(page.continuation.is_some() && !page.count.is_empty(), "{page:?}");
        let more = comments::comments(page.continuation.as_deref().unwrap(), None).unwrap();
        assert!(!more.comments.is_empty());
        let with_replies = page.comments.iter().chain(&more.comments).find(|c| c.replies_token.is_some()).expect("a comment with replies");
        let replies = comments::comments(with_replies.replies_token.as_deref().unwrap(), None).unwrap();
        assert!(!replies.comments.is_empty(), "{replies:?}");
        println!("{} comments; first: {:?}; {} replies to {}", page.count, page.comments[0], replies.comments.len(), with_replies.author);

        let a = channel_avatar(&w.channel_id).unwrap().expect("avatar");
        assert!(a.starts_with("https://") && !a.contains("=s900"), "{a}");
        // a name can belong to several channels ("Blender" finds another one first): only
        // that one is found
        let (id, by_name) = channel_by_name(&w.channel).unwrap().expect("channel by name");
        assert!(id.starts_with("UC"), "{id}");
        assert!(by_name.starts_with("https://"), "{by_name}");
        println!("{} ({id}): {a} / {by_name}", w.channel);
    }

    #[test]
    fn storyboard_spec() {
        let spec = "https://i.ytimg.com/sb/ID/storyboard3_L$L/$N.jpg?sqp=X|48#27#100#10#10#0#default#rs$A|80#45#61#10#10#10000#M$M#rs$B|160#90#61#5#5#10000#M$M#rs$C";
        let r = json!({ "storyboards": { "playerStoryboardSpecRenderer": { "spec": spec } } });
        assert_eq!(
            storyboard(&r),
            Some(Storyboard {
                url: "https://i.ytimg.com/sb/ID/storyboard3_L2/M$M.jpg?sqp=X&sigh=rs$C".into(),
                width: 160,
                height: 90,
                count: 61,
                cols: 5,
                rows: 5,
                interval_ms: 10000,
            })
        );
        assert_eq!(storyboard(&json!({})), None);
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
        let sb = p.storyboard.as_ref().expect("storyboard");
        assert!(sb.url.contains("$M") && sb.url.contains("sigh=") && sb.interval_ms > 0, "{sb:?}");
        // the first sheet is a picture
        let sheet = agent().unwrap().get(&sb.url.replace("$M", "0")).call().unwrap().body_mut().read_to_vec().unwrap();
        assert!(sheet.starts_with(&[0xff, 0xd8]) || sheet.starts_with(b"RIFF"), "{} bytes", sheet.len());
        println!("storyboard {}x{} {}x{} every {} ms: {} byte sheet", sb.width, sb.height, sb.cols, sb.rows, sb.interval_ms, sheet.len());
        println!("{} / {} -> {}", p.title, p.channel, &p.hls_url[..60.min(p.hls_url.len())]);
    }

    #[test]
    #[ignore = "live network"]
    fn live_captions_and_dubbed_audio() {
        // MrBeast's Squid Game video: uploaded and auto-generated captions, and auto-dubs
        let p = playback("0e3GPea1Tyg").unwrap();
        let asr = p.captions.iter().find(|c| c.auto && c.lang == "en").expect("auto-generated English");
        assert!(p.captions.iter().any(|c| !c.auto && c.lang == "en"), "{:?}", p.captions);
        assert_eq!(asr.name, "English (auto-generated)");
        let cues = captions::cues(&asr.url).unwrap();
        assert!(cues.len() > 50 && cues.windows(2).all(|w| w[0].start <= w[1].start), "{:?}", cues.first());
        let audio = captions::audio_tracks(&p.hls_url).unwrap();
        let original: Vec<_> = audio.iter().filter(|a| a.role == "original").collect();
        assert_eq!(original.len(), 1, "{audio:?}");
        assert!(original[0].lang.starts_with("en") && audio.len() > 5, "{audio:?}");
        println!("{} captions; {} cues, first {:?}; {} audio tracks, original {:?}", p.captions.len(), cues.len(), cues[0], audio.len(), original[0]);
        // in another content language the names change, the original is still marked
        *LOCALE.write() = ("ar".into(), "SA".into());
        let p = playback("0e3GPea1Tyg");
        *LOCALE.write() = (String::new(), String::new());
        let audio = captions::audio_tracks(&p.unwrap().hls_url).unwrap();
        let original: Vec<_> = audio.iter().filter(|a| a.role == "original").collect();
        assert!(original.len() == 1 && original[0].lang.starts_with("en"), "{audio:?}");
        println!("ar: original {:?}", original[0]);
        // a video with only auto-generated captions (none in its HLS manifest) and one audio track
        let p = playback("aqz-KE-bpKQ").unwrap();
        assert!(p.captions.iter().all(|c| c.auto) && !p.captions.is_empty(), "{:?}", p.captions);
        assert!(!captions::cues(&p.captions[0].url).unwrap().is_empty());
        assert!(captions::audio_tracks(&p.hls_url).unwrap().len() <= 1);
    }
}
