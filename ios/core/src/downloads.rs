//! Downloads (the Android app's `DownloadWorker`): a video's separate H.264 video and
//! AAC audio streams, each saved to its own file for the app to join into one MP4
//! with AVFoundation (no re-encoding). The app names the folder and keeps the index;
//! the core keeps only the jobs that run, each on its own thread, for the app to poll.
//!
//! The streams come from the visionOS client's `adaptiveFormats`: plain URLs, no cipher
//! and no PO token (the iOS and Android VR clients' URLs are cut off after the first
//! MB without one, so iOS is only the fallback). They are fetched through the core's
//! `agent()`, over the IP family that asked for them, in 10 MB `Range` requests:
//! YouTube throttles or cuts off long single requests.

use super::{Result, anyhow, agent, best_thumb, ios, on_any_family, player_call, respond, visionos, visitor_data, arg};
use parking_lot::Mutex;
use serde::Serialize;
use serde_json::Value;
use std::collections::HashMap;
use std::ffi::c_char;
use std::fs::File;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering::Relaxed};
use std::time::{Duration, Instant};

/// The size of one `Range` request.
const CHUNK: u64 = 10 * 1024 * 1024;
/// How long a player response's URLs are used (YouTube gives them ~6 h).
const FRESH: Duration = Duration::from_secs(60 * 60);

/// One stream of `adaptiveFormats`.
#[derive(Debug, Clone, PartialEq)]
struct Stream {
    url: String,
    height: u32,
    fps: u32,
    bitrate: u64,
    /// bytes; 0 when YouTube didn't say
    size: u64,
    /// `approxDurationMs`: AVFoundation reads about twice the length from YouTube's
    /// DASH files, so the app cuts the tracks to this
    duration_ms: u64,
}

/// A quality a video can be downloaded in: H.264 video at that height.
#[derive(Serialize, Debug, Clone, PartialEq)]
pub struct Quality {
    pub height: u32,
    pub fps: u32,
    /// bytes of the video and the audio together
    pub size: u64,
}

/// What the download sheet offers for a video.
#[derive(Serialize, Debug, Clone, Default)]
pub struct DownloadInfo {
    pub id: String,
    pub title: String,
    pub channel: String,
    pub seconds: u64,
    pub thumbnail: String,
    /// highest first, one per height (its highest frame rate)
    pub qualities: Vec<Quality>,
    /// bytes of the M4A; 0 when there is no AAC audio
    pub audio_size: u64,
}

/// A player response's downloadable streams.
#[derive(Debug, Clone)]
struct Formats {
    info: DownloadInfo,
    video: Vec<Stream>,
    audio: Option<Stream>,
}

fn num(v: &Value, key: &str) -> u64 {
    match v.get(key) {
        Some(Value::Number(n)) => n.as_u64().unwrap_or(0),
        Some(Value::String(s)) => s.parse().unwrap_or(0),
        _ => 0,
    }
}

/// The H.264 MP4 videos and the best AAC audio of a player response (Android: `pickVideo`
/// and the `mp4a` audio). VP9 and AV1 are left out: AVFoundation's passthrough export
/// to MP4 is for H.264.
fn parse_formats(id: &str, r: &Value) -> Result<Formats> {
    let list = r.pointer("/streamingData/adaptiveFormats").and_then(Value::as_array).ok_or_else(|| anyhow!("no downloadable formats"))?;
    let mut video = Vec::new();
    let mut audio: Vec<(bool, Stream)> = Vec::new();
    for f in list {
        let (Some(url), Some(mime)) = (f.get("url").and_then(Value::as_str), f.get("mimeType").and_then(Value::as_str)) else { continue };
        let s = Stream {
            url: url.to_string(),
            height: num(f, "height") as u32,
            fps: num(f, "fps") as u32,
            bitrate: num(f, "bitrate"),
            size: num(f, "contentLength"),
            duration_ms: num(f, "approxDurationMs"),
        };
        if mime.starts_with("video/mp4") && mime.contains("avc1") && s.height > 0 {
            video.push(s);
        } else if mime.starts_with("audio/mp4") && mime.contains("mp4a") {
            // a dubbed video has a track per language: the original; and not the
            // loudness-compressed (DRC) copy
            let default = f.pointer("/audioTrack/audioIsDefault").and_then(Value::as_bool).unwrap_or(true);
            let drc = f.get("isDrc").and_then(Value::as_bool).unwrap_or(false);
            if default && !drc {
                audio.push((mime.contains("mp4a.40.2"), s));
            }
        }
    }
    // AAC-LC (itag 140) before HE-AAC, then the higher bitrate
    let audio = audio.into_iter().max_by_key(|(lc, s)| (*lc, s.bitrate)).map(|(_, s)| s);
    let audio_size = audio.as_ref().map_or(0, |a| a.size);
    let mut qualities: Vec<Quality> = Vec::new();
    let mut by_height = video.clone();
    by_height.sort_by_key(|s| std::cmp::Reverse((s.height, s.fps, s.bitrate)));
    for s in &by_height {
        if !qualities.iter().any(|q| q.height == s.height) {
            qualities.push(Quality { height: s.height, fps: s.fps, size: s.size + audio_size });
        }
    }
    let d = |p: &str| r.pointer(p).and_then(Value::as_str).unwrap_or_default().to_string();
    let thumbnail = Some(best_thumb(r.pointer("/videoDetails/thumbnail"))).filter(|t| !t.is_empty()).unwrap_or_else(|| format!("https://i.ytimg.com/vi/{id}/hqdefault.jpg"));
    Ok(Formats {
        info: DownloadInfo {
            id: id.to_string(),
            title: d("/videoDetails/title"),
            channel: d("/videoDetails/author"),
            seconds: d("/videoDetails/lengthSeconds").parse().unwrap_or(0),
            thumbnail,
            qualities,
            audio_size,
        },
        video,
        audio,
    })
}

/// The video to download for a wanted height: the highest at or under it (then the
/// higher frame rate), else the lowest there is (Android: "the closest lower one").
fn pick(video: &[Stream], height: u32) -> Option<&Stream> {
    video
        .iter()
        .filter(|s| s.height <= height)
        .max_by_key(|s| (s.height, s.fps, s.bitrate))
        .or_else(|| video.iter().min_by_key(|s| (s.height, std::cmp::Reverse(s.fps))))
}

/// The last formats per video, so the sheet's lookup and the download that follows ask
/// YouTube once.
static FORMATS: Mutex<Option<HashMap<String, (Instant, Formats)>>> = Mutex::new(None);

fn formats(video_id: &str) -> Result<Formats> {
    if let Some((at, f)) = FORMATS.lock().as_ref().and_then(|m| m.get(video_id)) {
        if at.elapsed() < FRESH {
            return Ok(f.clone());
        }
    }
    let usable = |r: Value| -> Result<Formats> {
        let f = parse_formats(video_id, &r)?;
        if f.audio.is_none() && f.video.is_empty() {
            return Err(anyhow!("no MP4 formats"));
        }
        Ok(f)
    };
    let f = on_any_family(|| {
        let vd = visitor_data().unwrap_or_default();
        player_call(video_id, &visionos(), &vd)
            .and_then(usable)
            .or_else(|e| player_call(video_id, &ios(), &vd).and_then(usable).map_err(|e2| anyhow!("{e}\n{e2}")))
    })?;
    let mut cache = FORMATS.lock();
    let map = cache.get_or_insert_with(HashMap::new);
    map.retain(|_, (at, _)| at.elapsed() < FRESH);
    map.insert(video_id.to_string(), (Instant::now(), f.clone()));
    Ok(f)
}

/// What the download sheet offers for a video.
pub fn info(video_id: &str) -> Result<DownloadInfo> {
    formats(video_id).map(|f| f.info)
}

// ---- jobs ----

/// Where a job stands, for the app's progress polling.
#[derive(Serialize, Debug, Clone, Default)]
pub struct Progress {
    /// "running", "done", "failed" or "cancelled"
    pub state: String,
    pub received: u64,
    /// 0 until the formats are known
    pub total: u64,
    /// the video's height and frame rate (0 for audio only)
    pub height: u32,
    pub fps: u32,
    /// the finished files
    pub video_file: Option<String>,
    pub audio_file: Option<String>,
    /// the streams' real lengths (0 when unknown): AVFoundation reads YouTube's DASH
    /// files as about twice as long, so the app cuts the tracks to these when it joins them
    pub video_ms: u64,
    pub audio_ms: u64,
    pub error: Option<String>,
}

struct Job {
    received: AtomicU64,
    cancel: AtomicBool,
    progress: Mutex<Progress>,
    chunk: u64,
}

static JOBS: Mutex<Option<HashMap<u64, Arc<Job>>>> = Mutex::new(None);
static NEXT_JOB: AtomicU64 = AtomicU64::new(1);

fn job(id: u64) -> Option<Arc<Job>> {
    JOBS.lock().as_ref().and_then(|m| m.get(&id).cloned())
}

/// Starts downloading a video (at `height` or the closest lower H.264 quality, or
/// only its audio) into `dir`; the job id to poll. The work happens on a thread.
pub fn start(video_id: &str, height: u32, audio_only: bool, dir: &str) -> Result<u64> {
    start_with(video_id, height, audio_only, dir, CHUNK)
}

fn start_with(video_id: &str, height: u32, audio_only: bool, dir: &str, chunk: u64) -> Result<u64> {
    std::fs::create_dir_all(dir)?;
    let id = NEXT_JOB.fetch_add(1, Relaxed);
    let job = Arc::new(Job {
        received: AtomicU64::new(0),
        cancel: AtomicBool::new(false),
        progress: Mutex::new(Progress { state: "running".into(), ..Default::default() }),
        chunk,
    });
    JOBS.lock().get_or_insert_with(HashMap::new).insert(id, job.clone());
    let (video_id, dir) = (video_id.to_string(), PathBuf::from(dir));
    std::thread::spawn(move || {
        let mut files = Vec::new();
        let result = run(&job, id, &video_id, height, audio_only, &dir, &mut files);
        let mut p = job.progress.lock();
        match result {
            Ok(()) => p.state = "done".into(),
            Err(e) => {
                for f in &files {
                    let _ = std::fs::remove_file(f);
                }
                p.video_file = None;
                p.audio_file = None;
                if job.cancel.load(Relaxed) {
                    p.state = "cancelled".into();
                } else {
                    p.state = "failed".into();
                    p.error = Some(e.to_string());
                }
            }
        }
    });
    Ok(id)
}

fn run(job: &Job, id: u64, video_id: &str, height: u32, audio_only: bool, dir: &Path, files: &mut Vec<PathBuf>) -> Result<()> {
    let f = formats(video_id)?;
    let audio = f.audio.clone().ok_or_else(|| anyhow!("This video has no AAC audio to download"))?;
    let video = if audio_only {
        None
    } else {
        Some(pick(&f.video, height).cloned().ok_or_else(|| anyhow!("This video has no H.264 video to download"))?)
    };
    {
        let mut p = job.progress.lock();
        p.total = audio.size + video.as_ref().map_or(0, |v| v.size);
        p.height = video.as_ref().map_or(0, |v| v.height);
        p.fps = video.as_ref().map_or(0, |v| v.fps);
        p.video_ms = video.as_ref().map_or(0, |v| v.duration_ms);
        p.audio_ms = audio.duration_ms;
    }
    if let Some(v) = &video {
        let path = dir.join(format!("{video_id}-{id}.video.mp4"));
        files.push(path.clone());
        fetch(job, v, &path)?;
        job.progress.lock().video_file = Some(path.to_string_lossy().into_owned());
    }
    let path = dir.join(format!("{video_id}-{id}.audio.m4a"));
    files.push(path.clone());
    fetch(job, &audio, &path)?;
    job.progress.lock().audio_file = Some(path.to_string_lossy().into_owned());
    Ok(())
}

/// Saves a stream in `job.chunk`-sized ranges; a failed range is asked for again from
/// where it stopped (four tries), the job's cancel flag is checked as bytes come in.
fn fetch(job: &Job, s: &Stream, path: &Path) -> Result<()> {
    let mut file = File::create(path)?;
    let mut pos = 0u64;
    let mut tries = 0;
    loop {
        if s.size > 0 && pos >= s.size {
            return Ok(());
        }
        let end = if s.size > 0 { (pos + job.chunk).min(s.size) - 1 } else { pos + job.chunk - 1 };
        let before = pos;
        match fetch_range(job, &s.url, pos, end, &mut file, &mut pos) {
            Ok(whole) => {
                tries = 0;
                // without a known size, a short range (or the whole file) is the end
                if whole || (s.size == 0 && pos - before < job.chunk) {
                    return Ok(());
                }
            }
            Err(e) if job.cancel.load(Relaxed) => return Err(e),
            Err(e) => {
                tries += 1;
                if tries >= 4 {
                    return Err(e);
                }
                std::thread::sleep(Duration::from_secs(tries));
            }
        }
    }
}

/// One range request, appended to `file`; `pos` follows the bytes written. `Ok(true)`
/// when the server sent the whole file instead.
fn fetch_range(job: &Job, url: &str, from: u64, to: u64, file: &mut File, pos: &mut u64) -> Result<bool> {
    let mut resp = agent()?
        .get(url)
        .header("Range", format!("bytes={from}-{to}"))
        .config()
        // a 10 MB range, also on a slow network; the agent's 20 s is for API calls
        .timeout_global(Some(Duration::from_secs(180)))
        .build()
        .call()?;
    let status = resp.status().as_u16();
    let whole = status == 200;
    if whole && from > 0 {
        return Err(anyhow!("the server ignored the range"));
    }
    if status != 206 && !whole {
        return Err(anyhow!("HTTP {status}"));
    }
    let mut body = resp.body_mut().as_reader();
    let mut buf = vec![0u8; 64 * 1024];
    loop {
        if job.cancel.load(Relaxed) {
            return Err(anyhow!("cancelled"));
        }
        let n = body.read(&mut buf)?;
        if n == 0 {
            return Ok(whole);
        }
        file.write_all(&buf[..n])?;
        *pos += n as u64;
        job.received.fetch_add(n as u64, Relaxed);
    }
}

/// A job's progress.
pub fn progress(id: u64) -> Result<Progress> {
    let job = job(id).ok_or_else(|| anyhow!("no such download"))?;
    let mut p = job.progress.lock().clone();
    p.received = job.received.load(Relaxed);
    Ok(p)
}

/// Stops a job that still runs (its files are deleted), or forgets a finished one (its
/// files are the app's now).
pub fn cancel(id: u64) {
    let Some(job) = job(id) else { return };
    job.cancel.store(true, Relaxed);
    if job.progress.lock().state != "running" {
        if let Some(m) = JOBS.lock().as_mut() {
            m.remove(&id);
        }
    }
}

// ---- C interface ----

/// What a video can be downloaded as: `{"ok": DownloadInfo}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_download_info(video_id: *const c_char) -> *mut c_char {
    respond(arg(video_id).and_then(|id| info(&id)))
}

/// Starts a download into the folder `dir`: `{"ok": job id}`. `height` is the wanted
/// quality (the closest lower one is used), `audio_only` non-zero for only the M4A.
#[unsafe(no_mangle)]
pub extern "C" fn st_download_start(video_id: *const c_char, height: i32, audio_only: i32, dir: *const c_char) -> *mut c_char {
    respond(arg(video_id).and_then(|id| arg(dir).and_then(|d| start(&id, height.max(0) as u32, audio_only != 0, &d))))
}

/// A download's progress: `{"ok": Progress}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_download_progress(job: u64) -> *mut c_char {
    respond(progress(job))
}

/// Cancels a running download (deleting its files) or forgets a finished one: `{"ok": null}`.
#[unsafe(no_mangle)]
pub extern "C" fn st_download_cancel(job: u64) -> *mut c_char {
    cancel(job);
    respond(Ok(()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn response() -> Value {
        json!({
            "videoDetails": { "title": "T", "author": "A", "lengthSeconds": "19",
                "thumbnail": { "thumbnails": [{ "url": "s", "width": 1 }, { "url": "big", "width": 9 }] } },
            "streamingData": { "adaptiveFormats": [
                { "itag": 315, "url": "u315", "mimeType": "video/webm; codecs=\"vp9\"", "height": 2160, "fps": 60, "contentLength": "900" },
                { "itag": 299, "url": "u299", "mimeType": "video/mp4; codecs=\"avc1.64002A\"", "height": 1080, "fps": 60, "bitrate": 9, "contentLength": "500" },
                { "itag": 137, "url": "u137", "mimeType": "video/mp4; codecs=\"avc1.640028\"", "height": 1080, "fps": 30, "bitrate": 5, "contentLength": "300" },
                { "itag": 135, "url": "u135", "mimeType": "video/mp4; codecs=\"avc1.4D401F\"", "height": 480, "fps": 30, "contentLength": "100" },
                { "itag": 397, "url": "u397", "mimeType": "video/mp4; codecs=\"av01.0.04M.08\"", "height": 480, "fps": 30, "contentLength": "80" },
                { "itag": 160, "signatureCipher": "s=x", "mimeType": "video/mp4; codecs=\"avc1.4D400C\"", "height": 144, "fps": 30 },
                { "itag": 139, "url": "u139", "mimeType": "audio/mp4; codecs=\"mp4a.40.5\"", "bitrate": 50, "contentLength": "20" },
                { "itag": 140, "url": "u140drc", "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"", "bitrate": 130, "isDrc": true, "contentLength": "41" },
                { "itag": 140, "url": "u140dub", "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"", "bitrate": 130, "contentLength": "42",
                    "audioTrack": { "audioIsDefault": false } },
                { "itag": 140, "url": "u140", "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"", "bitrate": 128, "contentLength": "40", "approxDurationMs": "19024" },
                { "itag": 251, "url": "u251", "mimeType": "audio/webm; codecs=\"opus\"", "bitrate": 160, "contentLength": "45" }
            ] }
        })
    }

    #[test]
    fn keeps_h264_and_the_original_aac_track() {
        let f = parse_formats("vid", &response()).unwrap();
        assert_eq!(f.video.iter().map(|s| s.url.as_str()).collect::<Vec<_>>(), ["u299", "u137", "u135"]);
        assert_eq!(f.audio.as_ref().map(|a| (a.url.as_str(), a.duration_ms)), Some(("u140", 19024)));
        assert_eq!(
            f.info.qualities,
            [Quality { height: 1080, fps: 60, size: 540 }, Quality { height: 480, fps: 30, size: 140 }]
        );
        assert_eq!((f.info.title.as_str(), f.info.channel.as_str(), f.info.seconds, f.info.thumbnail.as_str(), f.info.audio_size), ("T", "A", 19, "big", 40));
    }

    #[test]
    fn picks_the_closest_lower_quality() {
        let f = parse_formats("vid", &response()).unwrap();
        assert_eq!(pick(&f.video, 2160).map(|s| s.url.as_str()), Some("u299"));
        assert_eq!(pick(&f.video, 720).map(|s| s.url.as_str()), Some("u135"));
        // nothing that low: the lowest there is
        assert_eq!(pick(&f.video, 360).map(|s| s.url.as_str()), Some("u135"));
        assert_eq!(pick(&[], 720), None);
    }

    #[test]
    fn unknown_jobs_have_no_progress() {
        assert!(progress(999_999).is_err());
        cancel(999_999);
    }

    /// Polls a job until it stops.
    fn wait(id: u64) -> Progress {
        let start = Instant::now();
        loop {
            let p = progress(id).unwrap();
            if p.state != "running" {
                return p;
            }
            assert!(start.elapsed() < Duration::from_secs(300), "download took too long: {p:?}");
            std::thread::sleep(Duration::from_millis(200));
        }
    }

    /// An ISO base media file starts with an `ftyp` box.
    fn is_mp4(path: &str) -> bool {
        let mut head = [0u8; 8];
        File::open(path).and_then(|mut f| f.read_exact(&mut head)).is_ok() && &head[4..8] == b"ftyp"
    }

    #[test]
    #[ignore = "live network"]
    fn live_download_video_and_audio() {
        // "Me at the zoo": 19 s, public since 2005
        let id = "jNQXAC9IVRw";
        let info = info(id).unwrap();
        println!("{} / {} ({} s): {:?}, audio {} B", info.title, info.channel, info.seconds, info.qualities, info.audio_size);
        assert!(!info.qualities.is_empty() && info.audio_size > 0, "{info:?}");
        let dir = std::env::temp_dir().join(format!("st-dl-test-{}", std::process::id()));
        let dir_s = dir.to_string_lossy().into_owned();

        // small ranges, so one stream takes several requests
        let job = start_with(id, 240, false, &dir_s, 128 * 1024).unwrap();
        let p = wait(job);
        assert_eq!(p.state, "done", "{p:?}");
        let (v, a) = (p.video_file.clone().unwrap(), p.audio_file.clone().unwrap());
        let (vlen, alen) = (std::fs::metadata(&v).unwrap().len(), std::fs::metadata(&a).unwrap().len());
        println!("{}p{}: video {vlen} B, audio {alen} B, of {}", p.height, p.fps, p.total);
        assert!(p.height <= 240 && p.height > 0, "{p:?}");
        assert!(p.video_ms > 18_000 && p.audio_ms > 18_000, "{p:?}");
        assert_eq!(vlen + alen, p.total);
        assert_eq!(p.received, p.total);
        assert!(is_mp4(&v) && is_mp4(&a));
        cancel(job);
        assert!(progress(job).is_err(), "a finished job is forgotten");

        let job = start(id, 0, true, &dir_s).unwrap();
        let p = wait(job);
        assert_eq!(p.state, "done", "{p:?}");
        assert!(p.video_file.is_none() && p.height == 0);
        assert_eq!(std::fs::metadata(p.audio_file.as_ref().unwrap()).unwrap().len(), info.audio_size);

        // cancelled at once: no files are left
        let job = start_with(id, 1080, false, &dir_s, 4 * 1024).unwrap();
        std::thread::sleep(Duration::from_millis(150));
        cancel(job);
        let p = wait(job);
        assert_eq!(p.state, "cancelled", "{p:?}");
        let left: Vec<_> = std::fs::read_dir(&dir).unwrap().filter_map(|e| e.ok()).filter(|e| e.file_name().to_string_lossy().contains(&format!("-{job}."))).collect();
        assert!(left.is_empty(), "{left:?}");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
