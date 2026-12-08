# Stream Tube for iOS (prototype)

A SwiftUI app on top of a small Rust core. It searches YouTube and plays a
video with AVPlayer from the HLS manifest that YouTube's Apple clients get.

- `core/`: the Rust core (`staticlib`). Search, and the player request with the
  visionOS client and then the iOS one, as the desktop app's `src/api/streams.rs`
  does. Swift calls it through C functions that return JSON (`include/streamtube_core.h`).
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

Sign-in, Shorts, Subscriptions, You, Settings (placeholders now), comments,
search suggestions and filters, the ⋮ menu's actions, captions, quality choice,
an unsigned IPA in CI.
