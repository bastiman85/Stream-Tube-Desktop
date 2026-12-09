//! A video's chapters (the desktop app's `innertube::watch_next`, Android's
//! `info.streamSegments`): the player bar's chapter markers, else the macro markers, else
//! "0:00 Intro" lines in the description.

use serde::Serialize;
use serde_json::Value;

use super::{best_thumb, find_all, text};

#[derive(Serialize, Debug, Clone, PartialEq, Default)]
pub struct Chapter {
    pub title: String,
    /// where it starts, in seconds
    pub start: f64,
    /// empty when YouTube gives none (description chapters)
    pub thumbnail: String,
}

/// The chapters of a `next` response, in order.
pub fn parse(response: &Value, description: &str) -> Vec<Chapter> {
    let mut chapters = Vec::new();
    let mut found = Vec::new();
    find_all(response, "chapterRenderer", &mut found);
    for c in found {
        chapters.push(Chapter {
            title: text(c.get("title")),
            start: c.get("timeRangeStartMillis").and_then(Value::as_f64).unwrap_or(0.0) / 1000.0,
            thumbnail: best_thumb(c.get("thumbnail")),
        });
    }
    if chapters.is_empty() {
        let mut markers = Vec::new();
        find_all(response, "macroMarkersListItemRenderer", &mut markers);
        for c in markers {
            if let Some(t) = parse_duration(&text(c.get("timeDescription"))) {
                chapters.push(Chapter { title: text(c.get("title")), start: t as f64, thumbnail: best_thumb(c.get("thumbnail")) });
            }
        }
        // the macro markers can hold "key moments" twice: keep one per start
        chapters.sort_by(|a, b| a.start.total_cmp(&b.start));
        chapters.dedup_by(|a, b| a.start == b.start);
    }
    // the player overlay and the engagement panel list the same chapters
    let mut seen = Vec::new();
    chapters.retain(|c| {
        let new = !seen.contains(&c.start.to_bits());
        seen.push(c.start.to_bits());
        new
    });
    if chapters.is_empty() {
        chapters = from_description(description);
    }
    chapters
}

/// "1:02:03" -> 3723.
fn parse_duration(s: &str) -> Option<u64> {
    let s = s.trim();
    if s.is_empty() {
        return None;
    }
    s.split(':').try_fold(0u64, |total, part| Some(total * 60 + part.trim().parse::<u64>().ok()?))
}

/// "0:00 Intro" style lines (a time among a line's first three words); at least three
/// chapters, the first at 0:00, as YouTube requires.
pub fn from_description(desc: &str) -> Vec<Chapter> {
    let mut out = Vec::new();
    for line in desc.lines() {
        let words: Vec<&str> = line.split_whitespace().collect();
        let stamp = words.iter().take(3).enumerate().find_map(|(i, w)| {
            let w = w.trim_matches(|c: char| matches!(c, '(' | ')' | '[' | ']' | '-'));
            w.contains(':').then(|| parse_duration(w)).flatten().map(|t| (i, t))
        });
        let Some((idx, secs)) = stamp else { continue };
        let title = words
            .iter()
            .enumerate()
            .filter(|(i, _)| *i != idx)
            .map(|(_, w)| *w)
            .collect::<Vec<_>>()
            .join(" ")
            .trim_start_matches(|c: char| matches!(c, '-' | '–' | ':' | '|') || c.is_whitespace())
            .to_string();
        out.push(Chapter { title, start: secs as f64, thumbnail: String::new() });
    }
    if out.len() >= 3 && out[0].start == 0.0 { out } else { Vec::new() }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn description_chapters() {
        let d = "Intro text\n0:00 Intro\n1:30 - The middle\n(12:05) End part\nsee the link at 3:00, not a chapter";
        let c = from_description(d);
        assert_eq!(c.len(), 3, "{c:?}");
        assert_eq!((c[1].title.as_str(), c[1].start), ("The middle", 90.0));
        assert_eq!((c[2].title.as_str(), c[2].start), ("End part", 725.0));
        // too few, or not from 0:00
        assert!(from_description("0:00 a\n1:00 b").is_empty());
        assert!(from_description("0:10 a\n1:00 b\n2:00 c").is_empty());
    }

    #[test]
    fn player_bar_chapters() {
        let ch = |t: &str, ms: u64| json!({ "chapterRenderer": {
            "title": { "simpleText": t }, "timeRangeStartMillis": ms,
            "thumbnail": { "thumbnails": [{ "url": "https://i.ytimg.com/a.jpg", "width": 168 }] } } });
        // the same list twice, as in the player overlay and the decorated player bar
        let r = json!({ "a": { "chapters": [ch("Intro", 0), ch("Part two", 65_000)] },
                        "b": { "chapters": [ch("Intro", 0), ch("Part two", 65_000)] } });
        let c = parse(&r, "0:00 x\n1:00 y\n2:00 z");
        assert_eq!(c.len(), 2, "{c:?}");
        assert_eq!((c[1].title.as_str(), c[1].start), ("Part two", 65.0));
        assert_eq!(c[0].thumbnail, "https://i.ytimg.com/a.jpg");
    }

    /// `cargo test -- --ignored live_chapters`: a video with chapters.
    #[test]
    #[ignore]
    fn live_chapters() {
        let w = crate::watch("rfscVS0vtbw").unwrap();
        println!("{} chapters, first {:?}", w.chapters.len(), w.chapters.get(1));
        assert!(w.chapters.len() >= 3);
    }
}
