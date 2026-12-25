<p align="center">
  <img src="assets/brand/logo.png" alt="Podavio" width="240">
</p>

<p align="center">
  A free podcast player for Android, Windows, and Linux.<br>
  Subscribe to any RSS feed, with no account and no ads in the app.<br>
  Mark an ad once on a downloaded episode, and Podavio skips it in the other downloads of the show.
</p>

<p align="center">
  <a href="https://github.com/neosis91/podavio/releases/latest"><img alt="Download" src="https://img.shields.io/github/v/release/neosis91/podavio?label=download&color=2ea44f"></a>
  <a href="LICENSE"><img alt="GPL-3.0 only" src="https://img.shields.io/badge/license-GPL--3.0--only-blue"></a>
</p>

<p align="center">
  <a href="https://github.com/neosis91/podavio/releases/latest"><b>GitHub release</b></a>
  ·
  <a href="https://podavio.org/download"><b>podavio.org/download</b></a>
</p>

## Features

- Search Apple Podcasts, Podcast Index, and fyyd, and add a show by RSS address
- Import and export subscriptions as OPML
- Unplayed episodes, a reorderable playlist, favorites, recent plays, and statistics
- A player with a remembered position, playback speed, skips, audio effects, and a sleep timer
- Episode downloads, including automatic downloads, for offline listening
- Skip ads: mark an ad on a downloaded episode, and Podavio finds and skips it in the other downloads of the show
- Chapters, a light, dark, or system theme, eco mode, and comfortable or compact lists
- Chromecast, Android Auto, and a standalone Wear OS player
- Backup and restore of the library, and optional synchronization with gPodder or Nextcloud
- An update check against the latest GitHub release, and sharing the Android app on the local network

## Screenshots

<p align="center">
  <img src="assets/screenshots/01-home.png" alt="Home" width="200" />
  <img src="assets/screenshots/02-player.png" alt="Player" width="200" />
  <img src="assets/screenshots/03-subscriptions.png" alt="Subscriptions" width="200" />
  <img src="assets/screenshots/04-podcast.png" alt="Podcast" width="200" />
</p>
<p align="center">
  <img src="assets/screenshots/05-ad-skip.png" alt="Ad skip" width="200" />
  <img src="assets/screenshots/06-analysis.png" alt="Analysis" width="200" />
  <img src="assets/screenshots/07-library.png" alt="Library" width="200" />
  <img src="assets/screenshots/08-stats.png" alt="Statistics" width="200" />
</p>
<p align="center">
  <img src="assets/screenshots/09-explore.png" alt="Explore" width="200" />
  <img src="assets/screenshots/10-episode.png" alt="Episode" width="200" />
  <img src="assets/screenshots/11-eco-mode.png" alt="Eco mode" width="200" />
  <img src="assets/screenshots/12-downloads.png" alt="Downloads" width="200" />
</p>
<p align="center">
  <img src="assets/screenshots/13-desktop.png" alt="Desktop" width="800" />
</p>

## Skipping ads

Skipping ads is the main strength of Podavio. After an episode is downloaded, the listener marks the ad on the waveform. Podavio then looks for the same sound in the other downloaded episodes of the show and skips it during playback. The same marking also covers a sponsor read, a jingle, an intro, an outro, a self-promo, a network sting, or another stretch the listener wants to pass. Nothing is detected on its own: the listener places the first mark.

During playback of a downloaded episode, Podavio jumps to the end of a marked stretch whose kind is set to skip. A banner offers to undo the jump. Ads are skipped while playing that downloaded file. Streaming and Chromecast play the publisher’s file as it arrives.

### Podcast creators

Skipping an ad leaves the podcast platform and the episode as they are.

- The episode is downloaded from the publisher before an ad can be marked. That request is the same download any other player would make. The platform still counts it.
- Podavio keeps the start and the end of the ad on the device. The audio file stays the file that was downloaded. It is not cut, rewritten, or sent back.

Analysis reads the downloaded file on the device to build a fingerprint and a waveform. Those stay on the device with the library. On Linux and Windows, that reading uses `ffmpeg` when it is installed.

## Data

- A podcast is an RSS feed. The audio stays on the publisher’s server. Podavio plays it, caches it, or downloads it.
- Search and suggestions query Apple Podcasts, Podcast Index, and fyyd.
- Subscriptions are exchanged as OPML.
- The library, downloaded files, playback position, marked ads, fingerprints, and waveforms stay on the device.
- Marking an ad does not change the downloaded episode file.

## Privacy

Podavio does not ask for an account and does not show ads.

The GitHub release sends crashes to [Sentry](https://sentry.io) so they can be tied to a version. [Sentry](https://github.com/getsentry/sentry) is free software. That report includes the IP address. Only the opening of the app is traced.

A build compiled without the Sentry address sends nothing. That is the case for a local `flutter run`, and it will be the case for an F-Droid build, which compiles the repository without that secret.

## Which file to download

The [latest release](https://github.com/neosis91/podavio/releases/latest) contains:

- Android: `podavio-*-android-arm64-v8a.apk` for most phones. `universal` when the architecture is unknown. `armeabi-v7a` and `x86_64` are provided as well. Android 8 is the minimum. `podavio-*-android-wear.apk` is the Wear OS player. It is installed on the watch, not on the phone. The watch plays on its own, and syncs the library with the phone when both are nearby.
- Windows: `podavio-*-windows-x64.msi`. Opening it installs Podavio for the current user and adds a Start menu shortcut. `podavio-*-windows-x64.zip` extracts and runs with `podavio.exe`, without a shortcut.
- Linux: `podavio-*-x86_64.AppImage`. `chmod +x podavio-*-x86_64.AppImage` then run it. The AppImage bundles libmpv and its codecs. The system still provides GTK 3. Analysing a downloaded episode also needs `ffmpeg`. On EndeavourOS and Arch Linux, the AUR package `podavio-bin` is installed with `yay -S podavio-bin`.

The page [podavio.org/download](https://podavio.org/download) points to the same files. When the app offers an update, it opens that page.

macOS and iOS build from source. They are not in the release.

## Translating

Interface strings live in `l10n/`, one JSON file per language: Arabic, Chinese, Dutch, English, French, German, Hindi, Indonesian, Italian, Japanese, Korean, Polish, Portuguese, Russian, Spanish, and Turkish. The key is the English text. In `l10n/en.json`, each value repeats its key. The other files hold the translation.

To add a string, write it in code with `context.tr('…')`, add it to `l10n/en.json`, then to the languages that already exist. Then:

```bash
dart run tool/l10n_generate.dart
```

The script rewrites `lib/l10n/messages.dart`. Do not edit that file by hand. A missing translation shows the English text.

## Questions

**Is an account required?**
No. An RSS feed is enough.

**Where does the audio go?**
It stays with the podcast’s publisher. Podavio does not host it.

**Does skipping an ad hurt the podcast?**
The episode is downloaded in full before an ad can be marked. The platform still sees that download. Playback later jumps over the marked times on the device.

**Does Podavio edit the episode file?**
No. An ad mark is a pair of times kept on the device. The downloaded audio is unchanged.

**Does the release send data?**
It sends crashes to Sentry, with the IP address, so the app can be fixed. A build without the Sentry address does not.

**How do I update?**
The app compares the installed version with the latest GitHub release. The button opens [podavio.org/download](https://podavio.org/download).

## Contributing

Report an idea or a defect in the [issues](https://github.com/neosis91/podavio/issues).

A change starts on a branch and opens toward `develop`. That merge is a squash. The merge from `develop` into `main` is a merge commit, without a squash: that merge publishes the GitHub release.

Please read the [code of conduct](CODE_OF_CONDUCT.md) before taking part.

## Sponsors

Sentry sponsors Podavio and provides crash reporting for the release.

<p align="center">
  <a href="https://sentry.io/for/open-source/"><img src="https://sentry-brand.storage.googleapis.com/sentry-wordmark-dark-280x84.png" alt="Sentry" width="280" height="84"></a>
</p>

## License

Podavio is free software, under the GNU General Public License v3.0 only. The text is in [LICENSE](LICENSE). There are no ads, no subscription, and no paid feature in the app.

Episodes stay on their publishers’ servers. Podavio reads the feed and the file. The program is provided as is, without warranty, as the license states.
