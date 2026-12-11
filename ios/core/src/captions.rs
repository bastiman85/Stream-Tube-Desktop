//! Captions and audio tracks for the player.
//!
//! Captions: the Apple clients' HLS manifests carry only the uploaded subtitle tracks
//! (no auto-generated ones) as renditions, so the app draws captions itself from the
//! player response's `captionTracks`, whose json3 files the core fetches and turns into
//! cues (the desktop app's `streams::parse_player` captions, json3 instead of WebVTT).
//!
//! Audio: a video with dubs lists one `#EXT-X-MEDIA TYPE=AUDIO` rendition per language,
//! all with `DEFAULT=NO`, so AVPlayer plays the first (Arabic, alphabetically). YouTube
//! marks the original in its own attributes, which AVFoundation doesn't expose: the
//! `YT-EXT-XTAGS` protobuf (`acont=original`), the content id ending in `.4`, and the
//! NAME ending in " - original" (the desktop app's `streams::hls_variants`).

use crate::{agent, text};
use anyhow::{Result, anyhow};
use serde::Serialize;
use serde_json::Value;

/// A caption track of a video (`captions.playerCaptionsTracklistRenderer.captionTracks`).
#[derive(Serialize, Debug, Clone, PartialEq)]
pub struct CaptionTrack {
    /// BCP-47 code: "en", "pt-BR", "zh-Hans"
    pub lang: String,
    /// as YouTube names it in the content language: "English", "English (auto-generated)"
    pub name: String,
    /// its json3 file, for `cues`
    pub url: String,
    /// made by speech recognition (`kind: "asr"`)
    pub auto: bool,
}

/// One caption on screen from `start` to `end` (seconds).
#[derive(Serialize, Debug, Clone, PartialEq)]
pub struct Cue {
    pub start: f64,
    pub end: f64,
    pub text: String,
}

/// An audio rendition of an HLS master playlist.
#[derive(Serialize, Debug, Clone, PartialEq)]
pub struct AudioTrack {
    /// the rendition's NAME, which AVFoundation gives as the option's `m3u8/NAME` metadata
    pub name: String,
    /// NAME without YouTube's " - original" / " - dubbed" ending
    pub label: String,
    /// LANGUAGE, the option's `extendedLanguageTag`
    pub lang: String,
    /// YT-EXT-AUDIO-CONTENT-ID: "en-US.4"
    pub id: String,
    /// YouTube's audio content kind: "original", "dubbed", "dubbed-auto", "descriptive",
    /// "secondary", or "" when the manifest doesn't say
    pub role: String,
}

/// The caption tracks of a player response, in YouTube's order.
pub fn caption_tracks(r: &Value) -> Vec<CaptionTrack> {
    let list = r.pointer("/captions/playerCaptionsTracklistRenderer/captionTracks").and_then(Value::as_array);
    list.into_iter()
        .flatten()
        .filter_map(|t| {
            let base = t.get("baseUrl").and_then(Value::as_str).filter(|u| !u.is_empty())?;
            let lang = t.get("languageCode").and_then(Value::as_str).unwrap_or_default().to_string();
            let name = Some(text(t.get("name"))).filter(|n| !n.is_empty()).unwrap_or_else(|| lang.clone());
            Some(CaptionTrack { lang, name, url: json3_url(base), auto: t.get("kind").and_then(Value::as_str) == Some("asr") })
        })
        .collect()
}

/// A track's `baseUrl` asking for json3 (it can come with `fmt=srv3`, or as a path).
fn json3_url(base: &str) -> String {
    let base = if base.starts_with('/') { format!("https://www.youtube.com{base}") } else { base.to_string() };
    let (path, query) = base.split_once('?').unwrap_or((&base, ""));
    let mut params: Vec<&str> = query.split('&').filter(|p| !p.is_empty() && !p.starts_with("fmt=")).collect();
    params.push("fmt=json3");
    format!("{path}?{}", params.join("&"))
}

/// The cues of a json3 caption file. Windows and styles are left out; an event without a
/// duration lasts until the next one (5 s at most). Auto-generated tracks roll up: an event's line
/// stays while the next one starts, so two cues can be on screen at once (YouTube's two
/// rows), and their "\n" append events are dropped. Styled uploaded tracks repeat each
/// event once per pen (a text layer and its shadow) and pad lines with zero-width spaces:
/// the repeats are dropped and the padding trimmed.
pub fn parse_json3(v: &Value) -> Vec<Cue> {
    let events: Vec<&Value> = v.get("events").and_then(Value::as_array).into_iter().flatten().collect();
    let ms = |e: &Value, k: &str| e.get(k).and_then(Value::as_f64);
    let mut out = Vec::new();
    for (i, e) in events.iter().enumerate() {
        let Some(segs) = e.get("segs").and_then(Value::as_array) else { continue };
        if e.get("aAppend").and_then(Value::as_i64) == Some(1) {
            continue;
        }
        let text: String = segs.iter().filter_map(|s| s.get("utf8").and_then(Value::as_str)).collect();
        let text = text.replace(['\u{200b}', '\u{200c}', '\u{200d}', '\u{2060}', '\u{feff}'], "");
        let text = text.lines().map(str::trim).filter(|l| !l.is_empty()).collect::<Vec<_>>().join("\n");
        if text.is_empty() {
            continue;
        }
        let start = ms(e, "tStartMs").unwrap_or(0.0);
        if out.iter().rev().take(4).any(|c: &Cue| c.start == start / 1000.0 && c.text == text) {
            continue;
        }
        let dur = ms(e, "dDurationMs").or_else(|| {
            events[i + 1..].iter().find_map(|n| ms(n, "tStartMs")).map(|n| (n - start).min(5000.0)).filter(|d| *d > 0.0)
        });
        let end = start + dur.unwrap_or(3000.0);
        out.push(Cue { start: start / 1000.0, end: end / 1000.0, text });
    }
    out.sort_by(|a, b| a.start.total_cmp(&b.start));
    out
}

/// Fetches a caption track (a `CaptionTrack::url`) over the core's IP family and returns its cues.
pub fn cues(url: &str) -> Result<Vec<Cue>> {
    if !url.starts_with("https://www.youtube.com/api/timedtext") {
        return Err(anyhow!("not a caption track URL"));
    }
    let v: Value = serde_json::from_str(&get_text(url)?)?;
    Ok(parse_json3(&v))
}

/// The audio renditions of an HLS master playlist (the player's `hls_url`), once each
/// (YouTube repeats them for every audio group), in the manifest's order.
pub fn audio_tracks(hls_url: &str) -> Result<Vec<AudioTrack>> {
    // a local `hls_proxy` URL: the manifest it stands for, fetched over its own family
    let hls_url = &crate::hls_proxy::original(hls_url);
    if !hls_url.starts_with("https://") {
        return Err(anyhow!("not an HLS URL"));
    }
    Ok(parse_audio(&get_text(hls_url)?))
}

fn get_text(url: &str) -> Result<String> {
    let mut resp = agent()?.get(url).call()?;
    let status = resp.status().as_u16();
    if status >= 400 {
        return Err(anyhow!("HTTP {status}"));
    }
    // a long video's auto-generated captions are several MB of json3
    Ok(resp.body_mut().with_config().limit(64 * 1024 * 1024).read_to_string()?)
}

/// The audio renditions of a master playlist's text.
pub fn parse_audio(master: &str) -> Vec<AudioTrack> {
    let mut out: Vec<AudioTrack> = Vec::new();
    for line in master.lines().filter(|l| l.starts_with("#EXT-X-MEDIA:")) {
        let a = attrs(&line["#EXT-X-MEDIA:".len()..]);
        let get = |k: &str| a.iter().find(|(key, _)| key == k).map(|(_, v)| v.clone()).unwrap_or_default();
        if get("TYPE") != "AUDIO" {
            continue;
        }
        let (name, lang, id) = (get("NAME"), get("LANGUAGE"), get("YT-EXT-AUDIO-CONTENT-ID"));
        let mut role = xtags(&get("YT-EXT-XTAGS")).into_iter().find(|(k, _)| k == "acont").map(|(_, v)| v).unwrap_or_default();
        if role.is_empty() && (id.ends_with(".4") || name.to_lowercase().ends_with(" - original")) {
            role = "original".into();
        }
        let label = match name.rsplit_once(" - ") {
            Some((base, _)) if !role.is_empty() && !base.trim().is_empty() => base.trim().to_string(),
            _ => name.clone(),
        };
        let track = AudioTrack { name, label, lang, id, role };
        let same = |t: &AudioTrack| if track.id.is_empty() { t.name == track.name && t.lang == track.lang } else { t.id == track.id };
        if !out.iter().any(same) {
            out.push(track);
        }
    }
    out
}

/// The attributes of an HLS tag (`KEY=value,KEY="quoted, value"`).
fn attrs(s: &str) -> Vec<(String, String)> {
    let mut out = Vec::new();
    let mut rest = s;
    while let Some((key, after)) = rest.split_once('=') {
        let (value, next) = if let Some(q) = after.strip_prefix('"') {
            let end = q.find('"').unwrap_or(q.len());
            (&q[..end], q.get(end + 1..).unwrap_or(""))
        } else {
            after.split_once(',').map(|(v, n)| (v, n)).unwrap_or((after, ""))
        };
        out.push((key.trim().to_string(), value.to_string()));
        rest = next.strip_prefix(',').unwrap_or(next);
    }
    out
}

/// `YT-EXT-XTAGS`: base64 of a protobuf with repeated `{1: key, 2: value}` pairs
/// (`acont`: `original` / `dubbed`, `lang`: `en-US`).
fn xtags(b64: &str) -> Vec<(String, String)> {
    let Some(bytes) = base64(b64) else { return Vec::new() };
    fields(&bytes)
        .into_iter()
        .filter(|(n, _)| *n == 1)
        .map(|(_, pair)| {
            let f = fields(pair);
            let s = |n: u64| f.iter().find(|(k, _)| *k == n).map(|(_, v)| String::from_utf8_lossy(v).into_owned()).unwrap_or_default();
            (s(1), s(2))
        })
        .collect()
}

/// The length-delimited fields of a protobuf message (other wire types end the walk).
fn fields(mut b: &[u8]) -> Vec<(u64, &[u8])> {
    fn varint(b: &mut &[u8]) -> Option<u64> {
        let mut v = 0u64;
        for shift in (0..64).step_by(7) {
            let (&byte, rest) = b.split_first()?;
            *b = rest;
            v |= u64::from(byte & 0x7f) << shift;
            if byte & 0x80 == 0 {
                return Some(v);
            }
        }
        None
    }
    let mut out = Vec::new();
    while let Some(tag) = varint(&mut b) {
        let Some(len) = (tag & 7 == 2).then(|| varint(&mut b)).flatten() else { break };
        let Some((field, rest)) = b.split_at_checked(len as usize) else { break };
        out.push((tag >> 3, field));
        b = rest;
    }
    out
}

/// Standard or URL-safe base64, padded or not.
fn base64(s: &str) -> Option<Vec<u8>> {
    let mut out = Vec::with_capacity(s.len() * 3 / 4);
    let (mut acc, mut bits) = (0u32, 0);
    for c in s.bytes().filter(|c| *c != b'=') {
        let v = match c {
            b'A'..=b'Z' => c - b'A',
            b'a'..=b'z' => c - b'a' + 26,
            b'0'..=b'9' => c - b'0' + 52,
            b'+' | b'-' => 62,
            b'/' | b'_' => 63,
            _ => return None,
        };
        acc = acc << 6 | u32::from(v);
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((acc >> bits) as u8);
        }
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn reads_caption_tracks_with_json3_urls() {
        let r = json!({ "captions": { "playerCaptionsTracklistRenderer": { "captionTracks": [
            { "baseUrl": "https://www.youtube.com/api/timedtext?v=x&lang=en&fmt=srv3", "languageCode": "en",
              "name": { "runs": [{ "text": "English" }] } },
            { "baseUrl": "/api/timedtext?v=x&lang=en&kind=asr", "languageCode": "en", "kind": "asr",
              "name": { "simpleText": "English (auto-generated)" } },
            { "languageCode": "de" }
        ] } } });
        let t = caption_tracks(&r);
        assert_eq!(t.len(), 2);
        assert_eq!((t[0].name.as_str(), t[0].auto), ("English", false));
        assert_eq!(t[0].url, "https://www.youtube.com/api/timedtext?v=x&lang=en&fmt=json3");
        assert_eq!((t[1].name.as_str(), t[1].auto), ("English (auto-generated)", true));
        assert_eq!(t[1].url, "https://www.youtube.com/api/timedtext?v=x&lang=en&kind=asr&fmt=json3");
        assert!(caption_tracks(&json!({})).is_empty());
    }

    #[test]
    fn parses_json3_cues() {
        let v = json!({ "events": [
            { "tStartMs": 0, "dDurationMs": 621880, "id": 1, "wpWinPosId": 1 },
            { "tStartMs": 80, "dDurationMs": 4320, "wWinId": 1, "segs": [{ "utf8": "i" }, { "utf8": " recreated", "tOffsetMs": 240 }] },
            { "tStartMs": 2550, "wWinId": 1, "aAppend": 1, "segs": [{ "utf8": "\n" }] },
            { "tStartMs": 2560, "dDurationMs": 4000, "segs": [{ "utf8": "game in " }, { "utf8": "real life" }] },
            { "tStartMs": 9000, "segs": [{ "utf8": " line one \n line two " }] },
            { "tStartMs": 9500, "segs": [{ "utf8": " " }] },
            { "tStartMs": 12000, "segs": [{ "utf8": "last" }] },
            // a styled track: the same event for the text and for its shadow, padded
            { "tStartMs": 20000, "dDurationMs": 1000, "segs": [{ "utf8": "\u{200b} \u{200b}- Red light.\u{200b}", "pPenId": 3 }] },
            { "tStartMs": 20000, "dDurationMs": 1000, "segs": [{ "utf8": "\u{200b} \u{200b}- Red light.\u{200b}", "pPenId": 4 }] }
        ] });
        let c = parse_json3(&v);
        assert_eq!(c, vec![
            Cue { start: 0.08, end: 4.4, text: "i recreated".into() },
            Cue { start: 2.56, end: 6.56, text: "game in real life".into() },
            Cue { start: 9.0, end: 9.5, text: "line one\nline two".into() },
            Cue { start: 12.0, end: 17.0, text: "last".into() },
            Cue { start: 20.0, end: 21.0, text: "- Red light.".into() },
        ]);
    }

    #[test]
    fn finds_the_original_among_dubbed_audio() {
        // two audio groups repeat the same renditions; the original comes last
        let m = r#"#EXTM3U
#EXT-X-MEDIA:URI="https://a/ar",TYPE=AUDIO,GROUP-ID="233",LANGUAGE="ar",NAME="العربية - dubbed",YT-EXT-XTAGS="Cg8KBWFjb250EgZkdWJiZWQKCgoEbGFuZxICYXI",YT-EXT-AUDIO-CONTENT-ID="ar.3",DEFAULT=NO,AUTOSELECT=YES
#EXT-X-MEDIA:URI="https://a/bn",TYPE=AUDIO,GROUP-ID="233",LANGUAGE="bn",NAME="bn - dubbed",YT-EXT-XTAGS="Cg8KBWFjb250EgZkdWJiZWQKCgoEbGFuZxICYm4",YT-EXT-AUDIO-CONTENT-ID="bn.3",DEFAULT=NO,AUTOSELECT=YES
#EXT-X-MEDIA:URI="https://a/en",TYPE=AUDIO,GROUP-ID="233",LANGUAGE="en-US",NAME="American English - original",YT-EXT-XTAGS="ChEKBWFjb250EghvcmlnaW5hbAoNCgRsYW5nEgVlbi1VUw",YT-EXT-AUDIO-CONTENT-ID="en-US.4",DEFAULT=NO,AUTOSELECT=YES
#EXT-X-MEDIA:URI="https://b/ar",TYPE=AUDIO,GROUP-ID="234",LANGUAGE="ar",NAME="العربية - dubbed",YT-EXT-XTAGS="Cg8KBWFjb250EgZkdWJiZWQKCgoEbGFuZxICYXI",YT-EXT-AUDIO-CONTENT-ID="ar.3",DEFAULT=NO,AUTOSELECT=YES
#EXT-X-MEDIA:URI="https://v/en",TYPE=SUBTITLES,GROUP-ID="vtt",LANGUAGE="en",NAME="English",DEFAULT=NO,AUTOSELECT=YES
#EXT-X-STREAM-INF:BANDWIDTH=313538,CODECS="avc1.4D4015,mp4a.40.5",RESOLUTION=426x240,AUDIO="233",SUBTITLES="vtt"
https://v/240
"#;
        let a = parse_audio(m);
        let got: Vec<_> = a.iter().map(|t| (t.label.as_str(), t.lang.as_str(), t.role.as_str())).collect();
        assert_eq!(got, [("العربية", "ar", "dubbed"), ("bn", "bn", "dubbed"), ("American English", "en-US", "original")]);
        assert_eq!(a[2].name, "American English - original");
        assert_eq!(a[2].id, "en-US.4");
    }

    #[test]
    fn marks_the_original_without_xtags() {
        let m = "#EXT-X-MEDIA:URI=\"u\",TYPE=AUDIO,GROUP-ID=\"1\",LANGUAGE=\"de\",NAME=\"Deutsch\",YT-EXT-AUDIO-CONTENT-ID=\"de.4\"\n\
                 #EXT-X-MEDIA:URI=\"u\",TYPE=AUDIO,GROUP-ID=\"1\",LANGUAGE=\"en\",NAME=\"English\"";
        let a = parse_audio(m);
        assert_eq!(a.iter().map(|t| (t.label.as_str(), t.role.as_str())).collect::<Vec<_>>(), [("Deutsch", "original"), ("English", "")]);
    }

    #[test]
    fn reads_quoted_attributes_and_xtags() {
        let a = attrs(r#"TYPE=AUDIO,NAME="a, b",CODECS="x,y",DEFAULT=NO"#);
        assert_eq!(a, [("TYPE", "AUDIO"), ("NAME", "a, b"), ("CODECS", "x,y"), ("DEFAULT", "NO")].map(|(k, v)| (k.to_string(), v.to_string())));
        assert_eq!(xtags("ChEKBWFjb250EghvcmlnaW5hbAoNCgRsYW5nEgVlbi1VUw"), [("acont".into(), "original".into()), ("lang".into(), "en-US".into())]);
        assert!(xtags("not base64!").is_empty());
    }
}
