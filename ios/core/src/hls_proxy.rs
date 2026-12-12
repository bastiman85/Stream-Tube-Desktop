//! A local HTTP server that hands AVPlayer an HLS stream over the right IP family.
//!
//! googlevideo URLs only play from the address they were handed out to (`/ip/<addr>/`).
//! When a bot check moves the core's player request to the other IP family (or IPv4 only
//! is on), the manifest is bound to that family, but AVPlayer fetches it over the
//! system's preferred one and every segment answers 403: the video never starts. Then
//! the player gets a `http://127.0.0.1` URL instead; this server fetches each playlist
//! and segment over the family in its URL and rewrites the playlists' URLs to itself
//! (the desktop app's `player::proxy`, trimmed to HLS).
//!
//! Live streams always play through it, on either family: their playlists are cut down
//! and given a longer target duration (`live_window`), or AVPlayer drops to 240p.
//!
//! Each local URL carries the URL it stands for (base64url), so it holds no table: a
//! live stream's playlist lists an hour of 1 s segments and AVPlayer reloads it every
//! second, which turned over any table of handed-out ids before AVPlayer asked for them.
use anyhow::{Result, anyhow};
use parking_lot::Mutex;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::Arc;

struct Server {
    port: u16,
    /// any app can reach a loopback port: every path starts with this secret
    token: String,
}

static SERVER: Mutex<Option<Arc<Server>>> = Mutex::new(None);

/// The running server, started again when it stopped (iOS can take a suspended
/// app's listening socket away).
fn server() -> Option<Arc<Server>> {
    let mut slot = SERVER.lock();
    if let Some(s) = slot.as_ref() {
        return Some(s.clone());
    }
    let listener = TcpListener::bind("127.0.0.1:0").ok()?;
    let port = listener.local_addr().ok()?.port();
    let s = Arc::new(Server { port, token: token() });
    let served = s.clone();
    std::thread::Builder::new()
        .name("hls-proxy".into())
        .spawn(move || {
            for conn in listener.incoming() {
                match conn {
                    Ok(conn) => {
                        let s = served.clone();
                        std::thread::spawn(move || {
                            let _ = serve(&s, conn);
                        });
                    }
                    Err(_) => break,
                }
            }
            let mut slot = SERVER.lock();
            if slot.as_ref().is_some_and(|s| Arc::ptr_eq(s, &served)) {
                *slot = None;
            }
        })
        .ok()?;
    *slot = Some(s.clone());
    Some(s)
}

fn token() -> String {
    use std::hash::{BuildHasher, Hasher};
    (0..2)
        .map(|i| {
            let mut h = std::collections::hash_map::RandomState::new().build_hasher();
            h.write_u64(i);
            h.write_u128(std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0));
            format!("{:016x}", h.finish())
        })
        .collect()
}

/// Whether the core's requests are held to one family, so a stream URL may be bound to
/// a family AVPlayer doesn't use.
fn needed() -> bool {
    crate::network::ipv4_only() || crate::FAMILY.load(std::sync::atomic::Ordering::Relaxed) != 0
}

/// The URL AVPlayer plays for an HLS master playlist: through the server when the core
/// is held to one family or the stream is live (`live_window`), else the manifest itself.
pub fn player_url(hls_url: &str, live: bool) -> String {
    if !(needed() || live) || family_of_url(hls_url).is_none() {
        return hls_url.to_string();
    }
    let Some(s) = server() else { return hls_url.to_string() };
    local(&s, hls_url)
}

/// The manifest behind a URL `player_url` gave out (the URL itself for any other).
pub fn original(url: &str) -> String {
    let Some(s) = SERVER.lock().clone() else { return url.to_string() };
    url.strip_prefix(&format!("http://127.0.0.1:{}", s.port))
        .and_then(|path| url_of(&s, path))
        .unwrap_or_else(|| url.to_string())
}

fn local(s: &Server, url: &str) -> String {
    let (kind, ext) = if is_playlist(url) { ("m", ".m3u8") } else { ("s", "") };
    format!("http://127.0.0.1:{}/{}/{kind}/{}{ext}", s.port, s.token, encode(url.as_bytes()))
}

fn is_playlist(url: &str) -> bool {
    url.contains("/api/manifest/") || url.split('?').next().is_some_and(|p| p.ends_with(".m3u8"))
}

/// The URL in a request path `/<token>/<m|s>/<base64url>[.m3u8]`, None without the
/// secret or for anything but a googlevideo URL.
fn url_of(s: &Server, path: &str) -> Option<String> {
    let rest = path.strip_prefix('/')?;
    let given = rest.get(..s.token.len())?;
    let same = given.bytes().zip(s.token.bytes()).fold(0u8, |acc, (a, b)| acc | (a ^ b)) == 0;
    let rest = rest[s.token.len()..].strip_prefix('/')?;
    let (_, enc) = rest.split_once('/')?;
    let url = String::from_utf8(decode(enc.trim_end_matches(".m3u8"))?).ok()?;
    // only what YouTube's playlists point at: the server fetches nothing else
    let host = url.strip_prefix("https://")?.split('/').next()?;
    (same && host.ends_with(".googlevideo.com")).then_some(url)
}

const B64: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";

/// base64url without padding.
fn encode(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 4 / 3 + 3);
    for chunk in bytes.chunks(3) {
        let n = chunk.iter().enumerate().fold(0u32, |n, (i, b)| n | (*b as u32) << (16 - 8 * i));
        for i in 0..=chunk.len() {
            out.push(B64[(n >> (18 - 6 * i) & 63) as usize] as char);
        }
    }
    out
}

fn decode(s: &str) -> Option<Vec<u8>> {
    let mut out = Vec::with_capacity(s.len() * 3 / 4);
    for chunk in s.as_bytes().chunks(4) {
        if chunk.len() == 1 {
            return None;
        }
        let mut n = 0u32;
        for (i, c) in chunk.iter().enumerate() {
            n |= (B64.iter().position(|b| b == c)? as u32) << (18 - 6 * i);
        }
        for i in 0..chunk.len() - 1 {
            out.push((n >> (16 - 8 * i)) as u8);
        }
    }
    Some(out)
}

/// googlevideo URLs carry the address they were handed out to (`ip=` or `/ip/<addr>/`):
/// the family to fetch them with (1 IPv4, 2 IPv6), as in `network::agent`.
pub fn family_of_url(url: &str) -> Option<u8> {
    let ip = url
        .split(['?', '&'])
        .find_map(|p| p.strip_prefix("ip="))
        .or_else(|| url.split_once("/ip/").map(|(_, rest)| rest))?;
    let ip = ip.split(['/', '&', '?']).next()?;
    if ip.contains(':') || ip.to_ascii_lowercase().contains("%3a") {
        Some(2)
    } else if !ip.is_empty() && ip.chars().all(|c| c.is_ascii_digit() || c == '.') {
        Some(1)
    } else {
        None
    }
}

/// A playlist with every URL (lines and `URI="…"` attributes) pointing at the server.
fn rewrite(s: &Server, playlist: &str) -> String {
    let mut out = String::with_capacity(playlist.len());
    for line in playlist.lines() {
        if line.starts_with("https://") || line.starts_with("http://") {
            out.push_str(&local(s, line));
        } else if let Some((head, tail)) = line.split_once("URI=\"")
            && let Some((uri, rest)) = tail.split_once('"')
            && uri.starts_with("http")
        {
            out.push_str(head);
            out.push_str("URI=\"");
            out.push_str(&local(s, uri));
            out.push('"');
            out.push_str(rest);
        } else {
            out.push_str(line);
        }
        out.push('\n');
    }
    out
}

/// How much of a live stream's playlist AVPlayer gets, in seconds.
const LIVE_WINDOW: f64 = 120.0;

/// The target duration a live playlist gets, in seconds (YouTube's is 1).
const LIVE_TARGET: u64 = 3;

/// A live media playlist as AVPlayer can follow it; None for any other playlist (a
/// master playlist, a video's, which ends).
///
/// YouTube's live playlists say `#EXT-X-TARGETDURATION:1`, and AVPlayer gives up on a
/// variant whose playlist doesn't change for 1.5 target durations (CoreMedia -12888
/// "Playlist File unchanged"). One late reload is enough: it falls back to the master's
/// first variant, 240p, and stays there. So the target duration is raised to
/// `LIVE_TARGET` (still at least every segment's 1 s, so the playlist stays valid; the
/// stream starts a few seconds further from live). The playlist is also cut to its
/// last `LIVE_WINDOW` seconds without YouTube's ad cue tags: it lists an hour of
/// segments with two cue tags each (5 MB, 6.7 MB rewritten), reloaded all the time.
fn live_window(playlist: &str) -> Option<String> {
    if playlist.contains("#EXT-X-ENDLIST") || !playlist.contains("#EXTINF") {
        return None;
    }
    let mut header = Vec::new();
    let mut sequence = 0u64;
    let mut discontinuity = 0u64;
    // each segment: its tags and its URL
    let mut segments: Vec<(Vec<&str>, &str)> = Vec::new();
    let mut tags = Vec::new();
    let mut started = false;
    for line in playlist.lines().map(str::trim_end).filter(|l| !l.is_empty()) {
        if let Some(n) = line.strip_prefix("#EXT-X-MEDIA-SEQUENCE:") {
            sequence = n.trim().parse().ok()?;
        } else if let Some(n) = line.strip_prefix("#EXT-X-DISCONTINUITY-SEQUENCE:") {
            discontinuity = n.trim().parse().ok()?;
        } else if line.starts_with("#EXT-X-DATERANGE") || line.starts_with("#EXT-X-CUEPOINT") {
            // ad cues: most of the playlist, and nothing AVPlayer plays
        } else if !line.starts_with('#') {
            started = true;
            segments.push((std::mem::take(&mut tags), line));
        } else if started
            || line.starts_with("#EXTINF")
            || line.starts_with("#EXT-X-PROGRAM-DATE-TIME")
            || line.starts_with("#EXT-X-DISCONTINUITY")
            || line.starts_with("#EXT-X-BYTERANGE")
        {
            started = true;
            tags.push(line);
        } else {
            header.push(line);
        }
    }
    let seconds = |tags: &[&str]| {
        tags.iter()
            .find_map(|t| t.strip_prefix("#EXTINF:"))
            .and_then(|d| d.split(',').next()?.trim().parse::<f64>().ok())
            .unwrap_or(1.0)
    };
    let mut kept = 0.0;
    let mut first = segments.len();
    while first > 0 && kept < LIVE_WINDOW {
        first -= 1;
        kept += seconds(&segments[first].0);
    }
    let dropped = &segments[..first];
    sequence += first as u64;
    discontinuity += dropped.iter().flat_map(|(t, _)| t).filter(|t| **t == "#EXT-X-DISCONTINUITY").count() as u64;
    // keys and init sections hold for the segments after them
    let carried: Vec<&str> = ["#EXT-X-KEY", "#EXT-X-MAP"]
        .iter()
        .filter_map(|tag| dropped.iter().flat_map(|(t, _)| t).rev().find(|t| t.starts_with(tag)).copied())
        .collect();
    let mut out = String::new();
    for line in &header {
        match line.strip_prefix("#EXT-X-TARGETDURATION:").and_then(|n| n.trim().parse::<u64>().ok()) {
            Some(n) => out.push_str(&format!("#EXT-X-TARGETDURATION:{}", n.max(LIVE_TARGET))),
            None => out.push_str(line),
        }
        out.push('\n');
        if *line == "#EXTM3U" {
            out.push_str(&format!("#EXT-X-MEDIA-SEQUENCE:{sequence}\n"));
            if discontinuity > 0 {
                out.push_str(&format!("#EXT-X-DISCONTINUITY-SEQUENCE:{discontinuity}\n"));
            }
        }
    }
    for line in carried {
        out.push_str(line);
        out.push('\n');
    }
    for (tags, url) in &segments[first..] {
        for t in tags {
            out.push_str(t);
            out.push('\n');
        }
        out.push_str(url);
        out.push('\n');
    }
    Some(out)
}

/// One request: the playlist rewritten, or the segment passed through as it comes.
fn serve(s: &Server, conn: TcpStream) -> Result<()> {
    let mut reader = BufReader::new(conn.try_clone()?);
    let mut line = String::new();
    reader.read_line(&mut line)?;
    let path = line.split_whitespace().nth(1).unwrap_or("").to_string();
    let mut range = None;
    loop {
        let mut h = String::new();
        if reader.read_line(&mut h)? == 0 || h.trim().is_empty() {
            break;
        }
        if let Some((k, v)) = h.split_once(':')
            && k.trim().eq_ignore_ascii_case("range")
        {
            range = Some(v.trim().to_string());
        }
    }
    let mut out = conn;
    let Some(url) = url_of(s, &path) else {
        out.write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")?;
        return Ok(());
    };
    let agent = match family_of_url(&url) {
        Some(f) => crate::network::agent(f)?,
        None => crate::agent()?,
    };
    let mut req = agent.get(&url);
    if let Some(r) = &range {
        req = req.header("Range", r.as_str());
    }
    let mut resp = req.call().map_err(|e| anyhow!("{e}"))?;
    let status = resp.status();
    let reason = status.canonical_reason().unwrap_or("");
    if is_playlist(&url) && status.is_success() {
        let text = resp.body_mut().with_config().limit(16 * 1024 * 1024).read_to_string()?;
        let text = live_window(&text).unwrap_or(text);
        let body = rewrite(s, &text);
        write!(
            out,
            "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: {}\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n",
            body.len()
        )?;
        out.write_all(body.as_bytes())?;
        return Ok(());
    }
    let mut head = format!("HTTP/1.1 {} {reason}\r\n", status.as_u16());
    for name in ["content-type", "content-length", "content-range", "accept-ranges"] {
        if let Some(v) = resp.headers().get(name).and_then(|v| v.to_str().ok()) {
            head.push_str(&format!("{name}: {v}\r\n"));
        }
    }
    head.push_str("Connection: close\r\n\r\n");
    out.write_all(head.as_bytes())?;
    let mut body = resp.body_mut().with_config().limit(u64::MAX).reader();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = body.read(&mut buf)?;
        if n == 0 {
            break;
        }
        out.write_all(&buf[..n])?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn family_from_url() {
        assert_eq!(family_of_url("https://manifest.googlevideo.com/api/manifest/hls_variant/expire/1/ip/90.231.8.221/id/x/file/index.m3u8"), Some(1));
        assert_eq!(family_of_url("https://r1.googlevideo.com/videoplayback?ip=2a02%3A1234%3A%3A1&id=x"), Some(2));
        assert_eq!(family_of_url("https://www.youtube.com/api/timedtext?v=x"), None);
    }

    #[test]
    fn base64url_round_trip() {
        for n in 0..8 {
            let bytes: Vec<u8> = (0..n).map(|i| (i * 37 + 250) as u8).collect();
            assert_eq!(decode(&encode(&bytes)), Some(bytes));
        }
        assert_eq!(encode(b"Man"), "TWFu");
        assert_eq!(encode(b"Ma"), "TWE");
    }

    #[test]
    fn live_playlist_keeps_its_last_window() {
        let mut p = String::from("#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:1\n#EXT-X-MEDIA-SEQUENCE:500\n");
        for i in 0..400 {
            p.push_str("#EXT-X-DATERANGE:CLASS=\"CUEPOINT-AD\",ID=\"x\"\n#EXT-X-CUEPOINT:TYPE=AD\n");
            if i == 0 {
                p.push_str("#EXT-X-PROGRAM-DATE-TIME:2026-12-12T15:04:05.564+00:00\n");
            }
            if i == 100 || i == 350 {
                p.push_str("#EXT-X-DISCONTINUITY\n");
            }
            p.push_str(&format!("#EXTINF:1.0,\nhttps://r.googlevideo.com/videoplayback/sq/{}/file/seg.ts\n", 500 + i));
        }
        let w = live_window(&p).unwrap();
        let segs: Vec<&str> = w.lines().filter(|l| l.starts_with("https://")).collect();
        assert_eq!(segs.len(), 120);
        assert!(segs[0].contains("/sq/780/"), "{}", segs[0]);
        assert!(w.contains("#EXT-X-MEDIA-SEQUENCE:780\n"), "{w}");
        // the discontinuity at 600 was cut off, the one at 850 stays
        assert!(w.contains("#EXT-X-DISCONTINUITY-SEQUENCE:1\n"), "{w}");
        assert_eq!(w.matches("#EXT-X-DISCONTINUITY\n").count(), 1);
        assert!(!w.contains("CUEPOINT") && !w.contains("DATERANGE"));
        assert!(w.starts_with("#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:780\n"), "{w}");
        assert!(w.contains("#EXT-X-TARGETDURATION:3\n"), "{w}");
        // a video's playlist (it ends) and a master playlist stay as they are
        assert!(live_window(&format!("{p}#EXT-X-ENDLIST\n")).is_none());
        assert!(live_window("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nhttps://x/index.m3u8\n").is_none());
    }

    #[test]
    fn rewrites_lines_and_uris() {
        let s = Server { port: 1, token: "t".into() };
        let audio = "https://manifest.googlevideo.com/api/manifest/hls_playlist/ip/1.2.3.4/index.m3u8";
        let segment = "https://rr1.googlevideo.com/videoplayback/ip/1.2.3.4/seg.ts";
        let m = format!("#EXTM3U\n#EXT-X-MEDIA:URI=\"{audio}\",TYPE=AUDIO\n#EXT-X-STREAM-INF:BANDWIDTH=1\n{segment}\n");
        let r = rewrite(&s, &m);
        let a = format!("http://127.0.0.1:1/t/m/{}.m3u8", encode(audio.as_bytes()));
        let g = format!("http://127.0.0.1:1/t/s/{}", encode(segment.as_bytes()));
        assert!(r.contains(&format!("URI=\"{a}\",TYPE=AUDIO")), "{r}");
        assert!(r.contains(&format!("\n{g}\n")), "{r}");
        // the same URL always gets the same local URL, and it leads back to it
        assert_eq!(rewrite(&s, &m), r);
        assert_eq!(url_of(&s, a.strip_prefix("http://127.0.0.1:1").unwrap()).as_deref(), Some(audio));
        assert_eq!(url_of(&s, g.strip_prefix("http://127.0.0.1:1").unwrap()).as_deref(), Some(segment));
        assert_eq!(url_of(&s, &format!("/x/s/{}", encode(segment.as_bytes()))), None);
        assert_eq!(url_of(&s, &format!("/t/s/{}", encode(b"https://example.com/x"))), None);
    }

    /// A real video through the server over the family its manifest is bound to:
    /// `cargo test live_proxy -- --ignored --nocapture`
    #[test]
    #[ignore]
    fn live_proxy() {
        crate::FAMILY.store(1, std::sync::atomic::Ordering::Relaxed);
        let mut p = crate::playback("9bZkp7q19f0").expect("playback");
        p.hls_url = player_url(&p.hls_url, p.is_live);
        assert!(p.hls_url.starts_with("http://127.0.0.1"), "{}", p.hls_url);
        let local = ureq::get(&p.hls_url).call().unwrap().body_mut().read_to_string().unwrap();
        let variant = local.lines().find(|l| l.starts_with("http://")).expect("a variant");
        let list = ureq::get(variant).call().unwrap().body_mut().read_to_string().unwrap();
        let segment = list.lines().find(|l| l.starts_with("http://")).expect("a segment");
        let mut resp = ureq::get(segment).call().unwrap();
        let bytes = resp.body_mut().read_to_vec().unwrap();
        eprintln!("segment {} bytes", bytes.len());
        assert!(bytes.len() > 1000);
        assert!(crate::captions::audio_tracks(&p.hls_url).is_ok());
    }
}

#[cfg(test)]
mod live_tests {
    use super::*;

    /// A live stream's playlist reloaded through the server, then a segment from the
    /// first load: `cargo test live_stream_proxy -- --ignored --nocapture`
    #[test]
    #[ignore]
    fn live_stream_proxy() {
        crate::FAMILY.store(1, std::sync::atomic::Ordering::Relaxed);
        let id = std::env::var("LIVE").unwrap_or_else(|_| "eTd0sdXRFqQ".into());
        let mut p = crate::playback(&id).expect("playback");
        p.hls_url = player_url(&p.hls_url, p.is_live);
        let get = |u: &str| ureq::get(u).call().unwrap().body_mut().with_config().limit(64 << 20).read_to_string().unwrap();
        let master = get(&p.hls_url);
        let variant = master.lines().find(|l| l.starts_with("http://")).expect("a variant").to_string();
        let t = std::time::Instant::now();
        let first = get(&variant);
        eprintln!("variant {} bytes in {:?}", first.len(), t.elapsed());
        for _ in 0..3 {
            get(&variant);
        }
        let segment = first.lines().filter(|l| l.starts_with("http://")).last().expect("a segment");
        let status = ureq::get(segment).config().http_status_as_error(false).build().call().unwrap().status();
        eprintln!("segment from the first load after 3 reloads: {status}");
        assert!(status.is_success());
    }
}
