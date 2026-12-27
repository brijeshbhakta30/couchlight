# Couchlight

A Mac app that turns folders of local video files into a library of shows and movies, and plays them.
`PLAN.md` is the full specification. Read the sections for the current milestone before starting it.

## Hard rules

1. **Never modify, rename, move or delete the user's video files.** Library folders are read-only to this app, with one exception: saving a subtitle file next to a video, only when the user turns that on, and never overwriting an existing file.
2. TVmaze receives only show titles, Wikipedia only movie titles and years, and neither until the user has agreed. TMDB receives only titles, years, and season and episode numbers. OpenSubtitles receives those plus the filename, file hash and language, and only when a subtitle search runs. Never send folder paths. No analytics.
3. A manual correction by the user always beats automatic matching, and survives rescans.
4. A disconnected drive must never wipe watch history. Mark its files unavailable and keep the records.
5. Never commit API keys, passwords or certificates, and never build API keys into a release. Each person enters their own in the app, kept in the Keychain.
6. Never download and run code without asking first, and only as section 10 of the plan allows.
7. Scanning, network and thumbnail work stays off the main thread.

## Build and run

Needs full Xcode 27 or later (AetherEngine does not build with 26), `brew install xcodegen`, and Node.js for the commit message checks (`npm install` once in the repository root).

```sh
# Test the core
swift test --package-path apps/mac/Packages/CouchlightCore

# Show how a folder's names would be sorted into shows and movies (read-only)
swift run --package-path apps/mac/Packages/CouchlightCore list-library ~/Movies

# Build and launch the app
cd apps/mac
xcodegen generate
xcodebuild -project Couchlight.xcodeproj -scheme Couchlight \
  -destination "platform=macOS,arch=arm64" -derivedDataPath build build
open build/Build/Products/Debug/Couchlight.app
```

Debug builds can measure playback. Put sample videos in `test-videos/` (ignored by Git) and keep the window visible, because macOS slows covered windows and frames then drop:

```sh
apps/mac/build/Build/Products/Debug/Couchlight.app/Contents/MacOS/Couchlight \
  --check --seconds=5 --window --file=test-videos/hevc-4k-hdr10.mp4
```

Check scanning with `--database=/tmp/test.sqlite --library=folder` in place of `--check`. The separate database keeps tests out of the real library. Add `--screens=folder` to go through the screens by keyboard and save pictures of them. `LibraryCheck.swift` lists the options.

`--history=play`, `resume`, `drive` and `next` check watch history on a library that was scanned before: force-quitting, resuming, ejecting a disk image during playback, and offering the next episode.

`--artwork=folder` checks artwork and matching. Point `--tmdb=http://127.0.0.1:8123/3/` at a stand-in server; with `--database`, the real key and services are never used. `--tvmaze=` and `--wikipedia=` set those addresses, and may name the real ones if the library holds only made-up files. `--ask` starts with the question whether to look things up.

`--subtitles=set` and then `kept` check subtitle files, timing and downloads, with `--opensubtitles=http://127.0.0.1:8124/api/v1/` as a stand-in.

`--finishing=folder` checks search, merge, split, themes and settings. Its files must all differ, because identical files share a fingerprint. Run checks under `caffeinate -diu`, or the Mac may sleep in the middle.

Add `--keys` to press the shortcuts and check what each one does. `PlaybackCheck.swift` lists the other options.

`SIGN_IDENTITY=- apps/mac/Scripts/build-release.sh 0.1.0` makes a test DMG and checks it. Releases have none of the checks above. To run those on optimised code, build with `-configuration Release SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG`.

`Couchlight.xcodeproj` and `App/Info.plist` are generated. Change `apps/mac/project.yml` instead, and run `xcodegen generate` again after adding or removing files in `App/`.

## Conventions

- The display name and app ID live only in `apps/mac/project.yml`. Code reads the name through `AppInfo`.
- `CouchlightCore` must not import SwiftUI or AppKit.
- Playback uses AetherEngine, not the MPVKit named in `PLAN.md`: it used about an eighth of the GPU power for 4K HDR. Where the plan names mpv properties, find the AetherEngine equivalent. It needs macOS 14.4.
- AetherEngine decodes subtitles but does not draw them. `SubtitleOverlay` does, so delay, speed, size and position are ours to build. ASS styles and positions need libass, which is not added yet.
- Keyboard shortcuts are VLC's Mac defaults, plus plain arrows and M. They replace the key table in `PLAN.md`. Add or change them only in `PlayerCommand.swift`: the menus, key handling and shortcut list are all built from it.
- Subtitle files go through `SubtitlePreparer` before the engine sees them: it finds the encoding and converts SAMI and MicroDVD, always into a temporary copy.
- Subtitle delay and speed are saved per video and subtitle (`SubtitleAdjustment`), keyed by the subtitle's contents. A season's timing applies only where an episode has none. Lines inside a video are read a minute ahead, so only files can change speed.
- `SubtitleQuery` holds everything OpenSubtitles is ever sent. Only a search by hash may be called an exact match, and only the file the user picks is downloaded.
- The database is in `CouchlightCore/Storage`. Never change a released migration, add another. Show and movie rows are rebuilt from the files after each scan by `LibrarySync`, so anything that must survive belongs in its own table, keyed by fingerprint or grouping key.
- A file's availability is its folder's `isAvailable`. Never delete file rows when a folder cannot be read or looks empty.
- Watch history belongs to a file's fingerprint, never to its row or path. The rules (resume, watched, what is next) are in `CouchlightCore/Progress`.
- Saving a position must not redraw the library: `outlines` watches only the library tables. After changing history, call `showHistory()`.
- Before a drive is ejected, `LibraryModel` closes everything on it and waits for the files to be let go. Anything new that keeps library files open must stop there too.
- Shows come from TVmaze and then TMDB, movies from TMDB and then Wikipedia: `MetadataService.order`. TMDB needs a key, the others only `ArtworkModel.looksUp`. TVmaze and Wikipedia are CC BY-SA, so wherever their text is shown in full, `Rating` links to its page. Wikipedia's posters are copyrighted: do not use them. IMDb's terms do not clearly allow this app.
- What the services say is in `titleMatch`, `seasonInfo` and `episodeInfo`, keyed by grouping key and year or by `MetadataID`, such as `tvmaze:169`. `source = manual` is the user's choice, and only `Metadata.choose` and `matchAutomatically` may change it.
- When unsure, `TitleMatcher` matches nothing. Shows merge only when both matches are confident.
- TMDB's terms forbid keeping its data for more than six months. `Metadata` refreshes it after five and deletes it before six. TVmaze's is refreshed after two weeks, for its ratings, and never deleted.
- Pictures go through `ArtworkImage`, which reads them from disk at the size shown. `FrameGrabber` is the only thing that opens videos for pictures, and it stops for playback and ejecting.
- There is one window, besides Settings. `RootView` shows the player over the library while `PlayerModel.hasVideo`. Every key press goes through `PlayerInput`: to the player's commands while a video is open, otherwise to `LibraryNavigator`.
- A screen in the library gives the navigator a `KeyboardGrid` of what it shows, so the arrow keys and the layout cannot disagree.
- `mergeChoice`, `splitChoice` and `splitFolder` hold what the user joined and took apart. `GroupingChoices` applies them on every sync, after the merges by match, so they always win. `showPart` is rebuilt.
- A picture that fills its space is larger than what shows. `clipped()` hides the rest but it still catches clicks, so it needs `allowsHitTesting(false)`, as in `ArtworkImage`.
- In the library, typing a letter starts a search, so plain letters cannot be library shortcuts.
- Colours come only from `Theme`, through `@Environment(\.theme)`. `ThemeModel` decides which one. The player is always black.
- Quality badges come from the file itself. The filename counts only until it has been read. See `VideoQuality`.
- What plays next comes from `UpNext` in the core. `PlayerModel` owns the countdown, and going back into the video withdraws it.
- `PlaybackProblem` turns failures into plain words. The engine's own messages only go to the log. The engine plays files with only sound, so `PlayerModel` stops those itself.
- Keep one `AetherEngine` for the app's lifetime. Once a video has ended it must be loaded again. `PlayerModel` handles this.
- Work on one milestone at a time (section 12). At the end, run the tests, report what works and what does not, give steps to check by hand, then stop for approval.
- `apps/mac/Package.resolved` pins every package, because the project is not in Git. XcodeGen copies it into the project. After changing a version, resolve the packages and copy the new file back.
- The website is one file with no outside requests. Its themes repeat `Theme.swift`, so change both. It may describe only what the released app does.
- After changing a package's version, update `LicencesView` and run `Scripts/check-licences.sh`. The icon is drawn by `Scripts/draw-icon.swift`.
- Do not add dependencies beyond section 3 without asking. Pin exact versions, and check the current README before using an API.
- If the plan is wrong or impossible somewhere, say so and propose a change. Do not quietly work around it.
- Never commit video files. Tests use empty files, or a few seconds of test pattern made with FFmpeg.
- Commit after each working step, using Conventional Commits (`feat:`, `fix:`, `perf:`). Release notes are built from these.
