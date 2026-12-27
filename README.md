# Couchlight

A free Mac app that turns folders of video files into a library of shows and movies, and plays them.

Point it at the folders you already have. `TvSeries.S01` and `TvSeries.S02` become one show with two seasons, and everything else goes under Movies. Your video files are never moved, renamed or changed.

**Needs** an Apple Silicon Mac with macOS 14.4 or later.

## What it does

- Groups folders into shows, seasons and episodes, including on external drives. If something is sorted wrongly, you can fix the match, merge shows or split them, and your choice stays.
- Remembers where you stopped in every video, and offers the next episode. Unplugging a drive does not lose your history.
- Plays MKV, MP4, MOV, AVI, WebM, WMV, MPEG, TS and RMVB, up to 4K with HDR10 and Dolby Vision.
- Finds subtitles beside your videos, searches OpenSubtitles for more, and fixes their timing.
- Adds posters, descriptions and ratings for shows, and descriptions for movies, with no key or account. Movie posters and ratings need a free TMDB key.
- Uses VLC's keyboard shortcuts, and works without a mouse. Press ⌘/ to see them.
- Has six colour themes.

Not supported: copy-protected videos, encrypted discs, and the fonts and positions in ASS subtitles, which show as plain text.

## Install

1. Download the `.dmg` from [Releases](https://github.com/brijeshbhakta30/couchlight/releases), open it, and drag **Couchlight** to **Applications**.
2. Open it. macOS blocks it the first time, because the app is not notarised by Apple.
3. Go to **System Settings > Privacy & Security**, scroll down, and choose **Open Anyway**.

Or allow it in Terminal, in place of steps 2 and 3:

```sh
xattr -dr com.apple.quarantine /Applications/Couchlight.app
```

With [Homebrew](https://brew.sh), this replaces step 1. Steps 2 and 3 are still needed the first time, but not when you update with `brew upgrade`:

```sh
brew install --cask brijeshbhakta30/tap/couchlight
```

## Optional keys

Two extras need a free key of your own. Enter it in **Settings**; it is kept in your Mac's Keychain.

- **Movie posters and ratings:** an API key from [TMDB](https://www.themoviedb.org/settings/api).
- **Subtitle search:** an API key from [OpenSubtitles](https://www.opensubtitles.com/consumers). Downloads are limited each day, and a free account raises the limit.

## Privacy

There are no analytics and no Couchlight account.

| Service | What it is sent | When |
|---|---|---|
| TVmaze | Titles of shows | If you allow it when asked |
| Wikipedia | Titles and years of movies | If you allow it when asked |
| TMDB | Titles, years, and season and episode numbers | After you add a key |
| OpenSubtitles | Titles, years, and season and episode numbers, plus the filename, a hash of the file and the language | Only when you search for subtitles |

Folder paths are never sent.

## Build it yourself

Needs Xcode 27 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`), and Node.js for the commit message checks.

```sh
npm install
swift test --package-path apps/mac/Packages/CouchlightCore

cd apps/mac
xcodegen generate
xcodebuild -project Couchlight.xcodeproj -scheme Couchlight \
  -destination "platform=macOS,arch=arm64" -derivedDataPath build build
open build/Build/Products/Debug/Couchlight.app
```

Commit messages follow [Conventional Commits](https://www.conventionalcommits.org), because release notes are made from them. [CLAUDE.md](CLAUDE.md) describes how the code is organised and how to run the app's own checks.

The website is one file, [apps/website/index.html](apps/website/index.html). Open it in a browser to see changes.

## Release a version

Releases are signed with a certificate named **Couchlight**. In GitHub it is kept in the `release` environment as `RELEASE_CERTIFICATE` (the `.p12` file in base64) and `RELEASE_CERTIFICATE_PASSWORD`. Use the same certificate every time, or macOS asks people for permissions again.

1. Check that the tests passed on `main`. The release does not run them again.
2. Push a version tag from `main`, such as `git tag v0.2.0 && git push origin v0.2.0`.
3. GitHub builds, signs and launches the app, then **publishes** it as the latest release.
4. The [Homebrew tap](https://github.com/brijeshbhakta30/homebrew-tap) picks it up within a day. To update it straight away, run its **Update** workflow.

To try the build on your own Mac without a certificate:

```sh
SIGN_IDENTITY=- apps/mac/Scripts/build-release.sh 0.1.0
```

## Licences

Couchlight is [MIT](LICENSE). It includes [AetherEngine](https://github.com/superuser404notfound/AetherEngine) 7.87.0 (LGPL 3.0) and FFmpeg 9.1 (LGPL 2.1), built with [these scripts](https://github.com/superuser404notfound/FFmpegBuild/tree/4.4.0). All licences are in the app under **Settings > About**.

Show information comes from [TVmaze](https://www.tvmaze.com) and movie descriptions from [Wikipedia](https://en.wikipedia.org), both under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).

This product uses the TMDB API but is not endorsed or certified by TMDB.
