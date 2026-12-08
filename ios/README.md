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

- search (title, channel, views, length, thumbnail)
- opening a video plays it straight away (AVPlayer, HLS), with AirPlay and the system controls

## Not done

Sign-in, subscriptions, library, comments, Shorts, captions, quality choice,
Picture in Picture and the lock screen's Now Playing, an unsigned IPA in CI.
