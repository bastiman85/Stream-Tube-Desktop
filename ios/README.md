# Stream Tube for iOS (prototype)

A SwiftUI app on top of a small Rust core. It searches YouTube and plays a
video with AVPlayer from the HLS manifest that YouTube's Apple clients get.

- `core/`: the Rust core (`staticlib`). Search, the Shorts feed, comments (`core/src/comments.rs`), and the player request
  with the visionOS client and then the iOS one, as the desktop app's `src/api/streams.rs`
  does. `core/src/account.rs` is the desktop app's `auth.rs`, trimmed: the TV device-code
  sign-in and the signed-in account's home and subscriptions feeds and playlists. The core
  keeps nothing on disk; the app keeps the refresh token in the Keychain and passes an
  access token to each signed-in call. Swift calls the core through C functions that
  return JSON (`include/streamtube_core.h`).
- `App/`: the SwiftUI app. `project.yml` is an [XcodeGen](https://github.com/yonaskolb/XcodeGen) spec.

The core is a trimmed copy of the desktop code for now. A real port would move
`src/api` into a crate that both apps use.

## Build and run

Needs Xcode, XcodeGen (`brew install xcodegen`) and the Rust iOS targets:

```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
ios/build-core.sh                 # builds ios/build/StreamTubeCore.xcframework
cd ios/App && xcodegen            # writes StreamTube.xcodeproj
open StreamTube.xcodeproj         # run on a simulator or your iPhone
```

Core tests, including a live one against YouTube:

```sh
cargo test --manifest-path ios/core/Cargo.toml -- --include-ignored
```

## Install without Xcode

`.github/workflows/ios.yml` builds the app unsigned on GitHub's runners: an IPA
(`StreamTube-<version>-ios-unsigned.ipa`) and an AltStore source (`altstore-source.json`,
written by `ios/altstore-source.sh`). A release carries both. Sign it on your side with
[AltStore](https://altstore.io) or [SideStore](https://sidestore.io) and a free Apple ID
(the signature lasts 7 days and they renew it; 3 apps at a time), or add the source
`https://github.com/<owner>/<repo>/releases/latest/download/altstore-source.json` to get
updates there.

## Works in the simulator

Laid out like the Android app (`Android/StreamTube-Android`: shell, `VideoCard`,
watch page, classic mini player, search), in its dark and light palettes:

- Home: logo top bar, topic chips (All, Gaming, Music, Podcasts, Live, Movies &
  trailers; signed out these are video searches, as the Android app falls back to),
  video cards with avatar and `channel • views • age`
- watch page: player, title and `views • date ...more` (opens the description),
  channel row with Subscribe, action pills, comment count, related videos
- the player shrinks to the mini player above the bottom navigation (chevron or
  pull down) and keeps playing; tap or swipe up to open it again
- search with a pasted YouTube link opening the video
- bottom navigation: Home, Shorts, Subscriptions, You
- sign-in with a code (YouTube's TV device flow, like the desktop and Android apps): from
  Settings or the You tab, the code shown big, a button that opens youtube.com/activate
  with it filled in, and polling until it is approved; signed in, Home's "All" is the
  account's home feed, Subscriptions its subscriptions feed, and You its playlists
  (Watch later, Liked videos and its own), each opening a list of its videos; the TV
  feeds carry no channel pictures, so the core looks each channel's up once (by id, or
  by name when a card has no id) and keeps them while the app runs
- Shorts: a vertical pager, each Short on its own looped player, playing only while on
  screen (the main player pauses), more loaded as the end nears; Android's action rail
  on the right: Like with the count and Dislike (on the account, signed in), Comments
  with the count, Share; a Short plays its original audio track and, signed in, is
  reported to the watch history like a video
- comments in a panel over the Short, and under the player on the watch page: more as
  you scroll, replies a tap away (reading only: YouTube answers HTTP 400 to the TV
  sign-in on its WEB client, so liking, replying and posting need a browser session like
  the desktop app's; `core/src/comments.rs` and the panel have the parts for it, shown only
  when YouTube sends the commands)
- the player is the Android app's (`PlayerControls.kt`, `Seekbar.kt`,
  `PlayerSettingsSheet.kt`), drawn over an `AVPlayerLayer`: tap to show or hide (hidden
  after 3 s while playing; Settings > Player), double tap left or right to seek 10 s (more
  taps add more), hold for 2x (both configurable in Settings > Gestures), previous / play /
  next, the seek bar on the video's edge with the scrub
  time and the storyboard's frame for it (the player response's storyboard spec, the level
  closest to 200 px wide, as the Android app picks), autoplay switch, captions, and a settings sheet with quality (the HLS variants),
  speed, captions, audio track, audio only, loop, zoom to fill and a sleep timer; fullscreen
  turns the phone sideways (or turn it yourself), upright leaves it
- Settings > Player (Android's): the start quality on Wi-Fi and on mobile data
  (`NWPathMonitor`'s expensive path, capped with `preferredMaximumResolution`) or the last
  one picked, the default speed or each channel's own, autoplay, loop, resume where a video
  was left (positions kept on this device), audio only (the manifest's audio rendition
  played alone, the thumbnail in place of the picture), original audio or AVPlayer's own
  pick, background play, automatic PiP, rotate to fullscreen, the controls' timeout, the
  title in fullscreen, the scrub preview and chapters on the seek bar. Not ported: the
  preferred codec (AVPlayer picks the HLS variant's codec itself), end screen cards (none in
  the app) and the floating mini player
- chapters, as on Android (`core/src/chapters.rs`: the player bar's chapters, else the macro
  markers, else "0:00 Intro" lines in the description): a row of chapter cards on the watch
  page with "View all", a chapters panel (the playing one highlighted, a tap jumps to it),
  the chapter's title beside the time in the player, gaps in the seek bar where chapters
  start and the chapter in the scrub preview; Settings > Feed & content "Hide chapters"
- dubbed videos play their original audio: YouTube lists every dub in the HLS manifest with
  `DEFAULT=NO`, so AVPlayer would take the first (Arabic); the core
  (`core/src/captions.rs`) reads the manifest's `YT-EXT-XTAGS` (`acont=original`) and the
  player selects that rendition in the `.audible` group before it starts. The settings
  sheet's Audio track page (when there are dubs) lists them as YouTube names them,
  "American English (original)", "Deutsch (dubbed)"
- captions are drawn by the app over the video (white on a see-through black box, above the
  seek bar, larger in fullscreen): the Apple clients' manifests carry only the uploaded
  subtitle tracks, so the core returns the player response's caption tracks (auto-generated
  ones too) and fetches one as json3 cues. The captions button turns on the content
  language's track (else the device language's, else the first) or turns them off, the
  Captions page picks another, and once on they stay on for the next video
- You: a History row (Android's) and a History page with the account's watch history;
  signed in, what you watch is reported to it the way the desktop app does with its TV
  sign-in (a playback ping, then watchtime pings), unless "Save watch history" is off
- when YouTube bot-checks this network over one IP family, the core switches to the
  other for the rest of the run (the desktop app's fix)
- downloads (Android's): the watch page's Download pill opens a sheet with the video's
  H.264 qualities and sizes, or Audio only (M4A); the core (`core/src/downloads.rs`)
  fetches the visionOS client's video and audio streams in 10 MB ranges over the same IP
  family on a thread the app polls for progress, and the app joins them into one MP4
  with AVFoundation (no re-encoding). A Downloads page (from the You tab and Settings) with
  progress, cancel, swipe or ⋮ to delete, and tap to play the file offline; Settings >
  Downloads has the default quality, audio only and Wi-Fi only (`NWPathMonitor`). The
  iOS and Android VR clients' stream URLs stop after the first MB without a PO token;
  the visionOS client's don't
- iPhone Duo and iPad: the feeds in two columns or more (`VideoGrid`); the watch page in
  two columns sideways, split at the fold when the Duo is half open (`UIHingeInteraction`),
  and upright on a half open Duo the player ends above the fold and the details start
  below it; video and feeds reach under the Duo's vertical status bar
  (`verticalBarEdge`) while buttons stay clear of it and the camera; turning the phone
  sideways goes fullscreen only where the height is compact, and the fullscreen button
  picks the side the phone is held in from gravity (the rotation lock keeps the device
  orientation upright)
- Now Playing on the lock screen and in the Dynamic Island (title, channel,
  thumbnail, position), and playback goes on with the screen locked or the app
  in the background (`UIBackgroundModes: audio`)

Tested on an iPhone 15 Pro: Picture in Picture starts by itself when you leave
the app while a video plays, its "back to app" button opens the watch page, the
lock screen shows play/pause and ±10 s, and the video keeps playing (as sound)
when the phone is locked. The simulator can't show PiP
(`isPictureInPictureSupported()` is false there) or the lock screen buttons.

Build for a device: `xcodebuild … DEVELOPMENT_TEAM=<team> PRODUCT_BUNDLE_IDENTIFIER=<your id>
-allowProvisioningUpdates`, then `xcrun devicectl device install app`. Debug
builds print `[st]` lines (scene phase, PiP) to the console
(`devicectl device process launch --console`).

Silent test runs in the simulator (debug builds):
`xcrun simctl spawn <device> defaults write io.github.avaneesh-inamdar.StreamTube STMuted -bool true`

## Not done

Settings beyond the account, history, likes and subscribing, Shorts' like and comment
rail, channel avatars on the TV feeds' cards (the desktop app looks them up), comments,
search suggestions and filters, the ⋮ menu's actions, quality choice, a caption style
setting.
