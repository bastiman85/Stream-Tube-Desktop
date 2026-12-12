//! Sign-in with YouTube's TV device flow, and what the signed-in account sees: its
//! home and subscriptions feeds and its playlists. The desktop app's `src/api/auth.rs`,
//! trimmed: the core keeps nothing on disk, so the app keeps the refresh token (in the
//! Keychain) and passes an access token to every signed-in call.

use crate::{Feed, Video, best_thumb, collect_videos, continuation, feed, find, find_all, https, is_ad, post_json, post_json_status, text};
use anyhow::{Result, anyhow};
use serde::Serialize;
use serde_json::{Value, json};

// Public OAuth client of the YouTube TV app (the same as the desktop app's).
const CLIENT_ID: &str = "861556708454-d6dlm3lh05idd8npek18k6be8ba3oc68.apps.googleusercontent.com";
const CLIENT_SECRET: &str = "SboVhoG9s0rNafixCSGGKXAT";
const SCOPE: &str = "http://gdata.youtube.com https://www.googleapis.com/auth/youtube-paid-content";
const TV_VERSION: &str = "7.20251120.13.00";
// YouTube's own activation page: unlike google.com/device it lets the user pick a brand account.
const ACTIVATE_URL: &str = "https://www.youtube.com/activate";
const TV_UA: &str = "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/25.lts.30.1034943-gold (unlike Gecko), Unknown_TV_Unknown_0/Unknown (Unknown, Unknown)";

/// What the user approves at youtube.com/activate.
#[derive(Serialize, Debug, Clone)]
pub struct DeviceCode {
    pub user_code: String,
    /// the activation page with the code filled in
    pub verification_url: String,
    pub device_code: String,
    /// seconds between polls
    pub interval: u64,
    /// seconds the code lives
    pub expires_in: u64,
}

/// Where a sign-in stands.
#[derive(Serialize, Debug, Clone, PartialEq)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum LoginPoll {
    Pending,
    /// poll less often
    SlowDown,
    Denied,
    Expired,
    Approved { refresh_token: String, access_token: String, expires_in: u64 },
}

#[derive(Serialize, Debug, Clone)]
pub struct Token {
    pub access_token: String,
    pub expires_in: u64,
}

#[derive(Serialize, Debug, Clone, Default, PartialEq)]
pub struct Account {
    pub name: String,
    pub handle: Option<String>,
    pub avatar: Option<String>,
}

/// One of the account's playlists.
#[derive(Serialize, Debug, Clone, Default, PartialEq)]
pub struct Playlist {
    pub id: String,
    pub title: String,
    pub thumbnail: String,
    /// "12 videos" and the like, as YouTube words it
    pub count: String,
}

#[derive(Serialize, Debug, Clone, Default)]
pub struct PlaylistPage {
    pub title: String,
    pub count: String,
    pub owner: String,
    pub videos: Vec<Video>,
    pub continuation: Option<String>,
}

fn oauth_post(url: &str, body: Value) -> Result<(u16, Value)> {
    post_json_status(url, &body, &[("User-Agent", TV_UA)])
}

/// A fresh random device id, 32 hex digits (std's per-instance hash keys are random).
fn device_id() -> String {
    use std::hash::{BuildHasher, Hasher};
    let nanos = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos() as u64).unwrap_or(0);
    (0..2u64)
        .map(|i| {
            let mut h = std::collections::hash_map::RandomState::new().build_hasher();
            h.write_u64(nanos ^ i);
            format!("{:016x}", h.finish())
        })
        .collect()
}

/// The activation page with `user_code` filled in (query-encoded).
fn sign_in_url(user_code: &str) -> String {
    let mut q = String::new();
    for b in user_code.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => q.push(b as char),
            b' ' => q.push('+'),
            _ => q.push_str(&format!("%{b:02X}")),
        }
    }
    format!("{ACTIVATE_URL}?user_code={q}")
}

/// Step 1: a code for the user to approve at youtube.com/activate.
pub fn login_start() -> Result<DeviceCode> {
    let (_, v) = oauth_post(
        "https://www.youtube.com/o/oauth2/device/code",
        json!({ "client_id": CLIENT_ID, "scope": SCOPE, "device_id": device_id(), "device_model": "ytlr::" }),
    )?;
    let s = |k: &str| v.get(k).and_then(Value::as_str).map(str::to_string);
    let user_code = s("user_code").ok_or_else(|| anyhow!("no user code"))?;
    Ok(DeviceCode {
        verification_url: sign_in_url(&user_code),
        device_code: s("device_code").ok_or_else(|| anyhow!("no device code"))?,
        user_code,
        interval: v.get("interval").and_then(Value::as_u64).unwrap_or(5),
        expires_in: v.get("expires_in").and_then(Value::as_u64).unwrap_or(1800),
    })
}

/// Step 2: whether the user has approved the code yet.
pub fn login_poll(device_code: &str) -> Result<LoginPoll> {
    let (_, v) = oauth_post(
        "https://www.youtube.com/o/oauth2/token",
        json!({
            "client_id": CLIENT_ID, "client_secret": CLIENT_SECRET, "code": device_code,
            "grant_type": "http://oauth.net/grant_type/device/1.0"
        }),
    )?;
    poll_result(&v)
}

fn poll_result(v: &Value) -> Result<LoginPoll> {
    if let Some(err) = v.get("error").and_then(Value::as_str) {
        return match err {
            "authorization_pending" => Ok(LoginPoll::Pending),
            "slow_down" => Ok(LoginPoll::SlowDown),
            "expired_token" => Ok(LoginPoll::Expired),
            "access_denied" => Ok(LoginPoll::Denied),
            e => Err(anyhow!("Sign-in failed: {e}")),
        };
    }
    let access = v.get("access_token").and_then(Value::as_str).filter(|t| !t.is_empty()).ok_or_else(|| anyhow!("Sign-in failed: no access token"))?;
    let refresh = v.get("refresh_token").and_then(Value::as_str).filter(|t| !t.is_empty()).ok_or_else(|| anyhow!("Sign-in failed: no refresh token"))?;
    Ok(LoginPoll::Approved {
        refresh_token: refresh.to_string(),
        access_token: access.to_string(),
        expires_in: v.get("expires_in").and_then(Value::as_u64).unwrap_or(3600),
    })
}

/// A new access token for a refresh token. The error is exactly "revoked" when the
/// grant is gone (removed from the Google account page): the app then signs out.
pub fn refresh(refresh_token: &str) -> Result<Token> {
    let (status, v) = oauth_post(
        "https://www.youtube.com/o/oauth2/token",
        json!({
            "client_id": CLIENT_ID, "client_secret": CLIENT_SECRET,
            "refresh_token": refresh_token, "grant_type": "refresh_token"
        }),
    )?;
    if let Some(tok) = v.get("access_token").and_then(Value::as_str).filter(|t| !t.is_empty()) {
        return Ok(Token { access_token: tok.to_string(), expires_in: v.get("expires_in").and_then(Value::as_u64).unwrap_or(3600) });
    }
    if status == 400 || status == 401 {
        return Err(anyhow!("revoked"));
    }
    Err(anyhow!("Couldn't refresh the sign-in (HTTP {status})"))
}

/// An authorized call to the TV Innertube client.
fn tv_call(access_token: &str, endpoint: &str, mut body: Value) -> Result<Value> {
    body["context"] = json!({ "client": { "clientName": "TVHTML5", "clientVersion": TV_VERSION, "hl": crate::hl(), "gl": crate::gl() } });
    let auth = format!("Bearer {access_token}");
    post_json(
        &format!("https://www.youtube.com/youtubei/v1/{endpoint}?prettyPrint=false"),
        &body,
        &[
            ("User-Agent", TV_UA),
            ("Authorization", &auth),
            ("X-YouTube-Client-Name", "7"),
            ("X-YouTube-Client-Version", TV_VERSION),
            ("Origin", "https://www.youtube.com"),
        ],
    )
}

/// The signed-in account's name, handle and picture.
pub fn account(access_token: &str) -> Result<Account> {
    let r = tv_call(access_token, "account/accounts_list", json!({ "accountReadMask": { "returnOwner": true } }))?;
    Ok(parse_account(&r))
}

fn parse_account(r: &Value) -> Account {
    let item = find(r, "accountItem").or_else(|| find(r, "accountItemRenderer")).unwrap_or(r);
    let name = Some(text(item.get("accountName"))).filter(|s| !s.is_empty()).unwrap_or_else(|| "YouTube account".into());
    let handle = Some(text(item.get("channelHandle"))).filter(|s| !s.is_empty());
    let avatar = Some(best_thumb(item.get("accountPhoto"))).filter(|s| !s.is_empty());
    Account { name, handle, avatar }
}

/// The account's home feed (YouTube's own recommendations for it).
pub fn home(access_token: &str) -> Result<Feed> {
    Ok(with_avatars(feed(&tv_call(access_token, "browse", json!({ "browseId": "FEwhat_to_watch" }))?)))
}

/// The account's subscriptions feed: the latest videos, and on the first page YouTube's
/// "Most relevant" picks and the Shorts apart from them (`subscription_shelves`).
pub fn subscriptions(access_token: &str) -> Result<Feed> {
    let r = tv_call(access_token, "browse", json!({ "browseId": "FEsubscriptions" }))?;
    let (relevant, latest, shorts) = subscription_shelves(&r);
    // one avatar lookup for both lists of cards (Shorts show none)
    let picks = relevant.len();
    let mut cards = with_avatars(Feed { videos: [relevant, latest].concat(), ..Default::default() }).videos;
    let latest = cards.split_off(picks);
    Ok(Feed { videos: latest, continuation: continuation(&r), relevant: cards, shorts })
}

/// The TV client's subscriptions page comes in shelves: "Most relevant" (the one with a
/// heading: YouTube's picks, in no date order, so days-old videos come first), untitled
/// shelves with the latest videos, newest first, and a Shorts shelf. Without shelves (a
/// continuation page) every video is one of the latest.
fn subscription_shelves(r: &Value) -> (Vec<Video>, Vec<Video>, Vec<Video>) {
    let mut shelves = Vec::new();
    find_all(r, "shelfRenderer", &mut shelves);
    let (mut relevant, mut latest, mut shorts) = (Vec::new(), Vec::new(), Vec::new());
    if shelves.is_empty() {
        collect_videos(r, &mut latest);
    }
    for shelf in shelves {
        let is_shorts = shelf.get("tvhtml5ShelfRendererType").and_then(Value::as_str) == Some("TVHTML5_SHELF_RENDERER_TYPE_SHORTS");
        if is_shorts {
            // its tiles are TILE_CONTENT_TYPE_SHORTS, which collect_videos leaves out
            let mut tiles = Vec::new();
            find_all(shelf, "tileRenderer", &mut tiles);
            for v in tiles.into_iter().filter_map(|t| tile(t, true)) {
                if !shorts.iter().any(|o: &Video| o.id == v.id) {
                    shorts.push(v);
                }
            }
            continue;
        }
        let list = if shelf.get("headerRenderer").is_some() { &mut relevant } else { &mut latest };
        // collect_videos leaves out the ids already in the list
        collect_videos(shelf, list);
    }
    (relevant, latest, shorts)
}

/// The account's watch history, most recent first.
pub fn history(access_token: &str) -> Result<Feed> {
    let r = tv_call(access_token, "browse", json!({ "browseId": "FEhistory" }))?;
    keep_removal_tokens(&r);
    Ok(with_avatars(feed(&r)))
}

/// The next page of the watch history (`browse_continue`, keeping its removal tokens).
pub fn history_continue(access_token: &str, token: &str) -> Result<Feed> {
    let r = tv_call(access_token, "browse", json!({ "continuation": token }))?;
    keep_removal_tokens(&r);
    Ok(with_avatars(feed(&r)))
}

/// Each history video's "Remove from watch history" feedback token, by video id, from
/// the history pages loaded so far (the desktop app's `auth::removal_tokens`).
fn removal_tokens() -> &'static parking_lot::Mutex<std::collections::HashMap<String, String>> {
    static TOKENS: std::sync::OnceLock<parking_lot::Mutex<std::collections::HashMap<String, String>>> = std::sync::OnceLock::new();
    TOKENS.get_or_init(Default::default)
}

fn keep_removal_tokens(r: &Value) {
    let found = history_removal_tokens(r);
    if !found.is_empty() {
        removal_tokens().lock().extend(found);
    }
}

/// (video id, removal token) for every tile of a watch history response. A tile's menu
/// item for it is a feedback item that hides the tile (`hideEnclosingContainer`), or has
/// the delete icon; its label is in the account's language ("Ta bort från
/// visningshistoriken"), so it is only a last resort. Only for history responses: in
/// other feeds a hiding item is "Not interested".
fn history_removal_tokens(r: &Value) -> Vec<(String, String)> {
    fn token(tile: &Value) -> Option<String> {
        let mut items = Vec::new();
        find_all(tile, "menuServiceItemRenderer", &mut items);
        items.into_iter().find_map(|item| {
            let feedback = find(item, "feedbackEndpoint")?;
            let token = feedback.get("feedbackToken")?.as_str()?;
            let hides = feedback.pointer("/uiActions/hideEnclosingContainer").and_then(Value::as_bool) == Some(true);
            let icon = find(item, "iconType").and_then(Value::as_str);
            let label = text(item.get("text")).to_lowercase();
            (hides || matches!(icon, Some("DELETE" | "REMOVE_FROM_HISTORY")) || label.contains("history") || label.contains("remove"))
                .then(|| token.to_string())
        })
    }
    let mut tiles = Vec::new();
    find_all(r, "tileRenderer", &mut tiles);
    tiles
        .into_iter()
        .filter_map(|t| {
            let id = t
                .pointer("/onSelectCommand/watchEndpoint/videoId")
                .or_else(|| t.get("contentId"))
                .and_then(Value::as_str)?;
            Some((id.to_string(), token(t)?))
        })
        .collect()
}

/// Removes a video from the account's watch history, with the token its history tile
/// came with. A video not on a page loaded since launch: the first page is read again.
pub fn remove_from_history(access_token: &str, video_id: &str) -> Result<()> {
    let known = || removal_tokens().lock().get(video_id).cloned();
    let token = match known() {
        Some(t) => t,
        None => {
            history(access_token)?;
            known().ok_or_else(|| anyhow!("Reload your history and try again"))?
        }
    };
    let r = tv_call(access_token, "feedback", json!({ "feedbackTokens": [token] }))?;
    feedback_processed(&r)?;
    removal_tokens().lock().remove(video_id);
    Ok(())
}

fn feedback_processed(r: &Value) -> Result<()> {
    if r.pointer("/feedbackResponses/0/isProcessed").and_then(Value::as_bool) == Some(false) {
        return Err(anyhow!("YouTube didn't remove the video"));
    }
    Ok(())
}

/// Removes videos from one of the account's playlists (Watch later is "WL"), by video
/// id, 50 to a request, as the desktop app's `remove_many_from_playlist`.
pub fn remove_from_playlist(access_token: &str, playlist_id: &str, video_ids: &[String]) -> Result<()> {
    for chunk in video_ids.chunks(50) {
        let r = tv_call(access_token, "browse/edit_playlist", json!({ "playlistId": playlist_id, "actions": removal_actions(chunk) }))?;
        edit_succeeded(&r)?;
    }
    Ok(())
}

fn removal_actions(ids: &[String]) -> Vec<Value> {
    ids.iter().map(|id| json!({ "action": "ACTION_REMOVE_VIDEO_BY_VIDEO_ID", "removedVideoId": id })).collect()
}

fn edit_succeeded(r: &Value) -> Result<()> {
    match r.get("status").and_then(Value::as_str) {
        Some(s) if s != "STATUS_SUCCEEDED" => Err(anyhow!("YouTube didn't change the playlist ({s})")),
        _ => Ok(()),
    }
}

/// Adds a video to one of the account's playlists (Watch later is "WL"); taking it out
/// is `remove_from_playlist`.
pub fn add_to_playlist(access_token: &str, playlist_id: &str, video_id: &str) -> Result<()> {
    let r = tv_call(access_token, "browse/edit_playlist", json!({ "playlistId": playlist_id, "actions": [add_action(video_id)] }))?;
    edit_succeeded(&r)
}

fn add_action(video_id: &str) -> Value {
    json!({ "action": "ACTION_ADD_VIDEO", "addedVideoId": video_id })
}

/// One of the account's playlists in "Save video to...", and whether it holds the video.
#[derive(Serialize, Debug, Clone, Default, PartialEq)]
pub struct SaveOption {
    pub id: String,
    pub title: String,
    pub contains: bool,
}

/// The account's playlists a video can be saved to, each with whether it already holds
/// the video, in one request (youtube.com's "Save to playlist" dialog; the desktop app's
/// `playlists_containing`). Empty when YouTube sends the TV client no such list.
pub fn save_options(access_token: &str, video_id: &str) -> Result<Vec<SaveOption>> {
    Ok(parse_save_options(&tv_call(access_token, "playlist/get_add_to_playlist", json!({ "videoIds": [video_id] }))?))
}

fn parse_save_options(r: &Value) -> Vec<SaveOption> {
    let mut found = Vec::new();
    find_all(r, "playlistAddToOptionRenderer", &mut found);
    let mut out: Vec<SaveOption> = Vec::new();
    for o in found {
        let Some(id) = o.get("playlistId").and_then(Value::as_str) else { continue };
        if out.iter().any(|x| x.id == id) {
            continue;
        }
        out.push(SaveOption {
            id: id.to_string(),
            title: text(o.get("title")),
            contains: o.get("containsSelectedVideos").and_then(Value::as_str) == Some("ALL"),
        });
    }
    out
}

/// Whether one of the account's playlists holds a video, page by page (the desktop app's
/// `account_playlist_contains`), for when `save_options` comes back without it.
fn playlist_contains(access_token: &str, playlist_id: &str, video_id: &str) -> Result<bool> {
    let mut page = feed(&tv_call(access_token, "browse", json!({ "browseId": format!("VL{playlist_id}") }))?);
    let mut seen = std::collections::HashSet::new();
    for _ in 0..50 {
        if page.videos.iter().any(|v| v.id == video_id) {
            return Ok(true);
        }
        let Some(token) = page.continuation.filter(|t| seen.insert(t.clone())) else { return Ok(false) };
        page = feed(&tv_call(access_token, "browse", json!({ "continuation": token }))?);
    }
    Ok(false)
}

/// Android's "Save to Watch later": saves the video there, or takes it out when it is
/// there already. True when it was saved.
pub fn toggle_watch_later(access_token: &str, video_id: &str) -> Result<bool> {
    let known = save_options(access_token, video_id).ok().and_then(|o| o.into_iter().find(|o| o.id == "WL")).map(|o| o.contains);
    let saved = match known {
        Some(c) => c,
        None => playlist_contains(access_token, "WL", video_id)?,
    };
    if saved {
        remove_from_playlist(access_token, "WL", &[video_id.to_string()])?;
    } else {
        add_to_playlist(access_token, "WL", video_id)?;
    }
    Ok(!saved)
}

/// A new private playlist with the video in it: its id.
pub fn create_playlist(access_token: &str, title: &str, video_id: &str) -> Result<String> {
    let r = tv_call(access_token, "playlist/create", json!({ "title": title, "privacyStatus": "PRIVATE", "videoIds": [video_id] }))?;
    created_id(&r)
}

fn created_id(r: &Value) -> Result<String> {
    r.get("playlistId")
        .or_else(|| find(r, "playlistId"))
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .ok_or_else(|| anyhow!("YouTube didn't make the playlist"))
}

/// The next page of a signed-in feed or playlist.
pub fn browse_continue(access_token: &str, token: &str) -> Result<Feed> {
    Ok(with_avatars(feed(&tv_call(access_token, "browse", json!({ "continuation": token }))?)))
}

/// Likes ("like"), dislikes ("dislike") or clears the rating ("removelike") of a video.
pub fn rate(access_token: &str, video_id: &str, kind: &str) -> Result<()> {
    if !matches!(kind, "like" | "dislike" | "removelike") {
        return Err(anyhow!("unknown rating {kind}"));
    }
    tv_call(access_token, &format!("like/{kind}"), json!({ "target": { "videoId": video_id } }))?;
    Ok(())
}

/// Subscribes the account to a channel (`on`), or unsubscribes it (the desktop app's
/// `auth::subscribe`, on the TV client).
pub fn subscribe(access_token: &str, channel_id: &str, on: bool) -> Result<()> {
    let endpoint = if on { "subscription/subscribe" } else { "subscription/unsubscribe" };
    tv_call(access_token, endpoint, json!({ "channelIds": [channel_id] }))?;
    Ok(())
}

/// Whether the account is subscribed to a channel: the Subscribe button of the channel's
/// TV page; `None` when the page has none.
pub fn subscribed(access_token: &str, channel_id: &str) -> Result<Option<bool>> {
    Ok(parse_subscribed(&tv_call(access_token, "browse", json!({ "browseId": channel_id }))?, channel_id))
}

/// The channel's `subscribeButtonRenderer`, and its state in the page's entity updates
/// (`subscriptionStateEntity`, under the button's `subscribedEntityKey`) when there is one.
fn parse_subscribed(r: &Value, channel_id: &str) -> Option<bool> {
    let mut buttons = Vec::new();
    find_all(r, "subscribeButtonRenderer", &mut buttons);
    let button = buttons.into_iter().find(|b| b.get("channelId").and_then(Value::as_str).is_none_or(|id| id == channel_id))?;
    let key = button.get("subscribedEntityKey").and_then(Value::as_str);
    let mut mutations = Vec::new();
    find_all(r, "mutations", &mut mutations);
    let entity = mutations
        .iter()
        .filter_map(|m| m.as_array())
        .flatten()
        .filter(|m| key.is_some() && m.get("entityKey").and_then(Value::as_str) == key)
        .find_map(|m| m.pointer("/payload/subscriptionStateEntity/subscribed").and_then(Value::as_bool));
    entity.or_else(|| button.get("subscribed").and_then(Value::as_bool))
}

/// Channel avatars found so far, for as long as the app runs. Keys: "id:<channel id>" ->
/// avatar url, and "name:<lowercase name>" -> "<channel id>|<avatar url>" (empty when no
/// channel has that name), as in the desktop app's `auth::avatar_cache`.
fn avatar_cache() -> &'static parking_lot::Mutex<std::collections::HashMap<String, String>> {
    static CACHE: std::sync::OnceLock<parking_lot::Mutex<std::collections::HashMap<String, String>>> = std::sync::OnceLock::new();
    CACHE.get_or_init(Default::default)
}

fn name_key(n: &str) -> String {
    format!("name:{}", n.trim().to_lowercase())
}

/// TV feed tiles carry no channel avatar: each channel's is looked up once (by id, or by
/// name when the tile has no id), all at the same time (the desktop app's `fill_avatars`).
fn with_avatars(mut feed: Feed) -> Feed {
    let cache = avatar_cache();
    let (by_id, by_name) = {
        let mut c = cache.lock();
        let (mut by_id, mut by_name) = (Vec::<String>::new(), Vec::<String>::new());
        for v in &feed.videos {
            if !v.channel_id.is_empty() && !v.avatar.is_empty() {
                c.entry(format!("id:{}", v.channel_id)).or_insert_with(|| v.avatar.clone());
            } else if !v.channel_id.is_empty() {
                if !c.contains_key(&format!("id:{}", v.channel_id)) && !by_id.contains(&v.channel_id) {
                    by_id.push(v.channel_id.clone());
                }
            } else if !v.channel.is_empty() && !c.contains_key(&name_key(&v.channel)) && !by_name.contains(&v.channel) {
                by_name.push(v.channel.clone());
            }
        }
        (by_id, by_name)
    };
    if !by_id.is_empty() || !by_name.is_empty() {
        let found: Vec<(String, String)> = std::thread::scope(|s| {
            let mut jobs = Vec::new();
            for id in &by_id {
                jobs.push(s.spawn(move || crate::channel_avatar(id).ok().flatten().map(|a| vec![(format!("id:{id}"), a)]).unwrap_or_default()));
            }
            for name in &by_name {
                jobs.push(s.spawn(move || match crate::channel_by_name(name) {
                    Ok(Some((id, a))) => vec![(name_key(name), format!("{id}|{a}")), (format!("id:{id}"), a)],
                    // misses are kept too, so a name isn't searched on every load
                    Ok(None) => vec![(name_key(name), String::new())],
                    Err(_) => vec![],
                }));
            }
            jobs.into_iter().filter_map(|j| j.join().ok()).flatten().collect()
        });
        let mut c = cache.lock();
        if c.len() > 5000 {
            c.clear();
        }
        c.extend(found);
    }
    let c = cache.lock();
    for v in feed.videos.iter_mut().filter(|v| v.avatar.is_empty()) {
        if !v.channel_id.is_empty() {
            v.avatar = c.get(&format!("id:{}", v.channel_id)).cloned().unwrap_or_default();
        } else if let Some((id, a)) = c.get(&name_key(&v.channel)).and_then(|e| e.split_once('|')) {
            v.channel_id = id.to_string();
            v.avatar = a.to_string();
        }
    }
    feed
}

/// The account's playlists, its own and saved ones, Watch later and Liked videos among them.
pub fn playlists(access_token: &str) -> Result<Vec<Playlist>> {
    Ok(parse_playlists(&tv_call(access_token, "browse", json!({ "browseId": "FEplaylist_aggregation" }))?))
}

/// The tile's text lines without the "•" separators.
fn tile_lines(md: &Value) -> Vec<String> {
    let mut lines = Vec::new();
    find_all(md, "lineItemRenderer", &mut lines);
    lines.iter().map(|l| text(l.get("text"))).map(|s| s.trim().to_string()).filter(|s| !s.is_empty() && s != "•").collect()
}

fn parse_playlists(r: &Value) -> Vec<Playlist> {
    let mut tiles = Vec::new();
    find_all(r, "tileRenderer", &mut tiles);
    let mut out: Vec<Playlist> = Vec::new();
    for t in tiles {
        if t.get("contentType").and_then(Value::as_str) != Some("TILE_CONTENT_TYPE_PLAYLIST") {
            continue;
        }
        let Some(id) = t.get("contentId").and_then(Value::as_str) else { continue };
        if out.iter().any(|p| p.id == id) {
            continue;
        }
        let md = t.pointer("/metadata/tileMetadataRenderer");
        let lines = md.map(tile_lines).unwrap_or_default();
        out.push(Playlist {
            id: id.to_string(),
            title: text(md.and_then(|m| m.get("title"))),
            thumbnail: t
                .pointer("/header/tileHeaderRenderer/thumbnail/thumbnails")
                .and_then(Value::as_array)
                .and_then(|a| a.last())
                .and_then(|x| x.get("url"))
                .and_then(Value::as_str)
                .map(https)
                .unwrap_or_default(),
            count: lines.iter().find(|l| l.to_lowercase().contains("video")).cloned().unwrap_or_else(|| lines.join(" • ")),
        });
    }
    out
}

/// A playlist as the account sees it (private ones, WL and LL too).
pub fn playlist(access_token: &str, playlist_id: &str) -> Result<PlaylistPage> {
    let r = tv_call(access_token, "browse", json!({ "browseId": format!("VL{playlist_id}") }))?;
    Ok(parse_playlist(&r))
}

fn parse_playlist(r: &Value) -> PlaylistPage {
    let Feed { videos, continuation, .. } = feed(r);
    let mut page = PlaylistPage { videos, continuation, ..Default::default() };
    if let Some(m) = find(r, "entityMetadataRenderer") {
        page.title = text(m.get("title"));
        let parts = tile_lines(m);
        page.count = parts.iter().find(|p| p.to_lowercase().contains("video")).cloned().unwrap_or_default();
        page.owner = parts.first().filter(|p| !p.to_lowercase().contains("video")).cloned().unwrap_or_default();
    }
    page
}

/// A TV client tile (home, subscriptions, playlists): the desktop app's `parse_tile`, videos only.
pub(crate) fn from_tile(t: &Value) -> Option<Video> {
    tile(t, false)
}

/// A tile as a video; Shorts tiles (`TILE_CONTENT_TYPE_SHORTS`) only when `shorts` (the
/// subscriptions page's Shorts shelf: other lists leave Shorts out).
fn tile(t: &Value, shorts: bool) -> Option<Video> {
    if is_ad(t) {
        return None;
    }
    let ctype = t.get("contentType").and_then(Value::as_str).unwrap_or("");
    let short = shorts && ctype == "TILE_CONTENT_TYPE_SHORTS";
    if !ctype.is_empty() && ctype != "TILE_CONTENT_TYPE_VIDEO" && !short {
        return None;
    }
    // a show tile opens the show's page, not a video
    if t.pointer("/onSelectCommand/browseEndpoint").is_some() {
        return None;
    }
    let id = t
        .get("contentId")
        .and_then(Value::as_str)
        .or_else(|| t.pointer("/onSelectCommand/watchEndpoint/videoId").and_then(Value::as_str))?
        .to_string();
    let meta = t.pointer("/metadata/tileMetadataRenderer")?;
    let mut thumbnail = best_thumb(t.pointer("/header/tileHeaderRenderer/thumbnail"));
    if thumbnail.is_empty() {
        thumbnail = format!("https://i.ytimg.com/vi/{id}/hqdefault.jpg");
    }
    let mut overlays = Vec::new();
    find_all(t, "thumbnailOverlayTimeStatusRenderer", &mut overlays);
    let badge = overlays.first().map(|o| text(o.get("text"))).unwrap_or_default();
    let is_live = overlays.iter().any(|o| o.get("style").and_then(Value::as_str) == Some("LIVE"));
    let mut parts: Vec<String> = Vec::new();
    let mut channel_id = String::new();
    for line in meta.get("lines").and_then(Value::as_array).into_iter().flatten() {
        for item in line.pointer("/lineRenderer/items").and_then(Value::as_array).into_iter().flatten() {
            let r = item.get("lineItemRenderer").unwrap_or(item);
            if channel_id.is_empty() {
                if let Some(b) = find(r, "browseEndpoint").and_then(|b| b.get("browseId")).and_then(Value::as_str) {
                    channel_id = b.to_string();
                }
            }
            let tx = text(r.get("text"));
            let tx = tx.trim().trim_matches('•').trim();
            if !tx.is_empty() {
                parts.push(tx.to_string());
            }
        }
    }
    // the date reads as a relative time, the views mention views (or start with a
    // number after the channel), and the channel is the rest, first
    let low = |p: &String| p.to_lowercase();
    let published = parts.iter().find(|p| low(p).contains("ago") || low(p).contains("streamed")).cloned().unwrap_or_default();
    let views = parts
        .iter()
        .find(|p| low(p).contains("view") || low(p).contains("watching"))
        .or_else(|| parts.iter().skip(1).find(|p| **p != published && p.starts_with(|c: char| c.is_ascii_digit())))
        .cloned()
        .unwrap_or_default();
    let channel = parts.iter().find(|p| **p != views && **p != published).cloned().unwrap_or_default();
    // another content language: the date is the last line after the channel and views
    let published = if published.is_empty() && parts.len() >= 3 {
        parts.iter().rev().find(|p| **p != channel && **p != views).cloned().unwrap_or_default()
    } else {
        published
    };
    let is_length = !badge.is_empty() && badge.contains(':') && badge.chars().all(|c| c.is_ascii_digit() || c == ':');
    Some(Video {
        id,
        title: text(meta.get("title")),
        channel,
        channel_id,
        avatar: String::new(),
        length: if is_length { badge } else { String::new() },
        views,
        published,
        thumbnail,
        is_live,
        progress: crate::progress(t),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn line(t: &str) -> Value {
        json!({ "lineItemRenderer": { "text": { "runs": [{ "text": t }] } } })
    }

    /// The TV subscriptions page's shelves, as it came on 2026-12-11: "Most relevant" with
    /// a heading, untitled shelves of the latest videos, and the Shorts shelf.
    #[test]
    fn subscription_shelves_split_picks_latest_and_shorts() {
        let tile = |id: &str| json!({ "tileRenderer": { "contentType": "TILE_CONTENT_TYPE_VIDEO", "contentId": id, "metadata": { "tileMetadataRenderer": { "title": { "simpleText": id } } } } });
        let shelf = |extra: Value, ids: &[&str]| {
            let mut s = json!({ "content": { "horizontalListRenderer": { "items": ids.iter().map(|i| tile(i)).collect::<Vec<_>>() } } });
            s.as_object_mut().unwrap().extend(extra.as_object().unwrap().clone());
            json!({ "shelfRenderer": s })
        };
        let r = json!({ "contents": { "tvBrowseRenderer": { "content": { "tvSurfaceContentRenderer": { "content": { "sectionListRenderer": { "contents": [
            shelf(json!({ "headerRenderer": { "shelfHeaderRenderer": { "avatarLockup": { "avatarLockupRenderer": { "title": { "runs": [{ "text": "Mest relevanta" }] } } } } } }), &["old", "new1"]),
            shelf(json!({ "tvhtml5Metadata": { "retainShelfIndex": true } }), &["new1", "new2"]),
            shelf(json!({ "tvhtml5Metadata": { "retainShelfIndex": true } }), &["new3"]),
            json!({ "shelfRenderer": {
                "tvhtml5ShelfRendererType": "TVHTML5_SHELF_RENDERER_TYPE_SHORTS", "headerRenderer": { "shelfHeaderRenderer": {} },
                "content": { "horizontalListRenderer": { "items": [{ "tileRenderer": { "contentType": "TILE_CONTENT_TYPE_SHORTS", "contentId": "s1", "metadata": { "tileMetadataRenderer": { "title": { "simpleText": "s1" } } } } }] } }
            } }),
        ] } } } } } } });
        let ids = |v: &[Video]| v.iter().map(|x| x.id.clone()).collect::<Vec<_>>();
        let (relevant, latest, shorts) = subscription_shelves(&r);
        assert_eq!(ids(&relevant), ["old", "new1"]);
        // a pick that is also among the latest stays in both
        assert_eq!(ids(&latest), ["new1", "new2", "new3"]);
        // Shorts tiles count only in the Shorts shelf
        assert_eq!(ids(&shorts), ["s1"]);
        assert!(from_tile(&json!({ "contentType": "TILE_CONTENT_TYPE_SHORTS", "contentId": "s1", "metadata": { "tileMetadataRenderer": {} } })).is_none());
        // a continuation page has no shelves: all of it is the latest
        let (relevant, latest, shorts) = subscription_shelves(&json!({ "continuationContents": { "items": [tile("x"), tile("y")] } }));
        assert!(relevant.is_empty() && shorts.is_empty());
        assert_eq!(ids(&latest), ["x", "y"]);
    }

    #[test]
    fn opens_the_activation_page_with_the_code_filled_in() {
        assert_eq!(sign_in_url("HDZ-QKX-JSMD"), "https://www.youtube.com/activate?user_code=HDZ-QKX-JSMD");
        assert_eq!(sign_in_url("A&B C"), "https://www.youtube.com/activate?user_code=A%26B+C");
        let id = device_id();
        assert!(id.len() == 32 && id.chars().all(|c| c.is_ascii_hexdigit()), "{id}");
        assert_ne!(id, device_id());
    }

    #[test]
    fn reads_every_poll_answer() {
        assert_eq!(poll_result(&json!({ "error": "authorization_pending" })).unwrap(), LoginPoll::Pending);
        assert_eq!(poll_result(&json!({ "error": "slow_down" })).unwrap(), LoginPoll::SlowDown);
        assert_eq!(poll_result(&json!({ "error": "expired_token" })).unwrap(), LoginPoll::Expired);
        assert_eq!(poll_result(&json!({ "error": "access_denied" })).unwrap(), LoginPoll::Denied);
        assert!(poll_result(&json!({ "error": "invalid_client" })).is_err());
        assert!(poll_result(&json!({ "access_token": "a" })).is_err(), "a grant without a refresh token can't be kept");
        let ok = poll_result(&json!({ "access_token": "a", "refresh_token": "r", "expires_in": 3599 })).unwrap();
        assert_eq!(ok, LoginPoll::Approved { refresh_token: "r".into(), access_token: "a".into(), expires_in: 3599 });
        assert_eq!(
            serde_json::to_value(&ok).unwrap(),
            json!({ "status": "approved", "refresh_token": "r", "access_token": "a", "expires_in": 3599 })
        );
        assert_eq!(serde_json::to_value(LoginPoll::SlowDown).unwrap(), json!({ "status": "slow_down" }));
    }

    #[test]
    fn reads_the_account() {
        let r = json!({ "contents": [{ "accountSectionListRenderer": { "contents": [{ "accountItem": {
            "accountName": { "simpleText": "Ada" },
            "channelHandle": { "simpleText": "@ada" },
            "accountPhoto": { "thumbnails": [{ "url": "//a/s88", "width": 88 }, { "url": "//a/s176", "width": 176 }] }
        } }] } }] });
        assert_eq!(parse_account(&r), Account { name: "Ada".into(), handle: Some("@ada".into()), avatar: Some("https://a/s176".into()) });
        assert_eq!(parse_account(&json!({})).name, "YouTube account");
    }

    #[test]
    fn reads_tv_video_tiles() {
        let tile = json!({
            "contentType": "TILE_CONTENT_TYPE_VIDEO", "contentId": "vid",
            "header": { "tileHeaderRenderer": { "thumbnail": { "thumbnails": [{ "url": "https://t/1.jpg", "width": 480 }] },
                "thumbnailOverlays": [{ "thumbnailOverlayTimeStatusRenderer": { "text": { "simpleText": "12:34" }, "style": "DEFAULT" } }] } },
            "metadata": { "tileMetadataRenderer": { "title": { "simpleText": "A video" }, "lines": [
                { "lineRenderer": { "items": [{ "lineItemRenderer": { "text": { "runs": [{ "text": "Channel",
                    "navigationEndpoint": { "browseEndpoint": { "browseId": "UCabc" } } }] } } }] } },
                { "lineRenderer": { "items": [line("1.2M views"), line("•"), line("3 days ago")] } }
            ] } }
        });
        let v = from_tile(&tile).unwrap();
        assert_eq!(
            (v.id.as_str(), v.title.as_str(), v.channel.as_str(), v.channel_id.as_str(), v.views.as_str(), v.published.as_str(), v.length.as_str(), v.thumbnail.as_str()),
            ("vid", "A video", "Channel", "UCabc", "1.2M views", "3 days ago", "12:34", "https://t/1.jpg")
        );
        let mut live = tile.clone();
        live["header"]["tileHeaderRenderer"]["thumbnailOverlays"][0]["thumbnailOverlayTimeStatusRenderer"] = json!({ "text": { "simpleText": "LIVE" }, "style": "LIVE" });
        let l = from_tile(&live).unwrap();
        assert!(l.is_live && l.length.is_empty());
        // playlists and shows aren't videos
        assert!(from_tile(&json!({ "contentType": "TILE_CONTENT_TYPE_PLAYLIST", "contentId": "PL1", "metadata": { "tileMetadataRenderer": {} } })).is_none());
        let mut show = tile.clone();
        show["onSelectCommand"] = json!({ "browseEndpoint": { "browseId": "VLPLshow" } });
        assert!(from_tile(&show).is_none());
        // a feed of tiles, through the shared collector
        let f = feed(&json!({ "contents": [{ "shelfRenderer": { "content": { "horizontalListRenderer": { "items": [{ "tileRenderer": tile }] } } } }],
            "continuationContents": { "nextContinuationData": { "continuation": "tv-next" } } }));
        assert_eq!(f.videos.len(), 1);
        assert_eq!(f.continuation.as_deref(), Some("tv-next"));
    }

    #[test]
    fn reads_the_playlists_and_a_playlist() {
        let pl = |id: &str, title: &str, count: &str| json!({ "tileRenderer": {
            "contentType": "TILE_CONTENT_TYPE_PLAYLIST", "contentId": id,
            "header": { "tileHeaderRenderer": { "thumbnail": { "thumbnails": [{ "url": "//t/small" }, { "url": "//t/big" }] } } },
            "metadata": { "tileMetadataRenderer": { "title": { "simpleText": title }, "lines": [{ "lineRenderer": { "items": [line("Private"), line("•"), line(count)] } }] } }
        } });
        let r = json!({ "contents": [pl("WL", "Watch later", "12 videos"), pl("LL", "Liked videos", "3 videos"), pl("PL1", "Mine", "1 video"), pl("WL", "dup", "")] });
        let lists = parse_playlists(&r);
        assert_eq!(lists.len(), 3);
        assert_eq!(lists[0], Playlist { id: "WL".into(), title: "Watch later".into(), thumbnail: "https://t/big".into(), count: "12 videos".into() });
        assert_eq!(lists[2].count, "1 video");

        let page = parse_playlist(&json!({
            "header": { "entityMetadataRenderer": { "title": { "simpleText": "Mine" }, "lines": [{ "lineRenderer": { "items": [line("Ada"), line("•"), line("2 videos")] } }] } },
            "contents": [
                { "tileRenderer": { "contentType": "TILE_CONTENT_TYPE_VIDEO", "contentId": "a", "metadata": { "tileMetadataRenderer": { "title": { "simpleText": "A" } } } } },
                { "tileRenderer": { "contentType": "TILE_CONTENT_TYPE_VIDEO", "contentId": "b", "metadata": { "tileMetadataRenderer": { "title": { "simpleText": "B" } } } } }
            ]
        }));
        assert_eq!((page.title.as_str(), page.count.as_str(), page.owner.as_str()), ("Mine", "2 videos", "Ada"));
        assert_eq!(page.videos.iter().map(|v| v.id.as_str()).collect::<Vec<_>>(), ["a", "b"]);
        assert_eq!(page.videos[0].thumbnail, "https://i.ytimg.com/vi/a/hqdefault.jpg");
    }

    /// A history tile like the TV client's: its long-press menu holds feedback items.
    fn history_tile(id: &str, items: Value) -> Value {
        json!({ "tileRenderer": {
            "contentType": "TILE_CONTENT_TYPE_VIDEO", "contentId": id,
            "onSelectCommand": { "watchEndpoint": { "videoId": id } },
            "metadata": { "tileMetadataRenderer": { "title": { "simpleText": id } } },
            "onLongPressCommand": { "showMenuCommand": { "menu": { "menuRenderer": { "items": items } } } }
        } })
    }

    fn menu_item(label: &str, endpoint: Value) -> Value {
        json!({ "menuServiceItemRenderer": { "text": { "runs": [{ "text": label }] }, "serviceEndpoint": endpoint } })
    }

    #[test]
    fn finds_the_history_removal_token_in_any_language() {
        let save = menu_item("Spara i Titta senare", json!({ "playlistEditEndpoint": { "playlistId": "WL" } }));
        let hide = |t: &str| json!({ "feedbackEndpoint": { "feedbackToken": t, "uiActions": { "hideEnclosingContainer": true } } });
        let r = json!({ "contents": [{ "gridRenderer": { "items": [
            // Swedish label: only the hiding feedback item tells it apart
            history_tile("sv", json!([save, menu_item("Ta bort från visningshistoriken", hide("tok-sv"))])),
            // a feedback item that doesn't hide, but carries the delete icon
            history_tile("icon", json!([{ "menuServiceItemRenderer": { "text": { "simpleText": "Entfernen" }, "icon": { "iconType": "DELETE" },
                "serviceEndpoint": { "feedbackEndpoint": { "feedbackToken": "tok-icon" } } } }])),
            // English label, as the desktop app first matched it
            history_tile("en", json!([menu_item("Remove from watch history", json!({ "feedbackEndpoint": { "feedbackToken": "tok-en" } }))])),
            // no feedback item at all: nothing to remove it with
            history_tile("none", json!([save])),
            // a feedback item that neither hides nor says so isn't taken
            history_tile("other", json!([menu_item("Rapportera", json!({ "feedbackEndpoint": { "feedbackToken": "tok-report" } }))]))
        ] } }] });
        let found = history_removal_tokens(&r);
        assert_eq!(
            found,
            [("sv", "tok-sv"), ("icon", "tok-icon"), ("en", "tok-en")].map(|(a, b)| (a.to_string(), b.to_string())).to_vec()
        );
        // the tiles still read as videos
        assert_eq!(feed(&r).videos.iter().map(|v| v.id.as_str()).collect::<Vec<_>>(), ["sv", "icon", "en", "none", "other"]);
    }

    #[test]
    fn reads_the_removal_answers() {
        assert!(feedback_processed(&json!({ "feedbackResponses": [{ "isProcessed": true }] })).is_ok());
        assert!(feedback_processed(&json!({})).is_ok(), "older answers say nothing");
        assert!(feedback_processed(&json!({ "feedbackResponses": [{ "isProcessed": false }] })).is_err());
        assert!(edit_succeeded(&json!({ "status": "STATUS_SUCCEEDED" })).is_ok());
        assert!(edit_succeeded(&json!({})).is_ok());
        assert!(edit_succeeded(&json!({ "status": "STATUS_FAILED" })).is_err());
        let ids: Vec<String> = (0..120).map(|i| format!("v{i}")).collect();
        let chunks: Vec<Vec<Value>> = ids.chunks(50).map(removal_actions).collect();
        assert_eq!(chunks.iter().map(Vec::len).collect::<Vec<_>>(), [50, 50, 20]);
        assert_eq!(chunks[2][19], json!({ "action": "ACTION_REMOVE_VIDEO_BY_VIDEO_ID", "removedVideoId": "v119" }));
    }

    #[test]
    fn reads_how_much_of_a_tile_was_watched() {
        let tile = |overlays: Value| json!({
            "contentType": "TILE_CONTENT_TYPE_VIDEO", "contentId": "w",
            "header": { "tileHeaderRenderer": { "thumbnailOverlays": overlays } },
            "metadata": { "tileMetadataRenderer": { "title": { "simpleText": "W" } } }
        });
        let length = json!({ "thumbnailOverlayTimeStatusRenderer": { "text": { "simpleText": "9:59" } } });
        let resume = |p: Value| json!({ "thumbnailOverlayResumePlaybackRenderer": { "percentDurationWatched": p } });
        assert_eq!(from_tile(&tile(json!([length]))).unwrap().progress, 0);
        assert_eq!(from_tile(&tile(json!([length, resume(json!(37))]))).unwrap().progress, 37);
        assert_eq!(from_tile(&tile(json!([resume(json!(100))]))).unwrap().progress, 100);
        assert_eq!(from_tile(&tile(json!([resume(json!(250))]))).unwrap().progress, 100);
        let watched = json!({ "thumbnailOverlayPlaybackStatusRenderer": { "status": "PLAYBACK_STATUS_WATCHED", "texts": [{ "simpleText": "Visad" }] } });
        assert_eq!(from_tile(&tile(json!([length, watched]))).unwrap().progress, 100);
        // the length badge is still read
        assert_eq!(from_tile(&tile(json!([length, resume(json!(37))]))).unwrap().length, "9:59");
    }

    #[test]
    fn reads_whether_the_account_is_subscribed() {
        // a channel's TV page (signed out: not subscribed)
        let raw = include_str!("testdata/channel_tv.json");
        let id = "UCBJycsmduvYEL83R_U4JriQ";
        assert_eq!(parse_subscribed(&serde_json::from_str(raw).unwrap(), id), Some(false));
        // the entity has the say when the button and it differ
        let on: Value = serde_json::from_str(&raw.replace("\"subscribed\":false}}", "\"subscribed\":true}}")).unwrap();
        assert_eq!(parse_subscribed(&on, id), Some(true));
        let mut button_only: Value = serde_json::from_str(&raw.replace("\"subscribed\":false,", "\"subscribed\":true,")).unwrap();
        button_only.as_object_mut().unwrap().remove("frameworkUpdates");
        assert_eq!(parse_subscribed(&button_only, id), Some(true));
        // another channel's button, or none
        assert_eq!(parse_subscribed(&serde_json::from_str(raw).unwrap(), "UCother"), None);
        assert_eq!(parse_subscribed(&json!({}), id), None);
    }

    #[test]
    fn reads_the_save_dialog_and_a_new_playlist() {
        let opt = |id: &str, title: &str, c: &str| json!({ "playlistAddToOptionRenderer": {
            "playlistId": id, "title": { "simpleText": title }, "containsSelectedVideos": c, "privacy": "PRIVATE" } });
        let r = json!({ "contents": [{ "addToPlaylistRenderer": { "playlists": [
            opt("WL", "Watch later", "ALL"), opt("PL1", "Mine", "NONE"), opt("WL", "dup", "NONE")
        ] } }] });
        assert_eq!(
            parse_save_options(&r),
            vec![
                SaveOption { id: "WL".into(), title: "Watch later".into(), contains: true },
                SaveOption { id: "PL1".into(), title: "Mine".into(), contains: false },
            ]
        );
        assert!(parse_save_options(&json!({})).is_empty());
        assert_eq!(serde_json::to_value(&parse_save_options(&r)[1]).unwrap(), json!({ "id": "PL1", "title": "Mine", "contains": false }));

        assert_eq!(add_action("v1"), json!({ "action": "ACTION_ADD_VIDEO", "addedVideoId": "v1" }));

        assert_eq!(created_id(&json!({ "playlistId": "PLnew" })).unwrap(), "PLnew");
        assert_eq!(created_id(&json!({ "actions": [{ "openPlaylist": { "playlistId": "PLx" } }] })).unwrap(), "PLx");
        assert!(created_id(&json!({})).is_err());
    }
}
