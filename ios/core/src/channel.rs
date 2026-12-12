//! A channel's page: the header (name, handle, avatar, banner, subscribers, description),
//! its tabs, the Home tab's featured video and shelves, and each tab's items with
//! continuation paging. The desktop app's `innertube::channel` (`ChannelPage`), with the
//! Home shelves of the Android app's `YouTubeWeb.channelHome` / `Items.shelves`. Signed
//! out, on the WEB client; subscribing is the account's (`account::subscribe`).

use crate::account::Playlist;
use crate::{
    Feed, Video, best_thumb, continuation, feed, find, find_all, from_lockup, from_video_renderer, is_ad, limit_avatar, text,
    web_call,
};
use anyhow::{Result, anyhow};
use serde::Serialize;
use serde_json::{Value, json};

/// A channel's header, its tabs and its Home tab.
#[derive(Serialize, Debug, Clone, Default)]
pub struct Channel {
    pub id: String,
    pub name: String,
    /// "@mkbhd"
    pub handle: String,
    pub avatar: String,
    pub banner: String,
    /// "21.5M subscribers", as YouTube words it; empty when the channel hides it
    pub subscribers: String,
    /// "1.8K videos"
    pub video_count: String,
    /// the whole "About" text
    pub description: String,
    pub tabs: Vec<ChannelTab>,
    /// the Home tab: its featured video (the trailer or the latest upload) ...
    pub featured: Option<Video>,
    /// ... and the shelves under it, as the channel arranged them
    pub shelves: Vec<Shelf>,
}

/// One of a channel's tabs.
#[derive(Serialize, Debug, Clone, Default, PartialEq)]
pub struct ChannelTab {
    /// in the content language: "Videos", "Videolar"
    pub title: String,
    /// what the tab is in any language, the last part of its URL: "featured", "videos",
    /// "shorts", "streams", "playlists", "podcasts", "releases", "posts", "search", ...
    pub kind: String,
    /// what `channel_tab` loads it with
    pub params: Option<String>,
}

/// A Home tab shelf: a row of videos, Shorts, playlists or channels.
#[derive(Serialize, Debug, Clone, Default)]
pub struct Shelf {
    pub title: String,
    /// a row of Shorts (portrait cards)
    pub shorts: bool,
    pub videos: Vec<Video>,
    pub playlists: Vec<Playlist>,
    pub channels: Vec<ChannelRef>,
}

/// A channel a channel features.
#[derive(Serialize, Debug, Clone, Default, PartialEq)]
pub struct ChannelRef {
    pub id: String,
    pub name: String,
    pub avatar: String,
    pub subscribers: String,
}

/// A page of a tab: its videos (or Shorts), playlists and channels, and where it goes on.
#[derive(Serialize, Debug, Clone, Default)]
pub struct ChannelItems {
    pub videos: Vec<Video>,
    pub playlists: Vec<Playlist>,
    pub channels: Vec<ChannelRef>,
    pub continuation: Option<String>,
}

/// Who the cards of a channel's page belong to, for the cards that don't say.
struct Owner<'a> {
    id: &'a str,
    name: &'a str,
    avatar: &'a str,
}

fn browse(channel_id: &str, params: Option<&str>) -> Result<Value> {
    let mut body = json!({ "browseId": channel_id });
    if let Some(p) = params.filter(|p| !p.is_empty()) {
        body["params"] = json!(p);
    }
    web_call("browse", body)
}

/// The channel's header, tabs and Home tab.
pub fn channel(channel_id: &str) -> Result<Channel> {
    parse_channel(channel_id, &browse(channel_id, None)?)
}

/// A tab's first page (a `ChannelTab`'s `params`).
pub fn channel_tab(channel_id: &str, params: &str) -> Result<ChannelItems> {
    let r = browse(channel_id, Some(params))?;
    let c = parse_header(channel_id, &r);
    let content = selected_tab(&r).and_then(|t| t.get("content")).ok_or_else(|| anyhow!("This channel has no such tab"))?;
    Ok(items(content, &Owner { id: &c.id, name: &c.name, avatar: &c.avatar }))
}

/// A tab's next page; the cards that don't name their channel get this one.
pub fn channel_continue(token: &str, channel_id: &str, name: &str, avatar: &str) -> Result<ChannelItems> {
    let r = web_call("browse", json!({ "continuation": token }))?;
    Ok(items(r.get("onResponseReceivedActions").unwrap_or(&r), &Owner { id: channel_id, name, avatar }))
}

/// A channel found by its exact name (for a Short, whose player gives only the name):
/// `{"id", "avatar"}`, or none.
pub fn lookup(name: &str) -> Result<Option<ChannelRef>> {
    Ok(crate::channel_by_name(name)?.map(|(id, avatar)| ChannelRef { id, name: name.to_string(), avatar, ..Default::default() }))
}

/// A public playlist signed out (a channel's): its videos and title, on the WEB client.
pub fn playlist(playlist_id: &str) -> Result<crate::account::PlaylistPage> {
    let r = web_call("browse", json!({ "browseId": format!("VL{playlist_id}") }))?;
    Ok(parse_playlist(&r))
}

/// The next page of a public playlist (`playlist`).
pub fn playlist_continue(token: &str) -> Result<Feed> {
    let r = web_call("browse", json!({ "continuation": token }))?;
    Ok(feed(r.get("onResponseReceivedActions").unwrap_or(&r)))
}

fn parse_playlist(r: &Value) -> crate::account::PlaylistPage {
    let Feed { videos, continuation, .. } = feed(r.get("contents").unwrap_or(&Value::Null));
    let mut page = crate::account::PlaylistPage { videos, continuation, ..Default::default() };
    page.title = r.pointer("/metadata/playlistMetadataRenderer/title").and_then(Value::as_str).unwrap_or_default().to_string();
    if let Some(h) = r.pointer("/header/pageHeaderRenderer") {
        if page.title.is_empty() {
            page.title = h.get("pageTitle").and_then(Value::as_str).unwrap_or_default().to_string();
        }
        let mut parts = Vec::new();
        find_all(h, "metadataParts", &mut parts);
        let texts: Vec<String> = parts
            .iter()
            .filter_map(|p| p.as_array())
            .flatten()
            .filter_map(|p| p.pointer("/text/content").and_then(Value::as_str))
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .collect();
        page.count = texts.iter().find(|t| t.to_lowercase().contains("video")).cloned().unwrap_or_default();
        page.owner = h
            .pointer("/content/pageHeaderViewModel/metadata/contentMetadataViewModel/metadataRows/0/metadataParts/0/avatarStack/avatarStackViewModel/text/content")
            .and_then(Value::as_str)
            .map(|s| s.trim_start_matches("by ").to_string())
            .unwrap_or_default();
    } else if let Some(h) = r.pointer("/header/playlistHeaderRenderer") {
        page.count = text(h.get("numVideosText"));
        page.owner = text(h.get("ownerText"));
    }
    page
}

fn selected_tab(r: &Value) -> Option<&Value> {
    r.pointer("/contents/twoColumnBrowseResultsRenderer/tabs")?
        .as_array()?
        .iter()
        .filter_map(|t| t.get("tabRenderer").or_else(|| t.get("expandableTabRenderer")))
        .find(|t| t.get("selected").and_then(Value::as_bool) == Some(true))
}

fn parse_channel(channel_id: &str, r: &Value) -> Result<Channel> {
    let mut c = parse_header(channel_id, r);
    if c.name.is_empty() {
        return Err(anyhow!("This channel isn't available"));
    }
    if let Some(tabs) = r.pointer("/contents/twoColumnBrowseResultsRenderer/tabs").and_then(Value::as_array) {
        for t in tabs.iter().filter_map(|t| t.get("tabRenderer").or_else(|| t.get("expandableTabRenderer"))) {
            // a plain string on the WEB client
            let title = t.get("title").and_then(Value::as_str).map(str::to_string).unwrap_or_else(|| text(t.get("title")));
            if title.is_empty() {
                continue;
            }
            let params = t.pointer("/endpoint/browseEndpoint/params").and_then(Value::as_str).map(str::to_string);
            c.tabs.push(ChannelTab { kind: tab_kind(t, &title), title, params });
        }
    }
    if let Some(content) = selected_tab(r).and_then(|t| t.get("content")) {
        let owner = Owner { id: &c.id, name: &c.name, avatar: &c.avatar };
        let (featured, shelves) = home(content, &owner);
        c.featured = featured;
        c.shelves = shelves;
    }
    Ok(c)
}

/// The header's details (the desktop app's `channel`, the metadata then the page header).
fn parse_header(channel_id: &str, r: &Value) -> Channel {
    let mut c = Channel { id: channel_id.to_string(), ..Default::default() };
    if let Some(md) = r.pointer("/metadata/channelMetadataRenderer") {
        let s = |k: &str| md.get(k).and_then(Value::as_str).unwrap_or_default().to_string();
        c.name = s("title").lines().map(str::trim).collect::<Vec<_>>().join(" ");
        c.description = s("description");
        c.avatar = best_thumb(md.get("avatar"));
        if !s("externalId").is_empty() {
            c.id = s("externalId");
        }
        c.handle = s("vanityChannelUrl").rsplit('/').next().filter(|h| h.starts_with('@')).unwrap_or_default().to_string();
    }
    if let Some(ph) = r.pointer("/header/pageHeaderRenderer/content/pageHeaderViewModel") {
        if c.name.is_empty() {
            c.name = ph.pointer("/title/dynamicTextViewModel/text/content").and_then(Value::as_str).unwrap_or_default().to_string();
        }
        if c.avatar.is_empty() {
            c.avatar = best_thumb(ph.pointer("/image/decoratedAvatarViewModel/avatar/avatarViewModel/image"));
        }
        c.banner = best_thumb(ph.pointer("/banner/imageBannerViewModel/image"));
        // "@handle", then "21.5M subscribers" and "1.8K videos"; another content language
        // words them otherwise, so what is left goes in that order
        let mut rest = Vec::new();
        for row in ph.pointer("/metadata/contentMetadataViewModel/metadataRows").and_then(Value::as_array).into_iter().flatten() {
            for part in row.get("metadataParts").and_then(Value::as_array).into_iter().flatten() {
                let Some(t) = part.pointer("/text/content").and_then(Value::as_str).map(str::trim).filter(|t| !t.is_empty()) else { continue };
                let low = t.to_lowercase();
                if t.starts_with('@') {
                    c.handle = t.to_string();
                } else if low.contains("subscriber") {
                    c.subscribers = t.to_string();
                } else if low.contains("video") {
                    c.video_count = t.to_string();
                } else if t.chars().any(|ch| ch.is_ascii_digit()) {
                    rest.push(t.to_string());
                }
            }
        }
        let mut rest = rest.into_iter();
        if c.subscribers.is_empty() {
            c.subscribers = rest.next().unwrap_or_default();
        }
        if c.video_count.is_empty() {
            c.video_count = rest.next().unwrap_or_default();
        }
    } else if let Some(c4) = r.pointer("/header/c4TabbedHeaderRenderer") {
        c.banner = best_thumb(c4.get("banner"));
        c.subscribers = text(c4.get("subscriberCountText"));
        if c.avatar.is_empty() {
            c.avatar = best_thumb(c4.get("avatar"));
        }
    }
    c.avatar = limit_avatar(&c.avatar);
    c
}

/// A tab's kind from its URL ("/@name/videos" -> "videos"): titles follow the content
/// language ("Videolar", "Видео"), so they can't tell tabs apart (the desktop app's `tab_kind`).
fn tab_kind(tab: &Value, title: &str) -> String {
    tab.pointer("/endpoint/commandMetadata/webCommandMetadata/url")
        .and_then(Value::as_str)
        .and_then(|u| u.split('?').next())
        .and_then(|p| p.rsplit('/').next())
        .map(str::to_ascii_lowercase)
        .filter(|k| !k.is_empty() && !k.starts_with('@') && !k.starts_with("uc"))
        .unwrap_or_else(|| match title {
            "Home" => "featured".into(),
            "Live" => "streams".into(),
            other => other.to_ascii_lowercase(),
        })
}

/// The Home tab: the featured video, then the shelves (Android `Items.shelves`).
fn home(content: &Value, owner: &Owner) -> (Option<Video>, Vec<Shelf>) {
    let mut featured = None;
    let mut shelves = Vec::new();
    let mut sections = Vec::new();
    find_all(content, "itemSectionRenderer", &mut sections);
    for item in sections.iter().filter_map(|s| s.get("contents")?.as_array()).flatten() {
        if let Some(p) = item.get("channelVideoPlayerRenderer") {
            let Some(id) = p.get("videoId").and_then(Value::as_str) else { continue };
            let mut v = Video {
                id: id.to_string(),
                title: text(p.get("title")),
                views: text(p.get("viewCountText")),
                published: text(p.get("publishedTimeText")),
                thumbnail: format!("https://i.ytimg.com/vi/{id}/hqdefault.jpg"),
                ..Default::default()
            };
            own(&mut v, owner);
            featured = Some(v);
        } else if let Some(s) = item.get("shelfRenderer") {
            let found = items(s.get("content").unwrap_or(&Value::Null), owner);
            let shorts = !found.videos.is_empty() && found.playlists.is_empty() && found.channels.is_empty() && has_shorts_only(s);
            push_shelf(&mut shelves, text(s.get("title")), shorts, found);
        } else if let Some(s) = item.get("reelShelfRenderer") {
            let found = items(s.get("items").unwrap_or(&Value::Null), owner);
            let title = Some(text(s.get("title"))).filter(|t| !t.is_empty()).unwrap_or_else(|| "Shorts".into());
            push_shelf(&mut shelves, title, true, found);
        }
    }
    (featured, shelves)
}

fn has_shorts_only(shelf: &Value) -> bool {
    let content = shelf.get("content").unwrap_or(&Value::Null);
    find(content, "shortsLockupViewModel").is_some() || find(content, "reelItemRenderer").is_some()
}

fn push_shelf(shelves: &mut Vec<Shelf>, title: String, shorts: bool, found: ChannelItems) {
    if found.videos.is_empty() && found.playlists.is_empty() && found.channels.is_empty() {
        return;
    }
    shelves.push(Shelf { title, shorts, videos: found.videos, playlists: found.playlists, channels: found.channels });
}

/// Every card in a tab (or a shelf, or a continuation), in order and once, and the
/// continuation. Videos that don't name their channel are the channel's own.
fn items(v: &Value, owner: &Owner) -> ChannelItems {
    let mut out = ChannelItems::default();
    walk(v, &mut out);
    for v in &mut out.videos {
        own(v, owner);
    }
    out.continuation = continuation(v);
    out
}

/// A card of the channel's own: it has no channel in its meta line, so `from_lockup` took
/// the first part of it for the channel (another content language: the views).
fn own(v: &mut Video, owner: &Owner) {
    if !v.channel_id.is_empty() {
        return;
    }
    let misplaced = std::mem::take(&mut v.channel);
    if !misplaced.is_empty() && misplaced != owner.name {
        if v.views.is_empty() {
            v.views = misplaced;
        } else if v.published.is_empty() {
            v.published = misplaced;
        }
    }
    v.channel = owner.name.to_string();
    v.channel_id = owner.id.to_string();
    if v.avatar.is_empty() {
        v.avatar = owner.avatar.to_string();
    }
}

fn walk(v: &Value, out: &mut ChannelItems) {
    match v {
        Value::Object(m) => {
            for (k, c) in m {
                match k.as_str() {
                    "videoRenderer" | "gridVideoRenderer" | "compactVideoRenderer" | "videoWithContextRenderer" | "playlistVideoRenderer" => {
                        if let Some(video) = from_video_renderer(c) {
                            push_video(out, video);
                        }
                    }
                    "lockupViewModel" => lockup(c, out),
                    "shortsLockupViewModel" => {
                        if let Some(video) = shorts_lockup(c) {
                            push_video(out, video);
                        }
                    }
                    "reelItemRenderer" => {
                        if let Some(video) = reel_item(c) {
                            push_video(out, video);
                        }
                    }
                    "gridPlaylistRenderer" | "playlistRenderer" | "compactPlaylistRenderer" | "gridShowRenderer" => {
                        if let Some(p) = playlist_renderer(c) {
                            push_playlist(out, p);
                        }
                    }
                    "gridChannelRenderer" | "channelRenderer" => {
                        if let Some(ch) = channel_renderer(c) {
                            push_channel(out, ch);
                        }
                    }
                    // UI chrome, ads and posts
                    "frameworkUpdates" | "header" | "menu" | "engagementPanels" | "adSlotRenderer" | "postRenderer" | "backstagePostThreadRenderer"
                    | "continuationItemRenderer" => {}
                    _ => walk(c, out),
                }
            }
        }
        Value::Array(a) => a.iter().for_each(|c| walk(c, out)),
        _ => {}
    }
}

fn push_video(out: &mut ChannelItems, v: Video) {
    if !v.id.is_empty() && !out.videos.iter().any(|o| o.id == v.id) {
        out.videos.push(v);
    }
}

fn push_playlist(out: &mut ChannelItems, p: Playlist) {
    if !p.id.is_empty() && !out.playlists.iter().any(|o| o.id == p.id) {
        out.playlists.push(p);
    }
}

fn push_channel(out: &mut ChannelItems, c: ChannelRef) {
    if !c.id.is_empty() && !out.channels.iter().any(|o| o.id == c.id) {
        out.channels.push(c);
    }
}

/// A `lockupViewModel`: a video (`from_lockup`), a playlist (also a podcast, show,
/// album or course) or a channel (the desktop app's `parse_lockup`).
fn lockup(l: &Value, out: &mut ChannelItems) {
    if is_ad(l) {
        return;
    }
    let ctype = l.get("contentType").and_then(Value::as_str).unwrap_or("");
    let id = l.get("contentId").and_then(Value::as_str).unwrap_or_default().to_string();
    let meta = l.pointer("/metadata/lockupMetadataViewModel");
    let title = meta.and_then(|m| m.pointer("/title/content")).and_then(Value::as_str).unwrap_or_default().to_string();
    match ctype {
        "LOCKUP_CONTENT_TYPE_VIDEO" | "LOCKUP_CONTENT_TYPE_MUSIC" => {
            if let Some(v) = from_lockup(l) {
                push_video(out, v);
            }
        }
        "LOCKUP_CONTENT_TYPE_SHORT" => {
            if let Some(mut v) = from_lockup(l) {
                if v.thumbnail.is_empty() {
                    v.thumbnail = format!("https://i.ytimg.com/vi/{id}/oar2.jpg");
                }
                push_video(out, v);
            }
        }
        "LOCKUP_CONTENT_TYPE_PLAYLIST" | "LOCKUP_CONTENT_TYPE_PODCAST" | "LOCKUP_CONTENT_TYPE_ALBUM" | "LOCKUP_CONTENT_TYPE_COURSE"
        | "LOCKUP_CONTENT_TYPE_SHOW" => {
            let image = l
                .pointer("/contentImage/collectionThumbnailViewModel/primaryThumbnail/thumbnailViewModel/image")
                .or_else(|| l.pointer("/contentImage/thumbnailViewModel/image"));
            let mut badges = Vec::new();
            find_all(l.get("contentImage").unwrap_or(&Value::Null), "thumbnailBadgeViewModel", &mut badges);
            let count = badges.iter().find_map(|b| b.get("text").and_then(Value::as_str)).unwrap_or_default().to_string();
            push_playlist(out, Playlist { id, title, thumbnail: best_thumb(image), count });
        }
        "LOCKUP_CONTENT_TYPE_CHANNEL" => {
            let avatar = meta
                .and_then(|m| m.pointer("/image/decoratedAvatarViewModel/avatar/avatarViewModel/image"))
                .or_else(|| l.pointer("/contentImage/decoratedAvatarViewModel/avatar/avatarViewModel/image"));
            push_channel(out, ChannelRef { id, name: title, avatar: limit_avatar(&best_thumb(avatar)), ..Default::default() });
        }
        _ => {}
    }
}

/// A Short in a Shorts tab or shelf (the desktop app's `parse_shorts_lockup`).
fn shorts_lockup(r: &Value) -> Option<Video> {
    let id = r
        .pointer("/onTap/innertubeCommand/reelWatchEndpoint/videoId")
        .and_then(Value::as_str)
        .map(str::to_string)
        .or_else(|| r.get("entityId")?.as_str().map(|e| e.trim_start_matches("shorts-shelf-item-").to_string()))
        .filter(|id| !id.is_empty())?;
    let thumbnail = Some(best_thumb(r.pointer("/thumbnailViewModel/thumbnailViewModel/image").or_else(|| r.get("thumbnail"))))
        .filter(|t| !t.is_empty())
        .unwrap_or_else(|| format!("https://i.ytimg.com/vi/{id}/oar2.jpg"));
    Some(Video {
        title: r.pointer("/overlayMetadata/primaryText/content").and_then(Value::as_str).unwrap_or_default().to_string(),
        views: r.pointer("/overlayMetadata/secondaryText/content").and_then(Value::as_str).unwrap_or_default().to_string(),
        thumbnail,
        id,
        ..Default::default()
    })
}

/// The older Shorts card (the desktop app's `parse_reel_item`).
fn reel_item(r: &Value) -> Option<Video> {
    let id = r.get("videoId")?.as_str()?.to_string();
    Some(Video {
        title: text(r.get("headline")),
        views: text(r.get("viewCountText")),
        thumbnail: format!("https://i.ytimg.com/vi/{id}/oar2.jpg"),
        id,
        ..Default::default()
    })
}

/// The older playlist cards (the desktop app's `parse_playlist_renderer`).
fn playlist_renderer(r: &Value) -> Option<Playlist> {
    let id = r.get("playlistId").and_then(Value::as_str).map(str::to_string).or_else(|| {
        r.pointer("/navigationEndpoint/browseEndpoint/browseId")?.as_str()?.strip_prefix("VL").filter(|id| !id.is_empty()).map(str::to_string)
    })?;
    let thumbnail = [
        r.pointer("/thumbnails/0"),
        r.get("thumbnail"),
        r.pointer("/thumbnailRenderer/playlistVideoThumbnailRenderer/thumbnail"),
        r.pointer("/thumbnailRenderer/showCustomThumbnailRenderer/thumbnail"),
    ]
    .into_iter()
    .map(best_thumb)
    .find(|t| !t.is_empty())
    .unwrap_or_default();
    let count = [r.get("videoCountText"), r.get("videoCountShortText")]
        .into_iter()
        .map(text)
        .find(|t| !t.is_empty())
        .or_else(|| Some(text(find(r.get("thumbnailOverlays")?, "thumbnailOverlayBottomPanelRenderer")?.get("text"))))
        .filter(|t| !t.is_empty())
        .or_else(|| r.get("videoCount").and_then(Value::as_str).map(|c| format!("{c} videos")))
        .unwrap_or_default();
    Some(Playlist { id, title: text(r.get("title")), thumbnail, count })
}

/// A featured channel (`gridChannelRenderer`). In search results the handle can stand in
/// the subscriber count's place.
fn channel_renderer(r: &Value) -> Option<ChannelRef> {
    let id = r.get("channelId")?.as_str()?.to_string();
    let subscribers = [text(r.get("subscriberCountText")), text(r.get("videoCountText"))]
        .into_iter()
        .find(|t| !t.is_empty() && !t.starts_with('@'))
        .unwrap_or_default();
    Some(ChannelRef { id, name: text(r.get("title")), avatar: limit_avatar(&best_thumb(r.get("thumbnail"))), subscribers })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture(name: &str) -> Value {
        let raw = match name {
            "home" => include_str!("testdata/channel_home.json"),
            "videos" => include_str!("testdata/channel_videos.json"),
            "videos_more" => include_str!("testdata/channel_videos_more.json"),
            "shorts" => include_str!("testdata/channel_shorts.json"),
            "playlists" => include_str!("testdata/channel_playlists.json"),
            _ => unreachable!(),
        };
        serde_json::from_str(raw).unwrap()
    }

    const MKBHD: &str = "UCBJycsmduvYEL83R_U4JriQ";

    #[test]
    fn reads_the_header_and_tabs() {
        let c = parse_channel(MKBHD, &fixture("home")).unwrap();
        assert_eq!((c.id.as_str(), c.name.as_str(), c.handle.as_str()), (MKBHD, "Marques Brownlee", "@mkbhd"));
        assert_eq!((c.subscribers.as_str(), c.video_count.as_str()), ("21.5M subscribers", "1.8K videos"));
        assert!(c.description.starts_with("MKBHD: Quality Tech Videos") && c.description.contains('\n'), "{}", c.description);
        assert!(c.avatar.starts_with("https://yt3.") && !c.avatar.contains("=s900"), "{}", c.avatar);
        assert!(c.banner.starts_with("https://yt3.") && c.banner.contains("=w"), "{}", c.banner);
        let kinds: Vec<&str> = c.tabs.iter().map(|t| t.kind.as_str()).collect();
        assert_eq!(kinds, ["featured", "videos", "shorts", "streams", "shows", "playlists", "posts", "store", "search"]);
        assert_eq!(c.tabs[1].title, "Videos");
        assert_eq!(c.tabs[1].params.as_deref(), Some("EgZ2aWRlb3PyBgQKAjoA"));
    }

    #[test]
    fn reads_the_home_tab() {
        let c = parse_channel(MKBHD, &fixture("home")).unwrap();
        let f = c.featured.as_ref().expect("featured video");
        assert_eq!((f.id.as_str(), f.title.as_str(), f.views.as_str(), f.published.as_str()), ("m4sSThxGQL4", "Is Motorola... Back?", "6,615,848 views", "2 days ago"));
        assert_eq!((f.channel.as_str(), f.channel_id.as_str()), ("Marques Brownlee", MKBHD));
        assert_eq!(f.avatar, c.avatar);
        // the Posts shelf has no cards for the app
        assert!(c.shelves.iter().all(|s| s.title != "Posts"), "{:?}", c.shelves.iter().map(|s| &s.title).collect::<Vec<_>>());
        let videos = &c.shelves[0];
        assert_eq!(videos.title, "Videos");
        assert!(!videos.shorts && videos.videos.len() >= 3, "{videos:?}");
        assert!(videos.videos.iter().all(|v| v.channel_id == MKBHD && !v.views.is_empty() && !v.length.is_empty()), "{:?}", videos.videos[0]);
        let featured = c.shelves.iter().find(|s| !s.channels.is_empty()).expect("featured channels");
        assert_eq!(featured.channels[0], ChannelRef {
            id: "UCG7J20LhUeLl6y_Emi7OJrA".into(),
            name: "The Studio".into(),
            avatar: "https://yt3.googleusercontent.com/pAx_7PXXheP3O5Ks2_GNky0Sv6ANPiX-XGi9jDDlvz57Ps5dlF5u95neLYPhX0bb4rkKSRjiCQ=s176-c-k-c0x00ffffff-no-rj-mo".into(),
            subscribers: "1.2M subscribers".into(),
        });
        let shorts = c.shelves.iter().find(|s| s.shorts).expect("a Shorts shelf");
        assert_eq!(shorts.title, "Shorts");
        assert!(shorts.videos.iter().all(|v| v.id.len() == 11 && v.thumbnail.contains("/oar") && !v.views.is_empty()), "{:?}", shorts.videos.first());
        // Videos, the featured channels, Shorts and Collaborations (Posts left out)
        assert_eq!(c.shelves.len(), 4);
    }

    #[test]
    fn reads_a_videos_tab_and_its_next_page() {
        let r = fixture("videos");
        let c = parse_header(MKBHD, &r);
        let page = items(selected_tab(&r).unwrap().get("content").unwrap(), &Owner { id: &c.id, name: &c.name, avatar: &c.avatar });
        assert_eq!(page.videos.len(), 3);
        let v = &page.videos[0];
        assert_eq!((v.id.as_str(), v.length.as_str(), v.views.as_str(), v.published.as_str()), ("m4sSThxGQL4", "15:17", "6.6M views", "2 days ago"));
        assert_eq!((v.channel.as_str(), v.channel_id.as_str(), v.avatar.as_str()), ("Marques Brownlee", MKBHD, c.avatar.as_str()));
        // the grid's continuation, not the header's
        let token = page.continuation.expect("continuation");
        assert!(token.len() > 20);
        let more = items(fixture("videos_more").get("onResponseReceivedActions").unwrap(), &Owner { id: MKBHD, name: "Marques Brownlee", avatar: "a" });
        assert_eq!(more.videos.len(), 3);
        assert!(more.continuation.is_some() && more.continuation.as_deref() != Some(&token));
        assert!(more.videos.iter().all(|v| v.channel == "Marques Brownlee" && v.avatar == "a" && !v.views.is_empty()), "{:?}", more.videos[0]);
    }

    #[test]
    fn reads_a_shorts_tab() {
        let r = fixture("shorts");
        let page = items(selected_tab(&r).unwrap().get("content").unwrap(), &Owner { id: MKBHD, name: "Marques Brownlee", avatar: "" });
        assert_eq!(page.videos.len(), 3);
        let s = &page.videos[0];
        assert_eq!((s.id.as_str(), s.title.as_str(), s.views.as_str()), ("0PFOp-3L1mE", "YouTube Recap 2026 #YouTubePartner", "654K views"));
        assert!(s.thumbnail.starts_with("https://i.ytimg.com/vi/0PFOp-3L1mE/oar2.jpg"), "{}", s.thumbnail);
        assert!(page.continuation.is_some());
    }

    #[test]
    fn reads_a_playlists_tab() {
        let r = fixture("playlists");
        let page = items(selected_tab(&r).unwrap().get("content").unwrap(), &Owner { id: MKBHD, name: "", avatar: "" });
        assert!(page.videos.is_empty() && page.playlists.len() >= 3, "{page:?}");
        let p = &page.playlists[0];
        assert_eq!((p.id.as_str(), p.title.as_str(), p.count.as_str()), ("PLBsP89CPrMeNIuvr9j3_EQaMwaNJ6rhuQ", "Retro Tech S2", "5 episodes"));
        assert!(p.thumbnail.starts_with("https://i.ytimg.com/vi/"), "{}", p.thumbnail);
    }

    #[test]
    fn another_language_keeps_the_views_out_of_the_channel() {
        // a channel tab's card in Swedish: no channel, the views and the date
        let card = json!({ "lockupViewModel": {
            "contentType": "LOCKUP_CONTENT_TYPE_VIDEO", "contentId": "abcdefghijk",
            "metadata": { "lockupMetadataViewModel": { "title": { "content": "T" },
                "metadata": { "contentMetadataViewModel": { "metadataRows": [{ "metadataParts": [
                    { "text": { "content": "1,2 mn visningar" } }, { "text": { "content": "för 3 dagar sedan" } }
                ] }] } } } }
        }});
        let page = items(&json!([card]), &Owner { id: "UCx", name: "Kanal", avatar: "" });
        let v = &page.videos[0];
        assert_eq!((v.channel.as_str(), v.channel_id.as_str(), v.views.as_str(), v.published.as_str()), ("Kanal", "UCx", "1,2 mn visningar", "för 3 dagar sedan"));
    }

    #[test]
    fn header_counts_in_another_language() {
        let r = json!({ "header": { "pageHeaderRenderer": { "content": { "pageHeaderViewModel": {
            "title": { "dynamicTextViewModel": { "text": { "content": "Kanal" } } },
            "metadata": { "contentMetadataViewModel": { "metadataRows": [
                { "metadataParts": [{ "text": { "content": "@kanal" } }] },
                { "metadataParts": [{ "text": { "content": "21,5 mn prenumeranter" } }, { "text": { "content": "1,8 tn videoklipp" } }] }
            ] } }
        } } } } });
        let c = parse_header("UCx", &r);
        assert_eq!((c.name.as_str(), c.handle.as_str(), c.subscribers.as_str(), c.video_count.as_str()), ("Kanal", "@kanal", "21,5 mn prenumeranter", "1,8 tn videoklipp"));
    }

    #[test]
    fn reads_a_public_playlist() {
        let r = json!({
            "metadata": { "playlistMetadataRenderer": { "title": "Retro Tech" } },
            "header": { "pageHeaderRenderer": { "pageTitle": "Retro Tech", "content": { "pageHeaderViewModel": { "metadata": { "contentMetadataViewModel": { "metadataRows": [
                { "metadataParts": [{ "avatarStack": { "avatarStackViewModel": { "text": { "content": "by Marques Brownlee" } } } }] },
                { "metadataParts": [{ "text": { "content": "Playlist" } }, { "text": { "content": "12 videos" } }] }
            ] } } } } } },
            "contents": { "x": [
                { "playlistVideoRenderer": { "videoId": "v1", "title": { "runs": [{ "text": "One" }] } } },
                { "continuationItemRenderer": { "continuationEndpoint": { "continuationCommand": { "token": "next" } } } }
            ] }
        });
        let p = parse_playlist(&r);
        assert_eq!((p.title.as_str(), p.count.as_str(), p.owner.as_str()), ("Retro Tech", "12 videos", "Marques Brownlee"));
        assert_eq!(p.videos.len(), 1);
        assert_eq!(p.continuation.as_deref(), Some("next"));
    }

    #[test]
    #[ignore = "live network"]
    fn live_channel_tabs_and_paging() {
        let c = channel(MKBHD).unwrap();
        assert!(!c.name.is_empty() && !c.avatar.is_empty() && !c.subscribers.is_empty() && !c.shelves.is_empty(), "{c:?}");
        for kind in ["videos", "shorts", "streams", "playlists"] {
            let tab = c.tabs.iter().find(|t| t.kind == kind).unwrap_or_else(|| panic!("no {kind} tab"));
            let page = channel_tab(&c.id, tab.params.as_deref().unwrap()).unwrap();
            assert!(!page.videos.is_empty() || !page.playlists.is_empty(), "{kind}: {page:?}");
            println!("{kind}: {} videos, {} playlists, more: {}", page.videos.len(), page.playlists.len(), page.continuation.is_some());
            if kind == "videos" {
                let more = channel_continue(page.continuation.as_deref().unwrap(), &c.id, &c.name, &c.avatar).unwrap();
                assert!(more.videos.len() >= 10 && more.videos.iter().all(|v| v.channel_id == c.id), "{more:?}");
            }
            if kind == "playlists" {
                let p = playlist(&page.playlists[0].id).unwrap();
                assert!(!p.title.is_empty() && !p.videos.is_empty(), "{p:?}");
                println!("playlist {}: {} ({} videos loaded)", p.title, p.count, p.videos.len());
            }
        }
        let found = lookup(&c.name).unwrap().expect("found by name");
        assert_eq!(found.id, c.id);
    }
}
