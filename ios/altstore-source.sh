#!/bin/zsh
# Writes an AltStore / SideStore source (JSON) for one unsigned IPA on a GitHub release:
#   ios/altstore-source.sh <ipa> <version> <build number> <owner/repo> > altstore-source.json
# Users add https://github.com/<owner/repo>/releases/latest/download/altstore-source.json
# as a source; AltStore then offers updates when a newer release carries a newer IPA.
set -euo pipefail

ipa="$1" version="$2" build="$3" repo="$4"
name="${ipa:t}"
size=$(stat -f %z "$ipa")
date=$(date -u +%Y-%m-%dT%H:%M:%SZ)
bundle_id=io.github.avaneesh-inamdar.StreamTube
min_os=$(sed -n 's/^ *iOS: "\(.*\)"/\1/p' "${0:A:h}/App/project.yml")

jq -n \
    --arg version "$version" --arg build "$build" --arg date "$date" \
    --arg url "https://github.com/$repo/releases/download/v$version/$name" \
    --argjson size "$size" --arg minOS "$min_os" \
    --arg site "https://github.com/$repo" \
    --arg icon "https://raw.githubusercontent.com/$repo/main/assets/logo.png" \
    --arg bundle "$bundle_id" '
{
  name: "Stream Tube",
  identifier: ($bundle + ".source"),
  subtitle: "YouTube without ads, for iOS",
  website: $site,
  iconURL: $icon,
  apps: [{
    name: "Stream Tube",
    bundleIdentifier: $bundle,
    developerName: "Stream Tube contributors",
    subtitle: "YouTube without ads",
    localizedDescription: "An unofficial YouTube client: Home, Shorts, Subscriptions, sign-in, SponsorBlock, downloads, Picture in Picture and background playback. Unsigned: AltStore or SideStore signs it with your Apple ID.",
    iconURL: $icon,
    versions: [{
      version: $version,
      buildVersion: $build,
      date: $date,
      downloadURL: $url,
      size: $size,
      minOSVersion: $minOS,
      localizedDescription: ("Stream Tube " + $version)
    }],
    appPermissions: { entitlements: [], privacy: {} }
  }],
  news: []
}'
