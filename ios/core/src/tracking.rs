//! Reports what the signed-in account watches to its YouTube watch history, as the
//! desktop app's `api/web/reporting.rs` does for the TV sign-in: the TV client's player
//! response, asked for as the account, carries the `playbackTracking` URLs; a playback
//! ping at the start, then watchtime pings as it plays, each with the account's token.
//! The app keeps the `Tracker` and says when to report (10, 20, 30 s, then every 40 s,
//! and on pause, seek and close).

use crate::{agent, post_json};
use anyhow::{Result, anyhow};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

// The desktop app's `streams::TV5_VERSION` / `TV5_UA`: the client the pings claim to be.
const TV5_VERSION: &str = "5.20251120";
const TV5_UA: &str = "Mozilla/5.0 (SMART-TV; Linux; Tizen 2.4.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/2.4.0 TV Safari/538.1";

/// One playback being reported: kept by the app between calls.
#[derive(Serialize, Deserialize, Debug, Clone, PartialEq)]
pub struct Tracker {
    pub video_id: String,
    pub playback: String,
    pub watchtime: String,
    /// the client playback nonce, the same for every ping of this playback
    pub cpn: String,
    pub len: f64,
}

/// What a watchtime report says: the stretch watched since the last one.
#[derive(Deserialize, Debug, Clone)]
pub struct Report {
    /// where playback is now
    pub cmt: f64,
    /// where the stretch since the last report started
    pub st: f64,
    pub playing: bool,
    /// seconds since the playback started
    pub rt: f64,
    #[serde(default)]
    pub last: bool,
}

/// The TV client's player response as the account.
fn tv_player(access_token: &str, video_id: &str) -> Result<Value> {
    let body = json!({
        "videoId": video_id, "contentCheckOk": true, "racyCheckOk": true,
        "context": { "client": {
            "clientName": "TVHTML5", "clientVersion": TV5_VERSION,
            "deviceMake": "Samsung", "deviceModel": "UKS9800", "osName": "Tizen", "osVersion": "2.4.0",
            "userAgent": TV5_UA, "hl": crate::hl(), "gl": crate::gl()
        } }
    });
    let auth = format!("Bearer {access_token}");
    post_json(
        "https://www.youtube.com/youtubei/v1/player?prettyPrint=false",
        &body,
        &[
            ("User-Agent", TV5_UA),
            ("Authorization", &auth),
            ("X-YouTube-Client-Name", "7"),
            ("X-YouTube-Client-Version", TV5_VERSION),
            ("Origin", "https://www.youtube.com"),
        ],
    )
}

/// A fresh client playback nonce: 16 of YouTube's URL-safe base64 characters.
fn cpn() -> String {
    use std::hash::{BuildHasher, Hasher};
    const A: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    let mut h = std::collections::hash_map::RandomState::new().build_hasher();
    h.write_u128(std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0));
    let mut x = h.finish();
    (0..16)
        .map(|i| {
            if i == 10 {
                // 64 bits give ten 6-bit characters: mix in more
                let mut h2 = std::collections::hash_map::RandomState::new().build_hasher();
                h2.write_u64(x);
                x = h2.finish();
            }
            let c = A[(x & 63) as usize] as char;
            x >>= 6;
            c
        })
        .collect()
}

/// Tracking URLs come back on `s.youtube.com`; the desktop app (after youtube.js) sends
/// its pings to `www`, which answers the same.
fn www(url: &str) -> String {
    url.replacen("https://s.youtube.com/", "https://www.youtube.com/", 1)
}

/// `https://youtube.com/...` or `https://<anything>.youtube.com/...` only: a ping
/// carries the account's token.
fn is_youtube(url: &str) -> bool {
    let Some(rest) = url.strip_prefix("https://") else { return false };
    let host = rest.split(['/', '?']).next().unwrap_or_default();
    host == "youtube.com" || host.ends_with(".youtube.com")
}

/// The base URL with the fields YouTube's own player adds; fields already in it are
/// replaced, never repeated (the desktop app's `stats_url`).
fn stats_url(base: &str, fields: &[(&str, String)]) -> String {
    let (path, query) = base.split_once('?').unwrap_or((base, ""));
    let mut pairs: Vec<(String, String)> = query
        .split('&')
        .filter(|kv| !kv.is_empty())
        .map(|kv| {
            let (k, v) = kv.split_once('=').unwrap_or((kv, ""));
            (k.to_string(), v.to_string())
        })
        .collect();
    for (k, v) in fields {
        match pairs.iter_mut().find(|(cur, _)| cur == k) {
            Some(p) => p.1 = v.clone(),
            None => pairs.push((k.to_string(), v.clone())),
        }
    }
    format!("{path}?{}", pairs.iter().map(|(k, v)| format!("{k}={v}")).collect::<Vec<_>>().join("&"))
}

fn ping(access_token: &str, t: &Tracker, base: &str, rt: f64, fields: Vec<(&str, String)>) -> Result<()> {
    if !is_youtube(base) {
        return Err(anyhow!("unexpected stats host"));
    }
    let mut all: Vec<(&str, String)> = vec![
        ("ver", "2".into()),
        ("cpn", t.cpn.clone()),
        ("c", "TVHTML5".into()),
        ("cver", TV5_VERSION.into()),
        ("cplayer", "UNIPLAYER".into()),
        ("cplatform", "TV".into()),
        ("cos", "Tizen".into()),
        ("cosver", "2.4.0".into()),
        ("fs", "0".into()),
        ("volume", "100".into()),
        ("muted", "0".into()),
        ("lact", "1200".into()),
        ("len", format!("{:.3}", t.len)),
        ("rt", format!("{rt:.3}")),
    ];
    all.extend(fields);
    let url = stats_url(base, &all);
    let auth = format!("Bearer {access_token}");
    let referer = format!("https://www.youtube.com/watch?v={}", t.video_id);
    let send = || -> Result<u16> {
        Ok(agent()?
            .get(&url)
            .header("User-Agent", TV5_UA)
            .header("Authorization", &auth)
            .header("Referer", &referer)
            .header("Origin", "https://www.youtube.com")
            .call()?
            .status()
            .as_u16())
    };
    // one retry on a server error, as the desktop app
    let status = match send() {
        Ok(500..=599) | Err(_) => send()?,
        Ok(s) => s,
    };
    if (200..300).contains(&status) { Ok(()) } else { Err(anyhow!("HTTP {status}")) }
}

/// Starts reporting a playback: gets the tracking URLs as the account and sends the
/// playback ping. `len` is the length the app knows, for when the response has none.
pub fn start(access_token: &str, video_id: &str, position: f64, len: f64) -> Result<Tracker> {
    let r = tv_player(access_token, video_id)?;
    let url = |k: &str| r.pointer(&format!("/playbackTracking/{k}/baseUrl")).and_then(Value::as_str).map(www);
    let status = r.pointer("/playabilityStatus/status").and_then(Value::as_str).unwrap_or("");
    let t = Tracker {
        video_id: video_id.to_string(),
        playback: url("videostatsPlaybackUrl").ok_or_else(|| anyhow!("no playback tracking ({status})"))?,
        watchtime: url("videostatsWatchtimeUrl").ok_or_else(|| anyhow!("no watchtime tracking ({status})"))?,
        cpn: cpn(),
        len: r
            .pointer("/videoDetails/lengthSeconds")
            .and_then(Value::as_str)
            .and_then(|s| s.parse().ok())
            .filter(|l: &f64| *l > 0.0)
            .unwrap_or(len),
    };
    ping(access_token, &t, &t.playback, 0.0, vec![("cmt", format!("{position:.3}")), ("rtn", "0".into()), ("state", "playing".into())])?;
    Ok(t)
}

/// Reports the stretch watched since the last report.
pub fn report(access_token: &str, t: &Tracker, r: &Report) -> Result<()> {
    // a jump (seek) starts a new stretch at the new spot
    let st = if r.cmt >= r.st && r.cmt - r.st < 120.0 { r.st } else { r.cmt };
    let rtn = format!("{:.0}", r.rt.max(1.0));
    let mut fields = vec![
        ("cmt", format!("{:.3}", r.cmt)),
        ("st", format!("{st:.3}")),
        ("et", format!("{:.3}", r.cmt)),
        ("state", if r.playing { "playing" } else { "paused" }.to_string()),
        ("rtn", rtn.clone()),
        ("rti", rtn),
        ("idpj", "-1".into()),
        ("ldpj", "-1".into()),
    ];
    if r.last {
        fields.push(("final", "1".into()));
    }
    ping(access_token, t, &t.watchtime, r.rt, fields)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_stats_urls_only_for_youtube() {
        assert_eq!(stats_url("https://www.youtube.com/api/stats/watchtime?docid=a&cmt=0", &[("cmt", "1.5".into()), ("ver", "2".into())]),
            "https://www.youtube.com/api/stats/watchtime?docid=a&cmt=1.5&ver=2");
        assert_eq!(www("https://s.youtube.com/api/stats/playback?x=1"), "https://www.youtube.com/api/stats/playback?x=1");
        assert!(is_youtube("https://www.youtube.com/api/stats/x") && is_youtube("https://youtube.com/x"));
        assert!(!is_youtube("https://evil.com/?youtube.com") && !is_youtube("http://www.youtube.com/") && !is_youtube("https://youtube.com.evil.com/"));
        let a = cpn();
        assert!(a.len() == 16 && a.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_'), "{a}");
        assert_ne!(a, cpn());
    }
}
