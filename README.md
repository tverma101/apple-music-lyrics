# Apple Music Lyrics

[English](README.md) | [简体中文](README.zh-CN.md)

An unofficial macOS menu bar app that displays synchronized lyrics for the
current track in Music.app. It reads Apple Music's existing on-disk cache and
can optionally look up missing lyrics on LRCLIB.

This is an independent fork of [Takpap/apple-music-lyrics](https://github.com/Takpap/apple-music-lyrics).
Its additions include a Rust lyrics backend, local LRC support, optional LRCLIB
lookups, and immersive lyrics controls. Upstream retains credit for the original
application.

## Upstream demo

https://github.com/user-attachments/assets/0540ded7-f40e-46ad-a44f-2382c24b169a

> [!IMPORTANT]
> This project relies on a private Music.app cache format. It can stop working
> after a macOS update and is not suitable for App Store distribution without
> replacing the data source.

## Features

- Native AppKit menu bar app with no Dock icon
- Word-timed karaoke highlighting from Apple Music TTML
- English fallback translations generated on-device when Apple has no translation
- Toggle menu-bar lyrics and karaoke highlighting directly in the popover
- Karaoke highlighting uses original word timing when available and estimates word timing from synced lyric lines otherwise
- Adjustable menu-bar width fits full lines when readable and scrolls longer lines. Open the popover for the full lyric, including unsynced text.
- Always-on-top floating lyrics panel with animated line changes
- Immersive and compact desktop floating-lyrics modes
- Hover controls with window locking, click-through, and Option-key temporary interaction
- Click a nearby lyric line to seek, with optional translation and transliteration display
- Scroll through lyrics manually; the view snaps to a line and resumes playback follow automatically
- Per-display window positions, configurable Space behavior, and native macOS 26 glass
- Global shortcuts: `Control-Option-L` to show/hide and `Control-Option-K` to lock/unlock
- Full-screen player with volume, mute, and AirPlay controls
- Open at Login on macOS 13 and later
- Export the current lyrics as LRC (line- or word-timed), SRT, or plain text, optionally with translations and transliterations
- Automatic daily and manual update checks against this fork’s GitHub Releases, with a View Release Page option when a newer stable release is published (no in-app download or installation)
- Automatic cache rescanning after track changes
- No third-party Swift packages, analytics, or account-token extraction; the Rust backend uses quick-xml and rusqlite. Optional LRCLIB fallback lookups are off by default

Apple Music supplies timed `<span>` elements that may contain one or more
characters. Highlighting inside a multi-character span is interpolated by this
app; Apple does not necessarily provide a separate timestamp for every character.

## How It Works

```text
Music.app --AppleScript--> track metadata and playback position
    |
    +--local CFNetwork cache--> Apple catalog JSON + word-timed TTML
                                      |
                                      v
                         English fallback if Apple translation is missing
                                      |
                                      v
                         status bar and floating lyrics
```

The cache reader looks under:

```text
~/Library/Caches/com.apple.Music/Cache.db
~/Library/Caches/com.apple.Music/fsCachedData/
```

It matches responses using the track title, artist, album, and duration. The
cache database is opened read-only. If its schema is unavailable, the app falls
back to scanning recent cache files.

## Compatibility

- macOS 12 or later
- Music.app
- Apple Music catalog tracks whose lyrics response has been cached by Music.app

For a local audio track, put a timed `.lrc` file next to the audio with the same
basename, such as `song.lrc` beside `song.mp3`. An LRC named
`<Artist> - <Title>.lrc` in
`~/Library/Application Support/AppleMusicLyrics/Lyrics/` takes precedence.
Matching cached Apple lyrics can fill missing translations and pronunciation
without changing your lyric text or timestamps. Use **Refresh** after editing an
LRC next to an audio file.

Building from source requires Xcode 26 or later (the macOS 26 SDK) and a
stable Rust toolchain with Cargo.
The app links the Rust lyrics backend into the main executable. The backend handles Apple Music
cache reads, lyrics parsing, matching, and export. Music.app automation and the macOS
translation framework are integrated through Swift.

## Build And Run

Run directly from the Swift package:

```bash
./scripts/run.sh
```

Create a locally signed application bundle:

```bash
./scripts/package-app.sh
open "dist/Apple Music Lyrics.app"
```

Install the generated bundle for the current machine:

```bash
ditto "dist/Apple Music Lyrics.app" "/Applications/Apple Music Lyrics.app"
```

### If The Downloaded App Will Not Open

Release builds use ad-hoc signing and are not yet notarized by Apple. After a
browser download, macOS may report that the app cannot be verified or is
damaged. First confirm that the app came from
[this fork's GitHub Releases](https://github.com/tverma101/apple-music-lyrics/releases).
Neither the release location nor the supplied checksum independently proves the
publisher's identity. Prefer building reviewed source locally. If you have
independently established trust in the exact artifact and choose to proceed,
macOS provides the following manual option:

1. Try to open `Apple Music Lyrics.app` once and dismiss the warning.
2. Open **System Settings > Privacy & Security**.
3. Scroll down to **Security** and find the message saying that
   `Apple Music Lyrics.app` was blocked.
4. Click **Open Anyway**, then confirm **Open** when prompted. macOS may ask for
   Touch ID or the administrator password.

![Open Apple Music Lyrics from Privacy & Security](static/gatekeeper-open-anyway.png)

The app should open normally afterward. A newly downloaded or updated build may
require the same confirmation again.

If **Open Anyway** does not appear or the app still will not open, build the
application locally from source rather than disabling macOS security checks.
The SHA-256 checksum supplied in the same GitHub release can detect corruption
or inconsistent downloads; it does not independently authenticate the
publisher. This fork does not have a pinned publisher signing identity or
update-signing key, so the app only checks for newer releases and opens the
release page for review. It does not automatically download or install updates.
Prefer a locally built, reviewed source revision when publisher identity
matters. Developer ID signing, notarization and authenticated update signatures
are separate requirements; do not override macOS security checks for an artifact
you do not trust.

## Releases

Maintainers of this fork can publish their own releases. Pushing a
semantic-version tag automatically runs the GitHub Actions release workflow:

```bash
git tag -a v1.0.0 -m "Release v1.0.0"
git push origin v1.0.0
```

The workflow runs the test suite, builds an `arm64` + `x86_64` universal app,
and publishes these assets to a GitHub Release:

- `Apple-Music-Lyrics-<version>-macos-universal.zip`
- `Apple-Music-Lyrics-<version>-macos-universal.dmg`
- `SHA256SUMS.txt`

Release builds are ad-hoc signed unless `CODESIGN_IDENTITY` is supplied to the
packaging script. Ad-hoc signing does not replace Developer ID signing and Apple
notarization, so downloaded builds may still show a Gatekeeper warning.

## Permissions

On first launch, allow Apple Music Lyrics to control **Music** under:

```text
System Settings > Privacy & Security > Automation
```

The app uses the macOS process API to determine whether Music.app is running,
so it does not need permission to control **System Events**. It also does not
require Full Disk Access or read Apple account credentials.

### Error While Music Is Playing

The first time the app reads the current track, macOS asks whether Apple Music
Lyrics may control Music. Choose **Allow**. If the prompt does not appear, or
the app still shows Error while a song is playing, check:

```text
System Settings > Privacy & Security > Automation > Apple Music Lyrics > Music
```

If Apple Music Lyrics is missing from the Automation list, quit the app, run
the following commands in Terminal, and choose **Allow** when macOS asks again:

```bash
tccutil reset AppleEvents local.applemusiclyrics
open "/Applications/Apple Music Lyrics.app"
```

An ad-hoc signed build may require renewed permission after it is reinstalled
or upgraded.

## Menu Actions

| Action | Description |
| --- | --- |
| Show / Hide Floating Lyrics | Toggle the floating panel (`Control-Option-L` globally) |
| Lock / Unlock Floating Lyrics | Prevent moving and resizing (`Control-Option-K` globally) |
| Click Through Floating Lyrics | Pass pointer input to the app underneath; hold `Option` to interact temporarily |
| Refresh Lyrics | Rescan Music.app's local lyrics cache |
| Export Lyrics | Save the current lyrics as LRC (line/word), SRT, or TXT, or copy them; optionally include translations and transliterations |
| Diagnostic Log | View, copy, or reveal the local diagnostic log in Finder |
| Quit Apple Music Lyrics | Exit the app |

The floating panel's position, size, and visibility are remembered between
launches.

## Diagnostic Log

The app records local diagnostics for the lyrics cache and parsing pipeline at:

```text
~/Library/Logs/Apple Music Lyrics/diagnostic.log
```

At 512 KB, the existing log is rotated to `diagnostic.previous.log`. The log
includes the app and macOS versions, cache candidate counts, parsing results,
and current song and artist metadata needed for troubleshooting. It never
includes lyrics text. Use **Diagnostic Log** in the menu to view and screenshot
the log, copy it, or reveal the file in Finder. Users should review the contents
before sharing and may remove any metadata they do not want to disclose.

## Testing

Run deterministic parser and provider tests:

```bash
cargo test --locked --manifest-path Backend/Cargo.toml --target-dir .build/rust
./scripts/build-backend.sh
swift test
```

An opt-in integration test checks the current Music.app track against the real
local cache. Start a cached catalog track first, then run:

```bash
APPLE_MUSIC_CACHE_INTEGRATION=1 \
  swift test --filter AppleMusicCacheIntegrationTests
```

No copyrighted lyrics are stored in the test fixtures.

## Project Layout

```text
Backend/                                Rust lyrics backend
Sources/AppleMusicLyrics/
  AppMain.swift                         App entry point
  AppDelegate.swift                     Polling and application state
  NowPlayingService.swift               Music.app AppleScript integration
  AppleMusicCacheLyricsProvider.swift   Cache index and track matching
  RustLyricsBackend.swift              Swift bindings for the Rust lyrics backend
  OnDeviceLyricsTranslator.swift        English translation fallback
  KaraokeRenderer.swift                 Floating-panel highlighting
  MenuBarController.swift               Status item and smooth title renderer
  FloatingLyricsWindow.swift            Floating lyrics panel
  LyricsService.swift                   Lyrics source selection and translation
  Models.swift                          Shared data models
  AppPreferences.swift                  UserDefaults preferences
  DiagnosticLogger.swift               Bounded local troubleshooting log
  AppleScriptRunner.swift               AppleScript execution helper

Tests/AppleMusicLyricsTests/             Unit, translation, and opt-in integration tests
Resources/AppIcon.png                    App icon source image
Resources/AppIcon.icns                   macOS application bundle icon
scripts/run.sh                           Release build and direct launch
scripts/package-app.sh                   Local app bundle packaging
scripts/create-release-artifacts.sh      Universal ZIP and DMG creation
.github/workflows/release.yml            Tag-triggered GitHub Release workflow
```

## Known Limitations

- Apple does not provide lyrics content through a supported public MusicKit API.
- The private cache schema and JSON fields may change without notice.
- Apple Music cache lyrics cannot appear until Music.app has downloaded the matching response.
- By default, a cache miss only triggers local rescans; the optional LRCLIB lookup can be enabled in Settings.
- Status bar items cannot use the application-menu area to the left of a MacBook notch.
- The app bundle is ad-hoc signed for local use, not notarized for distribution.

## Optional LRCLIB fallback

Enable **Search LRCLIB for Missing Lyrics** under Settings → Menu Bar to look up
lyrics when a user LRC file and Apple Music’s local cache have no match. The
setting is off by default. Requests send the track title and artist to
`lrclib.net`. Exact lookups also send the album and duration. When Apple
Music’s lyrics become available, the app switches to them automatically.

## English translations

When Apple Music's cached lyrics do not include an English translation, the
overlay detects the lyric language and uses Apple's Translation framework with
an installed language pair. The original Apple lyric text and TTML timestamps
remain unchanged; translated text appears beneath each timed line. Lyrics are
not sent to a third-party translation service. Translation requires macOS 26 or
later and an installed source-to-English language pair. Apple-provided
translations take precedence.

## Contributing

Bug reports and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md)
for development and test expectations.

## License And Disclaimer

The source code is available under the [MIT License](LICENSE).

Lyrics and related metadata remain the property of their respective rights
holders and are not licensed by this repository. This project is not affiliated
with, endorsed by, or sponsored by Apple Inc. Apple Music is a trademark of
Apple Inc.
