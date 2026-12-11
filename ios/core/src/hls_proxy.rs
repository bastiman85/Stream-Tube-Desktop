//! A local HTTP server that hands AVPlayer an HLS stream over the right IP family.
//!
//! googlevideo URLs only play from the address they were handed out to (`/ip/<addr>/`).
//! When a bot check moves the core's player request to the other IP family (or IPv4 only
//! is on), the manifest is bound to that family, but AVPlayer fetches it over the
//! system's preferred one and every segment answers 403: the video never starts. Then
//! the player gets a `http://127.0.0.1` URL instead; this server fetches each playlist
//! and segment over the family in its URL and rewrites the playlists' URLs to itself
//! (the desktop app's `player::proxy`, trimmed to HLS).
use anyhow::{Result, anyhow};
use parking_lot::Mutex;
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::Arc;

struct Server {
    port: u16,
    /// any app can reach a loopback port: every path starts with this secret
    token: String,
    urls: Mutex<HashMap<u64, String>>,
    next: Mutex<u64>,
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
    let s = Arc::new(Server { port, token: token(), urls: Mutex::new(HashMap::new()), next: Mutex::new(0) });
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
/// is held to one family, else the manifest itself.
pub fn player_url(hls_url: &str) -> String {
    if !needed() || family_of_url(hls_url).is_none() {
        return hls_url.to_string();
    }
    let Some(s) = server() else { return hls_url.to_string() };
    local(&s, hls_url)
}

/// The manifest behind a URL `player_url` gave out (the URL itself for any other).
pub fn original(url: &str) -> String {
    let Some(s) = SERVER.lock().clone() else { return url.to_string() };
    id_of(&s, url.strip_prefix(&format!("http://127.0.0.1:{}", s.port)).unwrap_or(""))
        .and_then(|id| s.urls.lock().get(&id).cloned())
        .unwrap_or_else(|| url.to_string())
}

fn local(s: &Server, url: &str) -> String {
    let id = {
        let mut n = s.next.lock();
        *n += 1;
        *n
    };
    let mut urls = s.urls.lock();
    // one entry per playlist and segment: old ones belong to videos no longer playing
    if urls.len() > 20_000 {
        urls.retain(|k, _| *k + 10_000 >= id);
    }
    urls.insert(id, url.to_string());
    let kind = if is_playlist(url) { "m" } else { "s" };
    let ext = if kind == "m" { ".m3u8" } else { "" };
    format!("http://127.0.0.1:{}/{}/{kind}/{id}{ext}", s.port, s.token)
}

fn is_playlist(url: &str) -> bool {
    url.contains("/api/manifest/") || url.split('?').next().is_some_and(|p| p.ends_with(".m3u8"))
}

/// The entry id in a request path `/<token>/<m|s>/<id>[.m3u8]`, None without the secret.
fn id_of(s: &Server, path: &str) -> Option<u64> {
    let rest = path.strip_prefix('/')?;
    let given = rest.get(..s.token.len())?;
    let same = given.bytes().zip(s.token.bytes()).fold(0u8, |acc, (a, b)| acc | (a ^ b)) == 0;
    let rest = rest[s.token.len()..].strip_prefix('/')?;
    let (_, id) = rest.split_once('/')?;
    same.then(|| id.trim_end_matches(".m3u8").parse().ok()).flatten()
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
    let Some(url) = id_of(s, &path).and_then(|id| s.urls.lock().get(&id).cloned()) else {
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
    fn rewrites_lines_and_uris() {
        let s = Server { port: 1, token: "t".into(), urls: Mutex::new(HashMap::new()), next: Mutex::new(0) };
        let m = "#EXTM3U\n#EXT-X-MEDIA:URI=\"https://manifest.googlevideo.com/api/manifest/hls_playlist/ip/1.2.3.4/index.m3u8\",TYPE=AUDIO\n#EXT-X-STREAM-INF:BANDWIDTH=1\nhttps://rr1.googlevideo.com/videoplayback/ip/1.2.3.4/seg.ts\n";
        let r = rewrite(&s, m);
        assert!(r.contains("URI=\"http://127.0.0.1:1/t/m/1.m3u8\",TYPE=AUDIO"), "{r}");
        assert!(r.contains("\nhttp://127.0.0.1:1/t/s/2\n"), "{r}");
        assert_eq!(id_of(&s, "/t/m/1.m3u8"), Some(1));
        assert_eq!(id_of(&s, "/x/m/1.m3u8"), None);
    }

    /// A real video through the server over the family its manifest is bound to:
    /// `cargo test live_proxy -- --ignored --nocapture`
    #[test]
    #[ignore]
    fn live_proxy() {
        crate::FAMILY.store(1, std::sync::atomic::Ordering::Relaxed);
        let mut p = crate::playback("9bZkp7q19f0").expect("playback");
        p.hls_url = player_url(&p.hls_url);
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
