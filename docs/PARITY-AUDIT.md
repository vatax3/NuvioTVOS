# Functional parity audit — tvOS 1.0.51 vs Android TV 1.1.0-beta.7

Audit date: 2026-08-25, re-derived against 1.0.31 on 2026-08-26, tracked forward since.
Supersedes the audit published with 1.0.15. Twenty releases landed while it was open, so the
table below is the live record and the lists that follow are kept in step with it.

## Scope and evidence

Baseline revisions, exact:

- tvOS `v1.0.31` — commit `19aef3d`, where the table below was derived;
- Android TV `0.8.9-beta` — commit `f40c422ee`, tagged 2026-08-25, the same;
- Android TV `1.0.0` — commit `9f17e8bf4`, tagged 2026-09-19, the current upstream release and
  its first non-beta tag.

Upstream has since tagged `0.8.10-beta` through `1.0.0`; each window is triaged in its own
section below rather than folded into the table, so what was measured against which tree stays
readable.

### The previous audit measured the wrong tree

This pass began by re-fetching upstream, and that immediately invalidated a claim in the
1.0.15 document. That audit named `0.8.7-beta` (`91c1355`) as its baseline, but the local
clone was shallow and its `HEAD` was `3303cd1` — an **ancestor** of `0.8.7-beta`, not the tag.
Every "absent upstream" finding it made was measured against a tree older than the release it
cited. One withdrawal was wrong because of it (see *Corrections*, below).

The lesson is procedural and worth keeping: **fetch before auditing, and check out the tag by
name.** This pass works from `git worktree add --detach <tag>`, so the compared tree is the
tagged release and nothing else.

### What this pass re-derived

Structural comparison, re-run from scratch against `0.8.9-beta`:

- all 300 upstream preference keys against every string literal in `Sources/`;
- the screen/route inventory (40 upstream `*Screen.kt`, 46 settings files, 84 player files);
- the API-client inventory (16 Retrofit interfaces) and their build-time configuration;
- the 139 commits between `0.8.7-beta` and `0.8.9-beta`, for subsystems added since;
- targeted reads of the subsystems those turned up.

Rows below marked ✻ were re-verified in this pass. Unmarked rows are carried from the 1.0.15
audit's screen-by-screen comparison and were not independently re-derived here.

Legend: **Parity** = same viewer outcome; **Adapted** = intentional tvOS implementation;
**Partial** = meaningful behaviour missing; **Missing** = no implementation; **Forced** = the
platform refuses the upstream approach.

## Result by product area

| Area | Status | Difference |
|---|---|---|
| First run | Parity | Three Android screens are one three-step tvOS flow. |
| Profiles | Parity | Avatars, launch selection, create/edit/delete, PIN, restricted profiles. |
| Nuvio account and sync | Adapted | QR sign-in, device codes, linked devices, per-profile sync. Library and — since 1.0.36 — watch-progress deletions are pushed before each pull; upstream replays a mutation log instead, which is a different shape for the same guarantee. |
| Main navigation | Adapted | Same destinations; sidebar focus behaviour is tvOS-native. |
| Home layouts and hero ✻ | Partial | Classic/Grid/Modern, hero, catalog order, collections, focus-hold expansion, the classic focus gradient, and since 1.0.19 the Continue Watching toggle and the rating-visibility control. No inline focused trailers. |
| Poster options dialog | Parity | Since 1.0.18 a long press on any poster offers library add/remove, watched/unwatched, removal from Continue Watching and the detail screen. Since 1.0.25 the watched row covers series too, walking every aired episode — specials and unaired excluded — with one remote call rather than one per episode. Since 1.0.30 the viewer's own Trakt lists are managed from it, and removing a title from Simkl asks first — that removal calls `sync/history/remove`, so it erases every episode marked watched there. Trakt's removal touches only the watchlist and is not warned about, which is narrower than upstream's generic warning and checked against our own writes. **None of it was reachable until 1.0.32** — see below. Since 1.0.78 a library status row, and an "in library" bookmark on posters. |
| Addons | Parity | Install, enable, order, remove, rename and catalog configuration. An addon's own settings are reached by handing off its remote `configure` URL to a phone, which is what upstream's addon config server exists to avoid needing — see *Forced*. Since 1.0.77, Stremio tracking addons: `player` and `library` events, and consent before one is installed. |
| Search | Parity for the Stremio surface | Debounced results, recent queries, cancellation, paginated See All. The private discovery service is unavailable. |
| Discover | Parity for addon catalogs | Tail pagination, de-duplication, cancellation. |
| Detail and metadata ✻ | Partial | Metadata, cast, companies, trailers, More like this, comments, parental guidance, and since 1.0.19 `videos[].rating` from addon metadata plus the rating-visibility rules including hide-until-watched. Since 1.0.27 the TMDB franchise-collection row and since 1.0.29 the episode-options overlay — which was the only route to marking a single episode watched without playing it, and there was none. The ratings tab's per-episode IMDb scores are declined: upstream reads them from its own service, whose address is a build secret (`SeriesGraphApi.kt`, `IMDB_RATINGS_API_BASE_URL`). |
| Collections | Parity | Data shape, live folder sources, ordering, sync. `focusGifUrl`/`heroVideoUrl` retained but not rendered. |
| Local library/progress ✻ | Parity | Save/remove, Continue Watching, watched threshold, per-profile persistence, account sync, removal from Continue Watching (1.0.18) and a sort control (1.0.19). **Until 1.0.36 neither a removal nor an un-marking survived an account sync** — see the 1.0.0 triage below. **Through 1.0.63 a title watched on another device never reached Continue Watching** (#4): sync brought its resume point but no artwork, and the rail skips a row it cannot draw. Home now fetches the missing previews from the installed metadata addons, as upstream hydrates every entry ([RemoteProgressService.swift:373](../Sources/Data/RemoteProgressService.swift#L373)). Since 1.0.78 the library carries upstream's statuses (Watching, Plan to Watch, On Hold, Completed, Dropped), synced and set from watch activity, and "watched" is upstream's fixed 90% rather than the next-episode setting. |
| Trakt | Parity | OAuth, progress, list reads, comments, related titles, scrobbling, `sync/watchlist` and `sync/history` writes. Upstream has no `sync/collection`; neither do we. |
| MDBList | Parity for the viewer-visible surface | Was ratings only. Since 1.0.39 a third tracking account: device authorisation, watchlist and static lists in the Library, resume points, watched marks, watchlist writes and scrobbling — and the ratings now come from the account when no API key is set. Upstream's snapshot-and-journal delta engine is not ported; see below. |
| Simkl | Parity | Five list states, remote resume points, scrobbling, `add-to-list`/`history` writes, the anime identity model since 1.0.22, and playback-session deletion since 1.0.26. Snapshot reconciliation does not apply here; see *Differences assumed*. |
| Next Up from trackers ✻ | Parity | Since 1.0.21 a series whose last episode was finished is offered its next one, with the airing rules, both anchor modes and per-series dismissal. Previously the rail held only half-watched episodes, so finishing one removed the series from Home entirely. Since 1.0.25 the episode list is seeded from Continue Watching rather than waiting on a detail-screen visit, bounded to the front of the rail. Since 1.0.29 sibling ids are reconciled where rows are emitted: two addons keying one show differently produced two rows in the rail, each offering a different next episode. Bridged on the IMDb id, which the metadata carries even when the addon's own id is in another namespace. |
| Debrid providers ✻ | Parity | Validation, cache checks, resolution, file choice, cloud libraries for all three, TorBox device sign-in, the stream name/description template language with its editor (1.0.20), and applying those templates to media-server results (`debrid_format_server_results`, 1.0.86). |
| Stream filtering/ranking | Parity | Resolution, quality, HDR/DV, codec, audio, channels, language, group, limits and the sort matrix are consumed. |
| Stream badges | Parity | Computed badges from parsed attributes, plus — since 1.0.23 — imported rule packs: named regular expressions with their own colours and logos, matched against every field an addon supplied. Upstream's file format, so a pack written for Android TV imports unchanged. Three packs held, one applied. |
| Stream selection UI | Adapted | Same information and grouping; density and geometry follow tvOS. |
| On-TV configuration servers | Parity | `LocalConfigServer` since 1.0.20, serving the debrid formatter, and since 1.0.23 badge rules and plugin repositories. The addon case was already covered by handing off the addon's *own* remote `configure` URL. |
| Direct torrent playback ✻ | **Forced** | Upstream ships TorrServer as `libtorrserver.so` and starts it with `ProcessBuilder`. tvOS allows neither subprocesses nor downloaded executables, so the upstream design cannot be ported at all. A linked-in engine is a different project, not a port. |
| Parallel chunked streaming | Missing, and declined | A 1,352-line range downloader: 2–4 HTTP connections each fetching a different byte range, to get past a per-connection throughput ceiling. Its prefetch window, its two pinned side chunks and its 429 backoff all exist to make the parallelism behave — the feature buys throughput and nothing else. Upstream ships it **off by default** with a speed tester to justify enabling it. Not worth 1,352 lines without a measurement showing a real per-connection ceiling; see P2. |
| Plugin runtime | Parity | Repository/install/settings, HTML/CSS helpers, fetch, `getStreams`, and native CryptoJS compatibility covering WordArray, hashes/HMAC, PBKDF2, AES CBC/ECB/GCM, and DES/TripleDES (1.0.86). |
| Player transport | Parity | In-place sources, episodes, tracks, subtitle appearance/delay, audio delay, speed, seven display modes, stream info, skip cards, post-play, still-watching, external hand-off — and, since 1.0.17, the hidden-controls seek readout. Since 1.0.36 a film's end credits carry a skip card of their own, from IntroDB's film route, and a marked post-credits scene is never skipped past. |
| Player failure recovery | Parity at state-machine level | Decoded-first-frame detection, one bounded retry, AVFoundation→mpv fallback, live-playhead resume. |
| Player audio controls | Parity, less two the platform refuses | Output channels, in-player amplification, persisted amplification, centre-mix level, downmix normalisation (1.0.24), and per-output-device remembered audio delay (`remember_audio_delay_per_device`, 1.0.86). Keep-original-on-downmix and forced optical passthrough cannot exist here as *controls*; see *Forced*. |
| Dolby Vision profile 7 ✻ | **Adapted (in our favour)** | Upstream carries a forked Matroska extractor, a libdovi bridge, an RPU stripper and DV5→DV8.1 conversion — ~13 files — because ExoPlayer cannot play dual-layer DV. libmpv with the vendored `Libdovi`/`Libplacebo` handles it in-engine. Their five DV settings have no counterpart because they have no problem to solve here. **Unverified on hardware.** |
| Subtitles ✻ | Parity | Addon and muxed tracks, auto-language/forced rules, style, delay, SDH stripping, charset detection, CJK fallback, and since 1.0.19 mojibake repair. Ours reverses the double encoding rather than tabulating known sequences, so it also covers the Cyrillic, Greek and Japanese cases upstream's table does not. Since 1.0.40 the timing can be corrected by pointing at a line, and the delay reaches the addon-supplied tracks as well as the muxed ones — it had only ever reached the muxed ones, which are not the tracks most viewers use. |
| External players | Parity | Infuse/VLC/nPlayer/Outplayer hand-off with subtitle forwarding. Skip-segment forwarding is *Forced* since 1.0.48: a tvOS hand-off is a URL with nothing to attach it to. Zidoo monitoring is Android-only. |
| Top Shelf / launcher | Adapted | Publishes Continue Watching with deep links. Android channel fingerprinting is N/A. |
| In-app updater | Parity (notifications) | Shipped in 1.0.24, extended in 1.0.88 with Stable/Beta channels (`update_channel`), automatic launch notification banner (`update_banner_enabled`), per-version ignore (`ignored_release_tag`), SemVer prerelease ordering, and manual update check in About. Stable reads the sideloading feed (`altstore-source.json`); Beta reads GitHub Releases (including prereleases) with fallback to the feed. Notifications only: nothing sideloaded on tvOS can replace itself. |
| Localisation ✻ | Parity (38 languages + RTL) | All 38 languages shipped by NuvioTV Android (1,581 keys each, verified by `Scripts/check-localisation-keys.sh` and `plutil -lint`), in-app language picker sheet, RTL layout mirroring (Arabic & Hebrew) with LTR-pinned timelines/codes/keypads, and script-based text direction helpers (1.0.86). |
| Supporter perks | Missing by decision | Monetisation belongs to the official project. |
| Crash/diagnostic reporting ✻ | **Forced** | Sentry DSN, the auth-diagnostic and playback-report endpoints are build-time secrets, blank in public source. |
| Episode IMDb ratings ✻ | **Forced** | Served by `api/shows/{id}/season-ratings` on two hosts read from `IMDB_RATINGS_API_BASE_URL` and `IMDB_TAPFRAME_API_BASE_URL` — both blank in public source, same as `PREMIUMIZE_CLIENT_ID`. We substitute TMDB episode scores. |

## The four lists

### Implemented — same viewer outcome

First run · profiles and PIN · Nuvio account, QR sign-in, device codes, linked devices ·
navigation · the three home layouts and the hero · search and its history · discover with
pagination · collections and live folder sources · Trakt end to end including list writes ·
stream filtering and the ranking matrix · the player transport and its seven display modes ·
player failure recovery · external player hand-off · Top Shelf · parental guidance ·
AniSkip · addon catalog ordering (true only since 1.0.68: before it, following the addon order
was on by default and the screen's moves did not reach Home).

Two areas where we are ahead, both consequences of the engine: **Dolby Vision profile 7**
needs no workaround stack, and **AV1** decodes through dav1d where the A15 has no hardware
path and AVFoundation refuses.

### Partial — the feature exists, some behaviour is missing

- ~~**Poster options**~~ — the series watched walk shipped in **1.0.25**, Trakt list
  management and the Simkl removal warning in **1.0.30**. This entry is closed.
- **Home**: no inline trailers. Forced, not missing — see below.
- ~~**Next Up**~~ — the episode cache is seeded from Continue Watching since **1.0.25** and
  sibling ids are reconciled since **1.0.29**. This entry is closed. *The table above carried
  `Partial` for it until 1.0.36; that status was stale from the day this line was written.*
- ~~**Player audio**~~ — three of the five shipped in **1.0.24**; the other two moved to
  *Forced*, having no tvOS equivalent to build.
- ~~**External players**~~ — skip-segment forwarding was found *Forced* in **1.0.48**. This entry
  is closed; it read as open here until 1.0.74.
- ~~**Plugins**: CryptoJS legacy DES family.~~ — shipped in **1.0.86**. This entry is closed.
- ~~**Localisation**~~ — closed in **1.0.35**. The viewing surface was translated in 1.0.31;
  Settings, every settings *option value* and first run followed, with an in-app language
  picker. **1,161 keys in each of two tables** against the 231 this audit opened with. What is
  left in English is brand names, format specifiers and the HTML the three on-TV configuration
  pages serve to a phone. *This entry read `Partial` with the pre-1.0.35 numbers until 1.0.39;
  the table row above was stale in the same way.* The remaining gap is **languages, not
  coverage**: two against upstream's thirty-six.

### Missing — nothing implemented

- ~~The **poster options dialog**~~ — shipped in 1.0.18; what is left of it is listed under
  *Partial*.
- The **parallel chunked downloader**.
- ~~The **hidden-controls seek overlay**~~ — shipped in 1.0.17. Horizontal presses now seek
  behind a compact readout instead of revealing the transport over the picture; vertical still
  brings the transport back. See `PlayerSeekOverlayPolicy`.

### Differences assumed or forced

**Assumed — our decision, and we would make it again:**

- **libmpv instead of ExoPlayer.** It costs us their buffer-tuning surface, their decoder
  priority controls and their DV7 stack — and it removes the need for the last of those.
- **Supporter perks omitted.** Monetisation belongs to the official project.
- **tvOS-native focus and geometry** rather than pixel-identical Compose.
- **Back on a top-level screen goes to its top, then leaves the app.** Upstream's root
  `BackHandler` opens the drawer; the Apple TV and Netflix apps instead return to the top of the
  screen and leave on the next press, and that is what Home, Library, Search and Discover do
  (#6): below the first rail or the filter chips, Back returns there; from there, it is
  unhandled and the app leaves. On Home, Back inside a rail first returns to that rail's first
  card, then to the top
  ([HomeView.swift:179](../Sources/Features/Home/HomeView.swift#L179),
  [FocusableCard.swift:419](../Sources/Features/Components/FocusableCard.swift#L419)). Back
  never opens the menu, which is reached by moving left
  ([SidebarScaffold.swift:178](../Sources/Features/Shell/SidebarScaffold.swift#L178)). Pushed
  screens and dialogs keep their own Back. Upstream's drawer step is the one part not taken.
- **Rails remember the card they were left on.** Upstream's `focusRestorer` on the home rows,
  extended to the detail screen's rows: moving up or down lands on the card last focused in that
  rail, or its first card (the episode in progress, for episodes). tvOS on its own picks the
  geometrically nearest card. `defaultFocus(priority: .userInitiated)` is not honoured on entry
  into a `focusSection`, so the rail redirects focus as it arrives
  ([FocusableCard.swift:453](../Sources/Features/Components/FocusableCard.swift#L453)). Requested
  in issue #6. Home's rails share one focus binding, so each rail scopes its cards' focus values
  (`RailFocusKey`): through 1.0.64 a title in both Continue Watching and a catalog gave two cards
  one value, and focus bounced between the rails.
- **`sidebar_collapsed_by_default` is not honoured.** Off, it left the panel open over disabled
  content with nothing focused — every screen, Settings included, out of reach — so the control
  is gone and a value synced from Android is ignored
  ([SidebarScaffold.swift:340](../Sources/Features/Shell/SidebarScaffold.swift#L340)).
- **A hidden sidebar, which upstream does not have.** `sidebar_hidden` drops the icon column so
  content runs full width; a full-height invisible strip at the left edge is what a leftward move
  lands on, and landing there opens the menu
  ([SidebarScaffold.swift:241](../Sources/Features/Shell/SidebarScaffold.swift#L241),
  [LayoutSettingsStore.swift:44](../Sources/Data/LayoutSettingsStore.swift#L44)). Requested in
  issue #5.
- **No cached tracking snapshot.** Upstream holds a Simkl snapshot and applies a receipt to it
  after each write, so the interface reflects a mutation before the next sync. Our Trakt and
  Simkl list screens fetch when they appear, so there is no snapshot to reconcile — the same
  outcome by a shorter route, at the cost of a request the cached design would not make.
- **Storage shape**: JSON files and Keychain where upstream uses DataStore. Of the 154
  upstream keys absent from our tree, roughly half are this or ExoPlayer internals; about 45
  correspond to a control a viewer can actually see.

**Forced — the platform or the source refuses:**

- **Direct torrent**, as established above: no subprocess, no downloaded binary.
- **Inline focused trailers**: no supported YouTube playback path on tvOS.
- **Addon configuration pages**: no web view, hence the QR hand-off.
- **Episode IMDb ratings, Premiumize device auth, crash and playback reports**: build-time
  secrets, blank in public source. Guessing endpoint shapes would create silent data loss.
- **The official discovery service**: same.
- **Keep original audio on downmix**. An ExoPlayer arrangement — its decoder emits a downmix
  while the multichannel track stays selectable — and libmpv has one output chain, not two.
- **Forced optical passthrough**, *as a control*. There is no bitstream API a custom engine can
  drive: `AVAudioContentSource` is an *encoder* settings key (`AVEncoderContentSourceKey`), not a
  playback path. A setting that promises to force passthrough cannot be honoured, so it stays
  out, and the Audio card says passthrough is what the Apple TV's own settings decide.

  **What this entry used to imply is wrong, and it is corrected here.** It read as though a
  bitstream could never reach the receiver from this app. AVPlayer passes EAC3 — including the
  JOC extension Atmos rides on — straight through, and AVPlayer is already our default engine:
  `MPVEngineSupport.requiresMPV` sends only the containers AVFoundation cannot demux to libmpv
  (`mkv`, `avi`, `ts`, `webm` and friends). So an MP4 may well be passing Atmos today, untested,
  while an MKV certainly is not — mpv decodes to PCM, which is where the bitstream is lost.

  The gap is therefore narrower and more specific than "no passthrough": it is **MKV**, which is
  most of what a debrid setup serves. Closing it would mean remuxing the audio to a path AVPlayer
  can play, not replacing the engine. Found by reading a second, independent tvOS port whose whole
  design is FFmpeg-demux plus AVPlayer-playback, precisely to keep the bitstream intact.

  **Closed since.** That remux is what AetherEngine does, and it is now in the tree as a third
  engine beside libmpv — see *Three engines, and why Atmos needed a third* at the end of this
  document. The reading of a receiver's display is still outstanding.

  Two things bound how much this matters. It is unverified — nobody has read a receiver's display.
  And Atmos is a height format: on a 5.1 system with no height channels there is nothing for it to
  add that the decoded 5.1 bed does not already carry, and mpv's PCM output of a lossless TrueHD or
  DTS-HD MA track is bit-identical to what the receiver would decode itself.

## Corrections to the 1.0.15 audit

1. **Rating visibility was withdrawn in error.** `home_imdb_ratings_visibility` and
   `detail_imdb_ratings_visibility` were added upstream on 2026-08-13 (`93ff6eea6`) and ship in
   `0.8.7-beta` — the very tag that audit claimed to measure. It measured `3303cd1` instead.
   **The item is reinstated.**
2. **"No Stremio addon publishes a per-episode score"** — the comment at
   [Models.swift:365](Sources/Domain/Models.swift#L365) is falsified by upstream issue #3129 and
   commit `855593afe`, which reads `meta.videos[].rating`. The comment should go and the field
   should be decoded.
3. **"Resume points cannot be deleted, but no affordance asks to"** — upstream's affordance is
   the poster options dialog, which we lack entirely. The gap is the dialog, not the deletion.
4. **The torrent P0 is not a strategy choice.** Upstream's implementation cannot be ported;
   only a differently-architected one could exist here.
5. **Episode IMDb ratings are confirmed unobtainable**, which retroactively justifies shipping
   TMDB scores instead. Upstream's *second* source — addon metadata — is obtainable, and is now
   the cheapest real win on the list.

## The long press did not work, and had not since it shipped

Recorded at the top of its own section because it is the most expensive thing this audit missed,
and because of *how* it was missed.

`.onLongPressGesture` was attached to the card's `Button`. On tvOS a focused `Button` consumes a
held Select and fires its **primary** action on release, so the gesture never ran: holding Select
on a poster opened the title, on a Continue Watching card opened the title, on an episode played
the episode, and on a profile chose the profile. The poster options dialog shipped in 1.0.18 and
was unreachable for thirteen releases. The episode options overlay shipped in 1.0.29 and was
unreachable for three.

Nothing in the tree could have caught it. `PosterOptionsPolicyTests` has twenty tests and
`EpisodeOptionsPolicyTests` more; every one of them asks what the dialog *offers*, and none of
them presses anything. The audit read the same way — the feature was in the source, its rows were
correct, its strings were translated, so it was marked Parity.

Fixed in 1.0.32 by `SelectHoldGate`, which is the idiom the player already used for the same class
of problem: a `UILongPressGestureRecognizer` filtered on `UIPress.PressType.select`, hung off the
hosting controller's view, outside the focus graph. It deliberately does **not** cancel the press —
that would break Select everywhere else — so the card that answered the hold drops the press that
follows, and only that card.

The lasting change is `PosterOptionsUITests`: three tests that hold a real Select through
`XCUIRemote` and assert the dialog opens, in both places, **and that the press is not also
delivered as an ordinary one**. That third test is the regression. The lesson generalises past this
bug — a gesture is not covered by testing the policy behind it, and this codebase now has two
features that were only ever proven by driving the remote.

## Upstream moved: 0.8.9-beta → 0.8.12-beta

270 commits, three releases (27 August, 29 August, 1 September). Read from a detached worktree at
the tag, per the procedural fix above. The eight new preference keys are the useful index —
upstream adds a key for anything a viewer can see.

| Upstream | Ours |
|---|---|
| `player_stats_hud_enabled` — live buffer, network, bitrate, CPU, memory, thermal | **Ported in 1.0.33.** Sampling rewritten: upstream reads `/proc/self/stat` and a Linux paging counter, neither of which exists here, so CPU and memory come from `task_info` and the paging row is dropped rather than approximated. Thermal is `ProcessInfo.thermalState`, four levels, against upstream's 0–1 headroom float — mapped, not faked. |
| `post_play_recommendations_enabled`, `post_play_movie_threshold_percent` — recommendations at the end of a *film* | **Ported in 1.0.35**, thresholds kept exactly. Two departures: the cards are not drawn behind an autoplaying trailer, because tvOS has no supported YouTube path; and choosing one opens the title rather than starting it, because a recommendation has no chosen stream. |
| `episode_options_overlay_style` — appearance options for the episode overlay | **Ported in 1.0.35**: none, artwork, blur. The still sits *under* the scrim rather than replacing it — some episode stills are nearly white and the dialog has to stay readable. |
| `update_channel` — stable and beta channels | Open. Our updater reads the sideloading feed, which has one channel; this needs a second feed or a flag in the existing one before the setting means anything. |
| `confirm_exit_enabled` — "Full exit on close" | **Forced.** It terminates the process to free memory and requires a double Back to confirm. tvOS neither lets an app kill itself nor wants it to; the system reclaims a suspended app on its own. |
| Custom launcher icon and banner | **Forced.** A tvOS app icon is a build-time asset in the bundle, not something an app rewrites at runtime. |
| Six-character login codes; self-hosted discovery endpoint | **Forced**, same reason as every other backend contract: blank in public source. |
| Simkl for anime id resolution in skip-intro, replacing ARM | **Ported in 1.0.35**, and it was a real defect here too. ARM returns one MAL id per season as a flat array indexed by season number; anime and TVDB numbering disagree on most long shows, so the index lands on the wrong title *and* the wrong episode. Upstream removed ARM; ours keeps it as a fallback, because the Simkl client id is the viewer's here rather than shipped. |
| HLS segment 404 fallback; mpv stuck on last frame | Player robustness, both plausibly ours too. Neither reproduced here yet, so neither is claimed fixed. |
| Player strings read from the app language, not the system one | **Closed in 1.0.35** with the picker itself. `L10n` resolves against a chosen bundle rather than `Bundle.main`, so there is one app language and the player reads it like everything else. |

## Upstream moved again: 0.8.12-beta → 1.0.0

320 commits and seven releases in eighteen days (4–19 September), ending in upstream's first
non-beta tag. Read from a detached worktree at `1.0.0`, per the procedural fix above. Seven new
preference keys, but the keys understate this window: most of its weight is in a feature that
needed none, and in a sync fix that only added bookkeeping keys.

| Upstream | Ours |
|---|---|
| IntroDB **film** segments — `is_movie=true`, end credits and post-credits scene, plus a *Skip to Post-Credits* label | **Ported in 1.0.36**, and it closes a gap we shipped ourselves last release. Films had no marks at all: `loadSkipSegmentsIfNeeded` required an episode number, so it returned early on every film. |
| Post-play film recommendations fired from the credits instead of a percentage | **Ported in 1.0.36.** This replaces what 1.0.35 shipped. Credits run from ninety seconds to eight minutes, so a flat 90% lands deep inside them on a long film and before the last scene on a short one. A marked post-credits scene now holds the card until the scene has *played*. |
| Post-credits detection extended to series outros | **Declined, deliberately.** Their series route cannot return an explicit `post_credits` mark, so on series the change is a five-second-tail heuristic and nothing else — and almost every episode has more than five seconds of black, a studio card or a next-episode preview after its ending. Ported for films, where a tail past the credits does mean something. |
| `progress_upserts` / `progress_deletes` / `watched_upserts` / `watched_deletes` — an offline queue of watch-state mutations | **The matching defect was ours, and worse.** See below. Fixed in 1.0.36; the queue itself is not ported — our sync pushes deletions and reconciles by timestamp rather than replaying a mutation log. |
| `custom_theme_colors` — a three-colour custom theme with a hex dialog and colour picker | **Ported in 1.0.40**, as one accent with the rest derived. The picker is declined, not deferred: the hex goes to a phone through `LocalConfigServer`. |
| `startup_splash_enabled` — a branded splash gated by destination | **Ported in 1.0.40**, off by default. |
| `PlaybackAvailability` — grey out *Play* when no enabled addon or scraper can serve a stream for that id | **Ported in 1.0.39.** Reads `resources`/`idPrefixes` off installed addons, which we already parsed. |
| `mpv_hi10p_gnext_software_fallback_enabled` — force software decoding for 10-bit H.264 | Open, and **unverified**. Their heuristic matches `hi10`/`10bit` against the stream *name*, which is guesswork; VideoToolbox also refuses H.264 High 10, but mpv's `hwdec` fallback may already cover it in-engine. Needs a Hi10p file on the real device before anything is added. |
| Letterbox left transparent so HDR bars stay true black | Open, **unverified**, and hardware-only. Their fix is for an ExoPlayer SurfaceView; ours is an mpv Metal layer, so the question transfers but the answer does not. |
| Stream dedup no longer collapsing two differently-named streams on one URL | **N/A.** We do not dedup streams at all — the dedup in `StreamsView` is for subtitle tracks. Their fix repairs machinery we never built. |
| 4:3 1080p no longer matched down to 720p | **N/A.** We hand tvOS a `CMFormatDescription` with the real dimensions and let `AVDisplayManager` choose; their bug is in their own resolution bucketing. |
| FFmpeg downmix distortion and buffer growth | **N/A.** Their own JNI FFmpeg decoder extension for ExoPlayer. mpv does its own downmix, and normalisation shipped in 1.0.24. |
| A watched tick on episodes in the in-player panel | **Ported in 1.0.36**, adapted: their tick sits on the still and ours has no still, so the leading icon carries three states instead of one. |
| Turning subtitles off by long-pressing the selected track | **N/A.** Their track list has no *Off* row and ours does. |
| RTL layout and text direction, ~25 commits | **N/A** while the app ships English and French. Becomes real the day a RTL table is added. |
| Search suggestions and catalog paging tied to the search run | **Suggestions ported in 1.0.40**, ranked from what the search already returned rather than from a second round of requests. The paging half was already ours. |
| Custom theme previews, recomposition profiling, moov caching, chunk eviction, memory budget | **N/A.** Compose and ExoPlayer internals, and most of the memory work serves the parallel chunked downloader we declined. |

### The defect this window exposed in our tree

Upstream's four new sync keys are bookkeeping for an offline mutation queue. Reading why they
needed it pointed straight at `NuvioSyncService.syncWatchProgress`, which **had no deletion path
at all** — while `syncLibrary`, six lines above it, has one, and carries a comment explaining
exactly the hazard: *"Deletions go first: otherwise the pull would hand back the rows this device
removed and they would be re-adopted before the delete was ever sent."*

Watch progress never got that treatment, and two viewer actions delete a progress row, not one:

- **removing a title from Continue Watching**, and
- **marking a film or an episode unwatched** — our watched state *is* a progress row at full
  duration, so un-marking is `clearProgress`.

For anyone signed into a Nuvio account with sync on, both were reverted by the next sync: the
pull found no local row, called `adoptProgress`, and put it back. Silently, and with no way to
tell it had happened other than watching the title reappear. The account even exposes the RPC —
`sync_delete_watch_progress` — we simply never called it.

It is also a convergence worth recording. The poster-options dialog that performs both actions
was unreachable from 1.0.18 to 1.0.32; the release that finally made it reachable is the release
that started feeding this bug. Twenty policy tests covered the dialog's *decisions* and none of
them pressed anything or synced anything.

Fixed in 1.0.36 by mirroring the library's queue: `pendingProgressDeletions`, pushed before the
pull, with `adoptProgress` refusing a queued key and any fresh write cancelling it. The queue is
stored durably rather than in the purgeable cache the library's queue uses — a purged deletion
queue resurrects exactly the rows it was holding. Flipping the library's own queue needs a
migration read from its current location and is left as its own change.

## Three reports from a viewer, and what they were really about

Filed against our tree on 2026-09-17, all three by the same person within fifteen minutes. None
was a parity gap; all three were ours. Fixed in 1.0.37.

### "Unable to change + and - settings"

> "Pressing the center button does nothing and left/right move around the menus."

`SettingsStepperRow` handed its two step buttons to `SettingsRow` as a trailing accessory, and
`SettingsRow` is a `Button` — **on tvOS the contents of a button's label are not focusable**. So
neither step button could ever take the remote, and Select landed on the row's own `action: {}`.
Every stepper in the app was inert: poster width, height, corner radius, the focus-expansion
delay, and the playback, debrid and tracking values built on the decimal variant. **23 call sites
across five files, shipped inert since the settings screens were written.**

The fix takes the row content out of the button — `SettingsRowContent`, which `SettingsRow` now
wraps and the steppers use bare. `SettingsPriorityListRow` already had the correct shape, which is
what the steppers should have copied.

This is the same lesson as the poster long press in 1.0.32, and it went unlearnt for five
releases: **whether a nested control is reachable is a focus-engine question that exists only at
runtime.** `SettingsWiringTests` checks that every setting is bound to a store. It cannot check
that anything can be pressed. `SettingsStepperUITests` now does, with a real remote.

### "Turning off show labels breaks catalogs"

> "As soon as the setting is turned off I can only see my watchlist, all the catalogs are missing."

Not the labels. `ModernHomeContent.rowsViewportHeight` sizes the rows region from one poster row
and subtracted a 152-point label allowance when labels were off — while the row actually at the
top, Continue Watching, carries its own title and progress line and does not shrink with that
setting. The first row then filled the viewport, the `LazyVStack` below had no room to realise the
next one, and because nothing was realised **there was nothing for focus to move to.** Every
catalog rail existed and none could be reached.

The allowance is now unconditional: it reserves for the tallest row the viewport can contain, not
for the one configuration of the first row. `PosterLabelsUITests` walks Down from the rail in all
four combinations of the two settings that shrink the viewport, and was checked to fail with the
old arithmetic restored.

Worth recording separately: the first version of that test asserted **presence** — it counted
posters and passed while the screen was broken, because the rails were in the tree and simply
unreachable. It also drove the setting with a plain `-layout.poster_labels_enabled 0` launch
argument, which arrives as a string that `PreferenceStore`'s `as? Bool` rejects, so both arms ran
with labels on and the test proved nothing twice over. Hence `SettingsHarness`, which writes real
typed values, and an assertion on reachability rather than on existence.

### "Keeps adding Cinemeta and Open Subtitles"

> "…even after removing them in Nuvio, it also re-enables them if disabled."

Two causes, independently sufficient.

**The addon list lived only in a purgeable cache.** `addons.json` carries the manifests, so it is
a network cache and sits in Caches — correct for a manifest, wrong for everything else in the same
file. When tvOS reclaimed it, `AddonStore.init` found nothing and seeded the two defaults over
whatever the viewer had chosen: installs, removals, renames and disables, all replaced at once.
Split in 1.0.37: `addon-choices.json` is durable and decides *which* addons exist; the cache only
supplies their manifests, and a purge now costs a refresh.

**And `syncAddons` reinstalled what the viewer had just removed.** It pulls the account's list,
installs anything missing locally, then pushes the whole local list — so the pull undid the
removal a moment before the push would have carried it, and the addon was pushed back up. A
removal could not propagate from any device; only an addition could. Same shape as the watch
progress defect in 1.0.36 and the library one before it, now with the same remedy: a queue
consulted by the pull and cleared by the push. No delete RPC is needed — `sync_push_addons`
replaces the account's list, so the push *is* the deletion once the pull stops resurrecting it.

**This is the third deletion-loses-to-pull bug in three releases.** The library had the fix and a
comment explaining the hazard; watch progress and addons were each written without it. The pattern
is now used in all three places in `NuvioSyncService`, and anything added to that file should be
read against it.

## The player, reviewed against the platform and against four more reports

Prompted by a viewer's reports in September 2026 and a review of the engine against Infuse, the
official apps and the platform's own limits. Shipped in 1.0.38.

### Display matching was off by default, and that was a parity bug rather than parity

`frameRateMatchingMode` defaulted to `.off`. On Apple TV the criteria handed to `AVDisplayManager`
are the **only** way the system learns what is about to play — its frame rate *and* its dynamic
range, which `AVDisplayCriteria` carries together in one object. Off meant we told it nothing:
23.976 fps film ran at whatever the panel was already doing, and no HDR mode was ever requested.

Worse, the AVPlayer path passed that same `off` straight into
`appliesPreferredDisplayCriteriaAutomatically`, which AVKit sets to `true` by itself. **The default
actively switched off something Apple gives for free.**

Android's equivalent is off by default too, which is where the value came from. Copying the value
rather than the intent is what made this a defect: the mechanism it gates is not the same one.

Two things were checked in the SDK before changing anything. `preferredDisplayCriteria` is
documented as *"only honored when user settings allow it"*, so sending criteria is safe whatever
the viewer has set — there is no case where this default does harm. And the API exposes **no way
to separate frame rate from dynamic range**: the two switches in Apple TV Settings are applied by
tvOS, not by us, and `isDisplayCriteriaMatchingEnabled` answers only whether matching is allowed
at all. So the plan to split our setting in two was wrong and was dropped; the fix is to stop
suppressing the one we have. Default now `.start` — matching on the way in, leaving the panel
there, which avoids a second mode change and a second black frame on every exit.

### A diagnostic, because the HDR complaint is not otherwise observable

A viewer reported Dolby Vision and HDR looking wrong — *"too dark or too bright"*, varying by
scene, **on both engines**, and still wrong with frame-rate matching enabled. That last detail
rules out the default above as the whole story.

The remaining suspect is ours and is in the mpv options: `tone-mapping=auto` with
`hdr-compute-peak=yes`. If MoltenVK's swapchain does not advertise HDR, libplacebo tone-maps PQ to
SDR — and `hdr-compute-peak` measures each frame's peak to adapt the curve, which is exactly a
brightness that changes with the scene. On an Apple TV pinned to Dolby Vision output the result is
then converted a second time. That is a hypothesis with the right shape, and **it must not be
acted on blind**: the wrong values here degrade the picture as surely as the current ones.

So 1.0.38 ships the measurement instead of a guess. The player's stream information now shows the
source colorimetry against `video-target-params` — what libplacebo is actually presenting — plus
whether tvOS is allowing display matching at all. Equal ranges mean the picture reaches the panel
as authored; different ones mean it is being converted on the way, and the report becomes a fact.

### Subtitles landed on whatever the file listed first

Reported as always selecting Finnish, one row above a French forced track the file itself marked
as default. Two causes:

- `subtitle_preferred_language` defaulted to empty, so **no `slang` list ever reached mpv**;
- and we had overridden `subs-fallback` to `yes`, which widens the fallback to *any* track when
  the language preference finds nothing. mpv's own default, `default`, falls back only to a track
  the file marked as default — which is the French one.

Underneath both: **"Device language" was offered for audio and not for subtitles.** The code to
resolve the placeholder already existed; the choice simply was not in the picker, so the one thing
the viewer wanted could not be selected. Now offered, and the default. An explicit "None" still
works — it stores `""`, which is a value and not an absence.

`subtitle_use_forced_subtitles` also reached the engine for the first time, as
`subs-fallback-forced`. mpv's `yes` is exactly what that setting means: a forced track when the
audio is already in the subtitle language, because a full track would repeat audible dialogue.

One trap worth recording, because it was nearly shipped: `device` is a placeholder, not a language
tag. `SubtitleSelector.autoSelection` was being handed the raw stored value, so the new default
would have matched no track at all — the same symptom, a different cause. It takes the resolved
list now, and a test pins it.

### Two reports that were investigated and not reproduced

Both are recorded rather than quietly dropped.

**"The player controls disappear while you are using them."** Every restart path is already
covered: button actions, focus movement across the transport (`onChange(of: controlFocus)`), and
scrubbing, which calls `wakeControls` precisely so the bar *"does not vanish mid-scrub"*. And our
timeout is **five** seconds against upstream's **three**, so it is already more generous than
parity. No mechanism found; the value is not being changed on a hunch. Needs a reproduction naming
the control and the gesture.

**"Search bar text is not vertically centred."** Measured from a screenshot rather than judged:
cap tops at row 71, baseline at 119, so the optical centre is 95 against a capsule centre of 93.5
— **one and a half pixels** on a 157-pixel field. Not reproduced in the default state. The capture
harness was removed rather than left behind as a test that asserts nothing.

### What the review settled about the engine itself

The platform ceiling applies to everyone and is worth stating once: **the Apple TV has no
bitstream passthrough.** Multichannel leaves as LPCM and Atmos is delivered as Dolby MAT over
LPCM, so TrueHD Atmos and DTS:X cannot reach a receiver intact from any app — Infuse included,
which decodes them to LPCM and says so. The only Atmos path is E-AC-3 with JOC, and AVFoundation
takes the MAT route only when the `dec3` box carries the TS 103 420 type-A extension.

Our gap is therefore narrow and specific: **E-AC-3 JOC inside an MKV**, which routes to mpv and is
decoded to PCM, losing the height objects. The same stream in an MP4 goes to AVPlayer and should
produce Atmos. Closing it means remuxing to fMP4 for AVPlayer rather than replacing the engine —
the architecture Aether's `PrismCore` publishes, which rebuilds the `dec3` box that FFmpeg's own
muxer omits. Not attempted here; recorded as a decision, and moot on a 5.1 system, where Atmos has
no height channels to place.

Against that, two places the engine is ahead of every tvOS alternative: **AV1**, which dav1d
decodes where the A15 has no hardware path and AVFoundation refuses, and **Dolby Vision profile
7**, handled in-engine where ExoPlayer needs a thirteen-file workaround stack. Both remain
unverified on hardware.

## Findings this pass turned up in our own tree

Both are **closed in 1.0.28**, and one of them was half wrong.

**Five settings enums defined and never referenced** — the shape of parity without the substance.
Four are gone: `DecoderPriority` and `LibassRenderType` are ExoPlayer questions (mpv *is* libass,
and hardware decoding is `hwdec`), `DolbyVision7HandlingMode` exists to work around an engine that
cannot play dual-layer DV, and `VodCacheSizeMode` is part of the buffer-tuning surface given up
with ExoPlayer. `FocusedPosterTrailerTarget` stays, commented: it is the only one of the five that
describes something we want and the platform refuses.

**Two preference keys said to diverge from Android's.** Only one did. `hero_catalog_keys` is
correct — upstream carries both `hero_catalog_key` and `hero_catalog_keys`, and the plural is the
live one; the singular is what it migrates from. This finding named the wrong half of that pair.

`remember_last_profile` was a real divergence against upstream's `remember_last_profile_enabled`,
and renaming it turned up something worse underneath: the setting had **two defaults**.
`SettingsStore` defaulted it on and `ProfileStore` — which reads `UserDefaults` directly, because
the settings graph is built per profile and does not exist that early in launch — defaulted it
off. A fresh install showed the switch on and went to "Who's watching?" every launch anyway. Key
and default now live once, in `RememberLastProfile`, which reads the old name too so nobody's
choice is lost.

## Priorities

### P0 — decisions, not code

1. ~~**Direct torrent**: declare debrid a requirement, or scope a linked-in engine as its own
   project~~ — **decided: debrid is required**, stated in the README. Upstream starts TorrServer
   as a subprocess, which tvOS forbids outright, so there was never a port to choose between.
   A linked-in engine would be a separate project and is not planned. This line is closed.
2. **Backend contracts** remain unavailable; keep those controls absent.

### P1 — real gaps, buildable here, ordered by value per line

**This tier is closed.** The last two threads shut in 1.0.29 and 1.0.30. Each entry keeps its
original wording and the release that answered it, because what this tier is worth recording now
is which guesses about effort were right — and several were not.

1. ~~**Poster options dialog**~~ — **shipped in 1.0.18**, extended through **1.0.30**. Reaches
   library and watched state from Home, Discover, Search and Detail at once, and is the only
   route to removing a Continue Watching item.
2. ~~**`videos[].rating` from addon metadata**~~ — **shipped in 1.0.19.**
3. ~~**Mojibake repair for subtitles**~~ — **shipped in 1.0.19**, by inverting the double
   encoding rather than tabulating sequences.
4. ~~**Rating visibility, Continue Watching toggle, addon renaming, library sort**~~ —
   **shipped in 1.0.19.**
5. ~~**Debrid formatter**, with the local HTTP server the editors need~~ — **shipped in
   1.0.20.** Stream badge rules and repository config followed in **1.0.23**, a page each on
   the same server.
6. ~~**Simkl anime identity model**~~ — **shipped in 1.0.22**, and `delete-playback` in
   **1.0.26**: removing a series from Continue Watching left Simkl's playback session standing,
   so the next sync put the row straight back. Snapshot reconciliation stays out by decision —
   our list screens fetch when they appear, so there is no snapshot to reconcile.
7. ~~**Next Up projection and dismissal**~~ — **shipped in 1.0.21**, and the episode cache is
   seeded from Continue Watching since **1.0.25**, bounded to the front of the rail.
   Sibling-id reconciliation followed in **1.0.29**: a series watched under one addon's id and
   listed under another's was two rows to us and one show to the viewer. Bridged on the IMDb
   id, which the metadata carries even when the addon keys the show in its own namespace.

### P2 — larger, or lower value

1. **Parallel chunked downloader.** 1,352 lines upstream, and the earlier note here was wrong
   twice. The non-faststart MP4 path is **not** built on it — `FrameRateUtils.kt` never
   references `ParallelRangeDataSource`, and what that path does is fetch a file's head and tail
   to find the `moov` atom so ExoPlayer can read the frame rate before playback. mpv gives us
   `container-fps` once the file is open, so we never needed it. And mpv's cache cannot close
   this gap: a cache smooths variability, it does not raise a ceiling. If a single connection is
   capped below the bitrate, only more connections help. FFmpeg's HTTP is single-connection with
   no option to change that, so the shape here would be a local proxy mpv streams from.
   Still gated on measuring a real per-connection ceiling on actual hardware.
2. ~~**Localisation.**~~ — **closed in 1.0.35.** Both tables now carry 1,161 keys and the
   build guard fails on any key missing from either, so the coverage cannot quietly rot. What
   is genuinely still open is *more languages*, which is translation work rather than
   engineering: two against upstream's thirty-six.
3. ~~**In-app update banner**~~ — **shipped in 1.0.24**, on the About screen and reading the
   sideloading feed rather than the releases API: it is the artefact that has to be right for
   anyone to install an update at all. It tells and does not install, because a sideloaded app
   on tvOS has no way to replace itself.
4. ~~**Player audio controls**~~ — **shipped in 1.0.24**, and the estimate was wrong: three of
   the five are mpv options, and the other two are ExoPlayer and Android AudioTrack concepts
   with no tvOS equivalent. They moved to *Forced* rather than being built.
5. **Visual snapshot tests.** Current UI tests prove navigation and focus, not appearance.
6. ~~**`library-deletions.json` durability.**~~ — **closed in 1.0.40**, together with the larger
   problem it was a corner of: the library and the resume points themselves were in purgeable
   storage. See *What 1.0.40 closed*.

### Resolved since this document was written

The **hidden-controls seek overlay** was parked because it failed
`testEveryDirectionBringsTheTransportBack`, a test whose comment records a real bug report. The
invariant turned out to be about the *response*, not the transport: what the report asked for is
that a press with the controls down does something visible, and the split keeps that true —
vertical answers with the transport, horizontal with the readout. The test was renamed to
`testEveryDirectionAnswersWhileTheTransportIsDown` and now asserts both halves, plus a second
test that the readout never takes the remote.

## Upstream moved a third time: 1.0.0 → 1.1.0-beta.2

218 commits over six days (19–25 September), 298 files, +21,859 lines. Read from a detached
worktree at the tag, per the procedural fix above — the local snapshot was still checked out at
`0.8.9-beta`, which made a first pass read the window as deletions.

**Three quarters of the volume is N/A here.** Around twenty commits are RTL layout and text
direction, which stays N/A while the app ships English and French. The translations are theirs.
And roughly fifteen are Compose focus restoration on the detail screen — season chips, the
remembered studio logo, a Crossfade remounting — which our SwiftUI focus model does not share.

What is left is short:

| Upstream | Ours |
|---|---|
| **MDBList as a third tracking account** — device authorisation, incremental watched and playback sync, a cached progress projection, scrobbling, watchlist and static lists in the Library, account management on the Tracking page, and ratings through the connected account with the API key as an override. ~35 files, the largest single addition of the window. | **Ported in 1.0.39**, and deliberately not line for line — see below. |
| **Custom poster URL** (RPDB and relatives) — a URL pattern with placeholder tokens plus per-screen toggles | **Ported in 1.0.39.** Never audited before because it did not exist before this window. |
| **`PlaybackAvailability`** — grey out *Play* when nothing installed can serve a stream | **Ported in 1.0.39.** Was already the top of our own open list against 1.0.0. |
| **Simkl as a third *More like this* source** | **Ported in 1.0.39.** The client was already here; it is a branch in `loadRelated`. |
| *"Prefer in-progress resume over furthest next-to-watch"* | **The same defect was ours.** Ported in 1.0.39 as `NextUpAnchor` — see below. |
| A disk **VOD cache** in the player, plus buffer retuning and three migration flags | Open, and probably moot: mpv has `cache-on-disk` and `demuxer-max-bytes`. The question transfers, the mechanism is already here. Worth a read before anything is built. |
| Grouping streams by plugin repository | **Already shipped** as `group_plugin_streams_by_repository`; listed as open here by mistake and struck after checking. |
| Custom theme previews, recomposition profiling, moov caching, chunk eviction | **N/A.** Compose and ExoPlayer internals. |

### The resume anchor, which was our defect too

`next_up_from_furthest_episode` anchors the *Play* button on the deepest episode the viewer has
touched. That is the right answer for the case the preference exists for — a rewatch of an early
episode should not drag a series backwards — and the wrong one the moment that episode is
finished:

> Watch S05E01 to the end, then start S02E03 and stop halfway. The furthest anchor is still
> S05E01, it is watched, so *Play* offers S05E02 — and the episode actually in progress cannot be
> reached from the button at all.

Fixed by letting an in-progress episode outrank the positional anchor when it is at least as
recent. Both halves matter: recency alone would break the rewatch case the preference was written
for, and position alone is the bug. `NextUpAnchor`, nine tests.

### What was left out of MDBList, and why

Upstream holds a durable snapshot of watched rows, resume points and list contents, and keeps it
current by polling `/sync/last_activities` for a watermark, replaying `/sync/journal` deltas
against it, and falling back to a full resync when the journal answers 409. That is most of the
thirty-five files.

**It serves their cached-snapshot design, and we do not have one.** Our Trakt and Simkl screens
fetch when they appear — the decision already recorded under *Differences assumed* — so there is
no snapshot for a journal to be applied to, and the delta engine would be bookkeeping for a cache
we do not keep. Everything a viewer can see is ported: the account, the lists, the resume points,
the watched marks, the writes and the scrobble.

One distribution difference, not a capability one. Upstream reads its client id from
`BuildConfig.MDBLIST_CLIENT_ID`, blank in public source — and their own `local.example.properties`
calls it a *public* client id. So the viewer registers one at mdblist.com and pastes it next to the
Trakt and Simkl ids, which is the same arrangement as Premiumize and Trakt itself.

Two things this window's MDBList work settled that are worth recording:

- **A pasted API key beats a connected account for ratings.** It reads backwards until you take
  the viewer's side: both work, and the key is the one they went and fetched on purpose. Silently
  preferring the account would make the field they filled in do nothing. Before this, connecting an
  account did not help the ratings row at all.
- **Removing a title from MDBList warns about nothing.** `…/items/remove` is a list operation; the
  watched history is `/sync/history/remove`, a different endpoint this call does not reach. Same
  answer as Trakt, the opposite of Simkl — checked against our own writes rather than assumed from
  the fact that it is a tracker.

### The custom poster URL, and the one thing that makes it a type

The feature is artwork from a rating-overlay service in place of the addon's own, and the whole of
it is substituting ids into a URL. What makes it more than `String.replacing` is that **a pattern
this title cannot satisfy has to produce nothing**: a title with no TMDB id must keep the addon's
poster rather than request `…/movie-.jpg`, 404, and draw a placeholder where a poster used to be.
Hence required `{tmdb_id}`, optional `{tmdb_id?}`, and `{imdb_id|tmdb_id}` for a service declaring
which namespaces it accepts.

Typed on a phone through `LocalConfigServer` — its fourth page, and the clearest case for that
hand-off yet, since the remote's keyboard has no `{`. The page shows the pattern resolved against
two real titles, one of which deliberately fails, because on the television an unresolvable
pattern is indistinguishable from one being ignored.

Two adaptations. It is applied **in the card** rather than where lists are produced, so a change
takes effect at once; that is free in the common case because the resolver returns on an empty
pattern before looking at anything. And `RemoteImage` gained a fallback URL, standing in for
upstream's Coil interceptor: these services answer for a subset of titles, and without it a
configured pattern means placeholder cards wherever they do not.

Discover and *See All* follow Home's key. Upstream has none for them, but they draw the same
catalog rows, and a viewer seeing rated posters on one and not the other would read that as a bug.

### Greying out *Play*, and the trap in it

`PlaybackAvailability` reads the gate a stream request already passes — `Addon.handles` — ahead of
time, plus the scrapers, which answer for a type rather than an id. Two properties carry more
weight than the rule. `isLoaded` exists so an empty read is never mistaken for a negative one: our
`AddonStore` always produces a list, two defaults at worst, so an empty state arrives as records
whose manifest cache was purged. And **the hero button is disabled while the episode cards are
not** — a disabled card row would be unfocusable, which is exactly how 1.0.37 lost every catalog.
The cards gate the action instead, and the banner above them says why.

`Video` gained `hasEmbeddedStreams` along the way: some addons never implement `/stream` and hang
the links off the meta entry. Judged by manifests alone those titles are unplayable, and they play.

## What 1.0.40 closed, and one of it was ours alone

Three things, and the first was not on any upstream list.

### The library lived in storage tvOS may empty

`library.json` and `watch-progress.json` are written to Caches, which the system is documented as
free to reclaim under pressure. For a viewer signed into a Nuvio account that is survivable — the
next sync brings the rows back. **For a viewer who never connected one, a reclaim took their entire
library and there was nothing to rebuild it from.**

This is the defect the addon list had until 1.0.37, and it takes the same shape of fix: separate
what the viewer *made* from what can be fetched again, and put only the first somewhere durable.
`AddonChoice` was the precedent; `LibraryEntryRef` is the same idea for saved titles.

The constraint that made it look unfixable is real: tvOS leaves one durable place, `UserDefaults`,
read wholesale on access and therefore budgeted. A whole `MetaPreview` per title would not fit. Four
fields do — and the artwork, which is the large part, is exactly the part that can be fetched again.

Resume points get the same treatment and watched marks deliberately do not: the marks are the bulk
of that store, they would not fit, and losing one costs a tick on an episode rather than a place in
a film.

One trap worth recording. `JSONFileStore` **refuses an over-budget write and logs rather than
throws**, so a store that quietly outgrows its budget simply stops persisting — worse than the
purgeable location it was moved out of. Nothing reaches a durable store un-bounded:
`DurableLibraryBudget` trims oldest-first, by binary search rather than one at a time, because this
runs on the main actor on every library write.

And the deferred note from 1.0.36 is now paid rather than repeated: `library-deletions.json` is
durable, with the migration read out of its old purgeable home that the deferral was waiting for.

### The subtitle delay never reached the subtitles most people use

mpv's `sub-delay` moves the tracks *mpv* renders — the muxed ones. Addon subtitles are parsed and
drawn by this process, on both engines, and the delay had never been applied to them at all. The
control was reachable, looked like it worked, and did nothing for the majority of files.

With that fixed, the sync-by-line dialog becomes worth having — our oldest P2, and upstream
corrected their own on 27 September, which gave a reference. The rule is one subtraction; the part
that needs care is *which* lines to offer. They come from the **cue clock** — playback minus the
delay already applied — or the list walks away from the viewer by exactly the amount they are
trying to correct. That is what upstream's fix was.

### The small tier

- **Custom theme**, from one accent rather than three. The palette is a port; the on-screen colour
  picker is declined — choosing a hue with a D-pad is why such controls go untouched. The hex goes
  to a phone, and the other colours are derived, which is the relationship the seven presets
  already have.
- **Search suggestions** are title completions now, not just the viewer's own history. Ranked
  exact → prefix → substring → words-out-of-order, ties keeping the addon's relevance order —
  upstream records sorting those alphabetically putting five titles ahead of *Jurassic Park* for
  "juras". Ours ranks what the search already returned rather than issuing a second round of
  requests per keystroke.
- **Startup splash**, off by default: a sideloaded app is opened by someone who knows what they
  installed. Gated so it never covers a deep link or first run, and so Home's own loader does not
  run behind it.
- **Grouping streams by plugin repository** was on the plan and is struck from it: it already
  shipped, as `group_plugin_streams_by_repository`. Recorded because a re-implementation would
  have been the expensive kind of mistake.

## Upstream moved a fourth time: 1.1.0-beta.2 → 1.1.0-beta.5

280 commits over twelve days (25 September – 7 October), 339 files, +35,311 lines. Three tags in
the window. Read from a detached worktree at `1.1.0-beta.5`.

The largest window yet, and most of its weight is in two places that do not transfer. A
**settings reorganisation** splits their Layout and Playback screens into focused sections with
shared value rows and pickers — Compose structure for screens ours already splits differently.
And **i18n**: Bengali, Hebrew, Croatian, Polish, Turkish, with the RTL plumbing those need.

| Upstream | Ours |
|---|---|
| **Automatic subtitle sync** — superseded: **declined**, and the doubt is resolved by their own code — see the beta.7 entry below, which is the live verdict. `AutomaticSubtitleSync`, `AutoSyncTimelineRetime`, `EmbeddedSubtitleTimelineLoader` and eleven more files, ~7,800 lines. Aligns an addon subtitle against the *embedded* track's timeline and retimes it. | Open, and the largest single item they have ever shipped in one window. Adjacent to what 1.0.40 built — our sync-by-line is the manual form of the same correction. Needs the muxed track's cue timings, which mpv does not hand out as text; that question has to be answered before any of it can be scoped. |
| **`preload_next_episode_sources`** — fetch the next episode's streams before the card appears | **Ported in 1.0.45**, and it needed a cache first: `StremioClient` had none, so pressing the next-episode card re-asked every addon from nothing. |
| **libmpv failure causes on the error screen** | **Ported in 1.0.45** as `MPVPlaybackFailure`. Ours showed `mpv_error_string` verbatim. |
| **MDBList follow-ups** — external lists in the library, choosing which lists appear, sorting by release date, ratings on the hero and Continue Watching with a sortable provider order | Open, **less one part**: the ratings strip is on the detail hero (`MetaDetailsView.swift:222`, `RatingsStrip` in `FocusableCard.swift:373`). The external/dynamic/liked lists, the visibility picker, release-date sorting and the provider order are not here — see the beta.8 entry, which measures what that lot actually costs. |
| `random_episode_enabled`, stable shuffle targets in Continue Watching | **Already true here**, and this line had gone stale. The setting is `SettingsView.swift:666`, read as `settings.layout.randomEpisodeEnabled` at `MetaDetailsView.swift:344,415`; `EpisodeShuffleStore.swift:8` names upstream's stable-targets fix as the reason it exists. Shipped as our own work, which is why no parity pass closed the line. |
| `always_show_landscape_clearlogo`, global landscape poster mode | **Already true here**, and this line had gone stale. `CardMetrics.swift:21-23` carries the key by name and `CardMetrics.swift:51-53` the poster override; the two controls are `SettingsView.swift:656-660`; drawn at `ContentCards.swift:41-45`. |
| Press-and-hold on the audio-delay buttons | **Already true here**, and this line had gone stale. `PlayerRailStepper` takes `(Int) -> Void` — "the multiplier the hold ramp supplies" (`PlayerRailOverlay.swift:163`) — fed by the `UILongPressGestureRecognizer` at `PlayerChrome.swift:1860`. |
| **`transparent_letterbox`** — a device-local toggle for true black HDR bars | **Declined, and the doubt is resolved.** This was our open "unverified" line since 1.0.0. Upstream's own implementation excludes the mpv engine (`internalPlayerEngine != MVP_PLAYER`): it works by letting an ExoPlayer SurfaceView punch through the window background. Ours is an mpv Metal layer over a window tvOS paints itself, so there is nothing to punch through to. |
| **Torrent engine replacing TorrServer** | **N/A**, and the replacement changes nothing: the blocker was never which engine, it is that tvOS allows neither a subprocess nor downloaded executable code. |
| More work on the parallel chunked downloader | **Still declined.** Unchanged reasoning; still gated on measuring a per-connection ceiling on hardware. |
| Background trailer playback, `trailer_pause_on_scroll` | **N/A.** No supported YouTube playback path on tvOS. |
| `tunneled_surface_fill`, Fit/Fill only while tunneled | **N/A.** Android tunneled playback. |
| Settings reorganisation, shared section components, rail grouping | **N/A.** Compose structure. Ours is already split by screen. |
| Bengali, Hebrew, Croatian, Polish, Turkish; RTL text direction | **N/A** while the app ships English and French. |

### The stream cache the preload needed

Upstream warms a `StreamSearchSessionCache` before the next-episode card appears. We had no such
cache, so the port is the cache plus the warming — and the cache is the half that pays for itself
everywhere, not only on the next episode.

Two decisions in it. It holds **the addon's list, never a resolved debrid URL**: those expire, and
a stale one plays nothing. And **a refresh bypasses it**, because someone who asked for the list
again is asking for *this* list again; answering from memory is the one response that cannot be
what they meant.

The prefetch fires two minutes before the end rather than when the card appears. By the time the
card is on screen the viewer is already pressing it, and a prefetch that finishes after the press
has bought nothing.

### Saying what went wrong

`mpv_error_string` reached the screen verbatim, so a viewer read "unrecognized file format" on
their television — accurate, untranslated, and silent on the only question they have: try another
source, try the other engine, or stop. There are a dozen mpv error codes and three things anyone
can do about them, so three is what the message now distinguishes. The raw text stays underneath:
it is the only thing worth having when someone reports the failure.

## Upstream moved a fifth time: 1.1.0-beta.5 → 1.1.0-beta.7

234 commits over nine days (7–16 October), 300 files, two tags. Read over the network with
`gh api .../compare` and `.../contents?ref=<tag>` rather than from the local snapshot, which still
sits at `0.8.9-beta`. That procedure is now a skill —
[.claude/skills/upstream-parity/SKILL.md](../.claude/skills/upstream-parity/SKILL.md) — rather than
prose to be re-derived each pass.

Most of the volume is three new features. The interesting part is underneath them: **two of
upstream's small fixes were converging on the subtitle work shipped three days earlier**, and
chasing them turned up two defects of ours that no changelog named.

| Upstream | Ours |
|---|---|
| **Keep subtitles above the controls and bottom overlays**, **keep the offset previewable** — a new `SubtitleLiftRules.kt` | **Ported in 1.0.47**, and it found that 1.0.46's lift had never reached mpv — see below. The clearance set is ours: measured against our own layout, only the seek readout shares a subtitle's band. |
| **Prefetch lead time** — fire on the card's own threshold a lead early, or within the lead of the end | **Ported in 1.0.47.** Ours used a flat two minutes, so a viewer who set the card to five or ten minutes out watched it sit there with nothing warming behind it. |
| **Filename matching for binge-group selection** (`FilenameEpisodeMatcher`) | **Ported in 1.0.47** as `NextEpisodeSourceMatch`. Ours matched `bingeGroup` alone, which most addons serving debrid results never publish, so the next episode could change release mid-season. |
| **A switched stream must not inherit the launch filename** (`streamFilenameFromUrl`) | **Ported in 1.0.47.** Ours never inherited, but showed *nothing* when the addon sent no hint. The name now comes off the resolved URL — which is also what makes the match above reachable for debrid sources. |
| **Full episode descriptions**, **season tab repair**, **long press for episode options** in the in-player panel | **Ported in 1.0.47**: `FocusScrollingText` at fixed height, season on focus with upstream's 150 ms debounce, options on a held Select. The panel now also seeds the episode cache from metadata it already loaded, so the dialog's season-watched and previous-episodes rows are correct from the player for the first time. |
| **Map OpenSubtitles' non-standard Spanish codes** (`spn`, `esp`) | **Adapted in 1.0.47, and our version of the bug was far worse** — see below. |
| **Automatic subtitle sync on libmpv** | **Still declined, doubt now resolved by their own code.** *"mpv exposes no embedded subtitle timing while it plays, so only the container's own subtitle index can serve as the reference."* They demux the container themselves. The cost here is our own subtitle-index demuxer over range requests — not an mpv property we had missed. |
| **Watch parties** (~2,500 lines) | **Ported**, across 1.0.48–1.0.50 — `Sources/Data/Party/` and `Sources/Features/Party/`, with its settings screen at `WatchPartySettingsContent.swift`. This line said "open" for three releases while two sections *below it in this file* described shipping it; see § *1.0.50: the feature was ported and did not interoperate*. The original triage, kept because it was right:  they run on upstream's own Supabase through `watch_party_*` RPCs, and `NuvioBackend` already speaks to it for account sync. What is new is the transport — Phoenix broadcast and presence over a Realtime WebSocket, with no SDK our side. Scoped as its own release. |
| **Media servers — Jellyfin and Emby** (~2,700 lines) | Open. A second source type beside the Stremio addons; nothing on tvOS blocks it. |
| **Ambient mode** | Open with a doubt: tvOS gives the screen to the system screensaver on the viewer's own delay, so an in-app slideshow competes with Aerial. |
| **AFR: sort sampled timestamps, prefer a clean refresh multiple over 3:2 pulldown, drop a stale preflight** | **N/A, all three.** They exist because Android measures the frame rate from a downloaded file head and picks a `Display.Mode`. We hand `AVDisplayCriteria` to `AVDisplayManager` and tvOS picks: no timestamps sampled, no way to express "72 Hz over 60 Hz", no async preflight to go stale. See [DisplayModeMatcher.swift](../Sources/Features/Player/DisplayModeMatcher.swift). |
| **Refresh libmpv tracks only on change** (`MpvTrackRefreshGate`) | **Already true here** — ours is driven by an observed `track-list` property, not a progress tick. Recorded so the next pass does not build the gate. |
| **Stop the audio fallback rebuilding the player forever** | **Cannot occur** — `PlayerRecoveryPolicy.automaticAttemptLimit` is 1. |
| **Keep Continue Watching when a progress request fails** | **Already true** — the rail is local-first. Checking it found `RemoteProgressService.adoptedVideoIds`, assigned every refresh and read by nothing; removed. |
| **Rating visibility on Continue Watching** | **N/A until the MDBList follow-up lands** — our CW card draws no rating to gate. |
| **Drop whole-series history marks**; **stall at the watched threshold** | Not reproduced, not claimed fixed. Recorded rather than dropped. |
| HTTP/2 removal, TCPNODELAY, receive window, trailer buffers, hardware-decoder fallback, chunk buffer lifetime | **N/A.** OkHttp and ExoPlayer internals. |
| Background trailers, in-app YouTube extractor | **N/A.** No supported YouTube path on tvOS. |
| Modern-home recomposition, `LightweightCard`, layout invalidation | **N/A.** Compose internals. |
| Hungarian, Greek, Italian, Vietnamese, Hebrew | **N/A.** Our strings are our own; the gap is *languages*, two against thirty-six. |
| Highlighting episodes rated 9.7+ in one hard-coded blue | Not ported — we have seven accents plus a custom one for it to clash with. |

### 1.0.46's subtitle lift never reached mpv

The transport clearance shipped three days before this pass and, on the engine most viewers run, did
nothing. `MPVMetalViewController.applySubtitleStyle` guarded on `appliedSubtitleStyle != style` —
and when only the chrome moves the style is unchanged, so every such call returned early. The
stored *offset* is part of the style and therefore worked, which is exactly why it went unnoticed:
half the feature behaved.

Fixed by caching the obstruction set beside the style. The general lesson is small: a dedup key has
to cover every input that reaches the far side, and this one was written when there was only one.

Measuring the clearances also shrank the port. Upstream lifts for four overlays because their cards
sit in a scaffold that reserves room for the control row; ours float over the picture and were
given clearance directly — the skip card at 116 dp and the post-play card at 110 dp are already
above a resting subtitle at 17 dp. Only the seek readout shares the band. Copying four constants
would have shipped three that do nothing.

### A preferred subtitle language matched no three-letter track

`SubtitleSelector` compared **raw strings with `hasPrefix`**, so a viewer who chose Spanish and a
track tagged `spa` — what OpenSubtitles, the addon we install by default, serves — produced **no
match at all**. Not a lower rank: nothing, so the preference found no track and selection fell
through to whatever the file listed first. Same for `fr` against `fre`/`fra`, `de` against
`ger`/`deu`, `nl` against `dut`/`nld`, `zh` against `chi`/`zho`.

The aggravating detail: `MediaLanguage.normalise` was written for exactly this comparison, alias
table included, and this path never called it. `displayLanguage` had the same hole from the other
side, printing `SPA` where Foundation could not resolve the code — which also split one language
into two groups in the picker.

This is 1.0.38's `slang` defect in a second place. Both sides now go through the normaliser, with
the region subtag kept for ranking and dropped for matching — the old `hasPrefix` happened to get
`pt` → `pt-BR` right in one direction, and trading a silent miss on `spa` for one on `pt-BR` would
have been no improvement.

### The hold gesture reached nothing inside the player

`SelectHoldGate` hangs its recognizer off the hosting controller's view, and the player is a
`fullScreenCover` — a *presented* controller, so the root's view stops receiving presses while
playback is up. The gesture that works on every poster in the app reached nothing at all inside the
player. A second gate inside the cover fixes it: one reporter, two recognizers, one live at a time.

Third instance of the same lesson in six releases: **whether a control or a gesture is reachable is
a runtime fact about the focus and responder graph, and no policy test can see it.** The transport's
buttons also gained identifiers, which retired an existing test's reliance on `buttons["chevron.right"]`
— the SF Symbol's own identifier leaking through an unnamed button.

## What 1.0.48 and 1.0.49 closed in that window

The beta.7 window was triaged above; what it left open was shipped across two releases, and the
second one exists because the first was wrong in a way no test here could see.

### The small tier

- **Random episodes** (1.0.48). Upstream's shuffle, with the two details that separate it from a
  die roll: every episode is offered once before any repeats, and when the cycle restarts the one
  just shown is excluded. A part-watched episode always wins — that is a commitment the viewer
  made, not something a draw should overwrite.
- **Clearlogos on landscape cards** (1.0.48).
- **Steppers that repeat on a held Select** (1.0.48), with the *step* growing rather than the
  interval shrinking: a cadence fast enough to cross the range can no longer stop on a value.
- **Skip-segment forwarding to external players — forced, not missing** (1.0.48). Upstream passes
  the interval as an Android Intent extra, with their own comment noting one player reads it and
  the rest ignore it. A tvOS hand-off is a URL whose parameters the receiving app fixes; there is
  no channel to attach anything to. The audit line is closed with the evidence rather than left
  on the list.

### Watch parties: ported, then actually connected

Shipped in 1.0.48 — `NuvioRealtime` speaking Phoenix over `URLSessionWebSocketTask`, `PartySync`
ported exactly, the store, the player integration and both screens — with one caveat stated in
the release notes: **no two devices had ever been in a party.** They have now, and four of the
five things that came back were real.

**The socket had never opened, and could not have.** `api.nuvio.tv` answers `410 Gone` to any
realtime request that does not carry `nuvio_realtime=1` — at the edge, before Kong, before the
WebSocket, with no error a client can read. Measured directly: without the flag, 410; with it,
`101 Switching Protocols`, and Phoenix replies on the first frame. Upstream carries the same
parameter in `core/network/RealtimeUrl.kt`, where it reads like a cosmetic detail on a URL
builder. **It is the whole feature.** Everything else — the framing, the ref matching, the
heartbeat, the twenty-four sync tests — was correct and never ran; the join timed out, nothing
retried, and the screen said "Reconnecting…" over a perfectly correct roster.

Two things follow from that and are now fixed with it: the channel reconnects on a backoff
instead of staying shut for the life of the party, and a channel that will not open says so
rather than only logging it. A party that looks joined and never moves is the worst state this
feature can be in silently.

**A joined member had nowhere to go**, independently of the socket. `sharedStream` was read only
by the player — a screen they were not on — so a party could be joined, correct, and never start.
Upstream's member path is "Watch with the party" into the *source list*, fired automatically a
moment after joining, with the host's link at the top and the release the host is on marked in
the list. That is the model, and our copy had implied the other one: **everyone plays from their
own sources and stays in step**; the host's debrid link is an option, not the mechanism.

**Menu did nothing on the Watch party screen.** `onExitCommand` consumes the press whether or not
its closure does anything, and the pushed screen passed none — so there was no way out of it at
all. `InPlayerPanel` carries the same modifier with the same note, learned the same way; this is
the second time.

**The player's control was behind a standstill**: gated on an availability that only the panel
*behind that control* ever refreshed, so a cold launch never offered it. Fourth instance of the
recurring lesson, in a new costume — reachability is a runtime fact, and here the runtime fact
was an ordering one.

**And it was in the wrong place**: a row under *Content & discovery*, where nobody would look.
Upstream gives it its own settings section after Profiles, gated on availability. So do we now.
It keeps its English name in French: it is the word people in a party read off each other's
screens.

## 1.0.50: the feature was ported and did not interoperate

Three more reports once the socket was open, and this time the answer was to read upstream's
party subsystem end to end rather than chase them one at a time —
`PartyRepository.kt` (730 lines), `PartyChannel.kt`, `PartySync.kt`, `PartyClock.kt` and
`PlayerRuntimeControllerParty.kt` (450). The finding is worth more than the fixes.

**The arithmetic was exact and the bytes were wrong.** `PartySync` was a faithful port with
twenty-four passing tests; the Phoenix framing was correct; and three broadcast payloads carried
a different shape from the official app's. Every one of those mismatches fails *silently*,
because a decode that fails simply drops the message:

| event | the contract | ours | what it looked like |
|---|---|---|---|
| `stream` | `{member_id, stream}` | a bare `PartyStream` | the host's link never arrived; the client fell back to its own source list, which is indistinguishable from the feature not existing |
| `media` | `{media, playback}` | a bare `PartyMedia` | a change of title never landed |
| `status` | a **broadcast** carrying presence | not implemented | every member frozen at whatever they were doing when they connected — the roster reading *Offline* |

`status` is the instructive one. Phoenix presence is tracked **once per connection**, and
upstream's `onPresence` deliberately ignores a join for a key it already holds; live state travels
on a debounced `status` broadcast instead. Reading presence as the status channel is a reasonable
guess from the protocol and wrong about the application — and it also emptied the coordinator's
"who is still buffering", which is how a party waits for a slow member.

**The player published on one occasion out of five.** Only a pause transition broadcast anything,
so *nobody ever published a position*: `playback` stayed nil on every device, `state_request` was
answered with nothing, and the correction loop had nothing to correct against. The party agreed on
the title and nothing else. Upstream's loop is a 250 Hz-ish tick — 250 ms — which turns out to be
exactly the rate `MPVEngine` already publishes `time-pos` at, so the port needed no timer of its
own. The pieces that look like detail are each a specific misbehaviour prevented: a 1.2 s delay
before acting on a pause disagreement (engines report transitions a few frames late), a 2.5 s
settle after a seek, a 500 ms correction interval, and a **measured seek lead** — a seek lands
late on this hardware, and without measuring the error every correction undershoots by the same
amount forever.

**The clock was late by a whole round trip.** `serverTimeMs - Date()`, uncompensated, is 100–300 ms
out on a domestic connection — above the 250 ms nudge threshold, so every device in the party sat
permanently rate-nudging against an error that was not there. `PartyClock` keeps the best of four
samples, adds half the round trip back, and anchors against a monotonic instant rather than a wall
clock tvOS steps when it reaches NTP.

**Host-only was a wall rather than a choice.** Upstream never blocks a guest's pause: they fall
behind deliberately, are told so over the picture, and are offered *Catch up*. Every line of that
arithmetic — `ownSeek`, `shouldRejoin`, `reportedGapMs` — was already in our `PartySync`, ported
in 1.0.48 and called by nothing. The receiving-side gate is ported too: with *host only* on, a
non-host's state is ignored by everyone, so the restriction holds even against a client that has
not learned of it yet.

Also from the same reading: sharing is the host's switch and off by default, as upstream has it;
playback persists on a 1.5 s debounce rather than an RPC per publish; the coordinator loop that
holds the room for a buffering member is ported with its three-second grace and fifteen-second
limit; and a device the backend no longer lists rejoins instead of sitting in a party it is not in.

**The panel could not be navigated or left**, and that one was not about parties at all: it passed
`handlesExit: false` — correct for the panels `MPVPlayerView` owns, wrong for one rendered in
`PlayerView` — and was missing from `hasFocusableOverlay`, so the player never yielded the remote.

The lesson is the `nuvio_realtime=1` lesson from the other direction, and it is now written at the
top of the parity skill: **a feature that talks to somebody else's client is ported when the bytes
match, not when the logic does.** Both failures were invisible to every test we had, because every
test we had was a conversation with ourselves.

## 1.0.51: a ported loop can still be starved

The 1.0.50 port was faithful and then **starved**. Upstream's `runPartySync` is a 250 ms timer;
ours was driven by `MPVEngine`'s position observer, which publishes at the same 4 Hz and looked
like the same thing. It is not: the observer goes silent the moment playback pauses, which is
precisely when the loop has something to say. The result was a party in which the other device
could pause you and you could not pause it — the inbound direction arrives as a push, the
outbound had no trigger at all. **A tick rate is not a tick source.**

Three more from the same session, each a reminder that this feature's bugs live where no policy
test can see them: a control whose title flipped to the action while its highlight showed the
state, so it read as inverted; panel rows behind `if`s re-identifying everything below them when
a status broadcast arrived, which moves focus out from under the remote; and a focus claim that
is written once and lost to whatever claims focus in the next frame — the race
`MPVPlayerView.retargetFocus` has documented since 1.0.32, now retried in `InPlayerPanelRow` as
well.

So the window also added `PartyHarness`, beside the player and library harnesses and for the same
reason. A watch party needs an account, a live backend and a second device, so every observation
of these screens had been made by hand on a television by the person reporting them — which is
how three runtime defects reached a release with 806 green tests behind them.

## Verification

- Unit suite at 1.0.51: **812 tests, 0 failures**. UI suite: **23 tests, 0 failures**.
- Test density is ahead of upstream per line — 703 tests over ~49k lines against 983 over 201k —
  so the 1.0.12 plan's "tests too thin" framing was wrong on volume. It was right about
  *placement*: the network clients still carry the least of it, though every release since
  1.0.22 has added a testable policy type in front of one.
- Four build guards now fail on structural drift rather than leaving it to review: a declared
  setting with no reader, a localisation key missing from either table, a release whose version
  never reached the sideloading feed, and `L10n.format`'s `String`-only signature, which turns a
  mismatched specifier into a compile error.
- The recurring upstream pass is now a skill rather than prose to be re-derived:
  [.claude/skills/upstream-parity/SKILL.md](../.claude/skills/upstream-parity/SKILL.md). It carries
  the reading procedure, the four verdicts, and the trap that made one pass read a window
  backwards twice.

Not verified: a physical Apple TV, live Trakt/Simkl/debrid/Nuvio accounts, every third-party
addon, or a side-by-side against a running 0.8.9 installation. In particular **the Dolby Vision
and AV1 advantages claimed above are architectural, not measured.** They remain the largest
untested assertion in this document.

## Three engines, and why Atmos needed a third

The MKV-Atmos gap recorded under *Differences assumed or forced* is closed, by the route that entry
named: remux the audio to a path AVPlayer can play rather than replace the engine.
[AetherEngine](https://github.com/superuser404notfound/AetherEngine) demuxes with FFmpeg, stream-copies
the elementary streams into fMP4 and serves that to AVPlayer over a loopback origin. An E-AC-3 JOC
track therefore reaches HDMI as a bitstream, from a Matroska source, which neither of our previous
two engines could do: libmpv cannot passthrough on tvOS at all (no Apple audio output takes a
compressed stream), and AVFoundation alone has no Matroska demuxer.

It is linked through `Packages/PlayerEngineKit`, a local wrapper package whose product is a
**dynamic** framework. That is load-bearing rather than tidy: our `Vendor/Libav*.xcframework` are
static archives linked into the app binary, so mpv's `_avcodec_*` are definitions *inside* it, and an
AetherEngine linked into the same target would bind to those and run against a different FFmpeg's
struct layouts — their AE#396, reported as an audio defect and reproduced on five fixtures before
anyone read the link. Verified on a real build: the wrapper resolves `_avcodec_open2`
`(from AetherLibavcodec)` while the app binary keeps its own definition. The wrapper also carries the
package traits (`TrueHDObjectAudio`, `DTSXObjectAudio`), which XcodeGen cannot express.

### What each engine is for now

| | Aether | MPV | AVFoundation |
| --- | --- | --- | --- |
| Containers | FFmpeg demux | FFmpeg demux | Apple's set only |
| Dolby Atmos | E-AC-3 JOC passed through; TrueHD and DTS:X rendered to APAC with heights | Decoded to PCM, objects lost | Passed through, but it cannot open MKV |
| Dolby Vision | Native output, real panel switch | Tone-mapped by libplacebo | Native, same container limit |
| Authored ASS styling | Host overlay, plain styled text | libass, full | Host overlay |
| Role | Default | Fallback for what Aether will not open | Floor |

The cascade is `PlayerEngineRouting`, pure and tested (`Tests/PlayerEngineRoutingTests.swift`). Two
rules in it are worth repeating because neither is obvious:

- **A refusal no engine would survive is not handed on.** An origin answering 401/403, a
  rate-limited origin, a certificate the host declined: a second engine opens a second connection to
  be refused again, and on a connection-capped debrid or IPTV account that is the bug rather than the
  recovery (AetherEngine's AE#377). Only Aether can tell — it reads the origin's HTTP answer, where
  mpv sees a refusal as an empty stream and reads it as invalid content.
- **A viewer's own engine press is never silently undone.** Switching away from an engine they
  chose would read as the button doing nothing, so the failure is named instead. That rule is
  upstream's and predates this work; it now applies across three engines.

### Settings that are inert on the default engine

Four controls are mpv's own and have no counterpart on Aether. They are reported as zero-range or
absent rather than accepted and ignored, so the chrome draws them inert:

| Setting | Why |
| --- | --- |
| Amplification (PCM) | Aether's `volume` stops at unity; there is no post-decode gain |
| Centre mix level | No equivalent; the fold is libswresample's, inside mpv |
| HDR peak detection, tone mapping | Nothing is tone-mapped: the source colorimetry reaches the panel |
| Audio output channels | AVFoundation negotiates the layout. With tvOS's Continuous Audio Connection on, every HDMI route reports 32 unlabelled channels whatever the sink takes, so an eARC soundbar and a legacy-ARC one are indistinguishable from the app — choosing for the viewer on that basis is how a 7.1 pick plays stereo |

Authored ASS styling is the one real regression on the default engine: Aether publishes cues and the
host draws them, so the overlay that already serves the AVFoundation path renders them as plain
styled text. A file whose styling matters still has libass — on MPV, one press away.

### Measured on 2026-10-21, and what is still not

An MKV E-AC-3 JOC played on a real Apple TV behind an Atmos receiver. The receiver went from
*Multi In* at idle to *D Atmos* during playback — it follows the content, so the tvOS audio format
is on Automatic and the Atmos is not a MAT stream being emitted regardless. Cross-checked against
the panel: `videoRoute` `.loopback`, `audioDelivery` `.streamCopy`, codec EAC3 · Atmos, 6 channels,
output range Dolby Vision.

**So the question this work opened is closed**: an MKV E-AC-3 JOC now reaches HDMI intact, which
neither previous engine could do. Two readings worth recording because they look wrong and are not
— "6 channels" is the 5.1 bed, with the objects carried as metadata in the same stream, and a
BT.2020 PQ source presented as Dolby Vision is profile 8.1, whose base layer is HDR10 plus an RPU.

Still unmeasured, and genuinely different code paths rather than more of the same: TrueHD Atmos
(object rendering through the `TrueHDObjectAudio` trait, not a stream copy), DTS:X at 7.1.4,
DTS-HD MA announcing its EAC3 bridge in the log, and the fallback cascade on a real refusal.

Out of the matrix by the viewer's own decision: native Dolby Vision switching and comparative power
draw. tvOS *Match Content* is deliberately off on that Apple TV — Dolby Vision and a fixed frame
rate are forced instead, to avoid the HDMI resynchronisation black screen at every switch. So
`LoadOptions.matchContentEnabled` is inert there, frame-rate conversion on 23.976 is an accepted
trade, and the panel's "display matching disabled" line is information rather than a warning on
that installation. The mapping stays in the adapter: the setting is inert on that Apple TV, not on
everyone's.

## Upstream moved a sixth time: 1.1.0-beta.7 → 1.1.0-beta.8

166 commits over six days (16–22 October), 219 files, one tag. Read over the network at the tag,
per [the skill](../.claude/skills/upstream-parity/SKILL.md).

The headline is chapters, and the interesting part is how little of it transfers: **272 of their
lines exist because of a limitation we do not have.** Two of their small fixes landed on defects of
ours, both of which this pass closed.

| Upstream | Ours |
|---|---|
| **Chapters**: a panel, marks on the progress bar, exact seeks, buttons after subtitles and audio | **Ported in 1.0.54.** Their `MatroskaChapterLoader` reads the container over HTTP range requests, following the SeekHead to the Chapters element — and their own comment says why: ExoPlayer's Matroska extractor skips chapters, *"mpv lists them itself"*. Both engines here demux, so the port is their pure `PlayerChapters` rules, one protocol requirement and the panel. Their trap avoided on the way: `AetherEngine.selectChapter(id:)` resolves against **disc** chapters only and silently does nothing for a file's own, so media chapters are seeked to. |
| **Separate HDR / Dolby Vision subtitle style** | **Ported in 1.0.54, and it matters more here than there.** Since 1.0.52 Dolby Vision is delivered natively instead of tone-mapped, so subtitle white is the panel's PQ peak rather than SDR white mapped down. Their 0–100 → 30–100% curve is kept for its floor: the dimmest setting is dim, not absent. Dimming scales colour and leaves alpha alone — an alpha-dimmed subtitle takes the colour of whatever is behind it. |
| **Keep the subtitle lift steady on pause, letterboxed video and line changes** | **Ported in 1.0.54, and we had the defect their rule was written for.** Our lift shipped in 1.0.46 and reached mpv in 1.0.47; neither had the rule for coming back *down*. The transport hides on a timer that knows nothing about what is on screen, so the drop landed mid-sentence. Raising stays immediate, lowering waits for the cue to change, three seconds maximum. |
| **Move the engine switch into more actions** | **Ported in 1.0.54.** Theirs is a two-way toggle; ours became a three-way cycle in 1.0.52 and was holding a place in the main row for what is a way out of a file one engine refuses. |
| **Refresh the movie resume state on the detail screen** | **Already true here.** `LibraryStore` is `@Observable` and the *Play* label reads it in the view body, so the label re-evaluates when progress changes. Theirs needed an explicit refresh because their state is collected once. |
| **Load ratings before waiting for remote watch progress** | **Already true here.** Ratings, enrichment and *More like this* run in one task group after the meta lands; nothing in that path waits on remote progress. |
| **Refresh the mpv track list once per file rather than on every progress tick** | **Already true here**, and recorded in the beta.7 pass for the same reason: ours is driven by an observed `track-list` property. |
| **Detect HDR from the HEVC SPS when the container carries no colour info** | **Believed already true, not measured.** Theirs reads the container; mpv reports `video-params/gamma` from what it decoded, and AetherEngine reports the format it is presenting. Both are downstream of the bitstream rather than of the container, so the case should not arise — but no file without container colour info has been played to confirm it, and that is the honest state of it. |
| **Resume progress and provider names on the streams screen** | **Ported in 1.0.55.** The provider name was already on every row (`addonName`); the resume pill is now in the identity panel (`StreamsView.swift`, `resumePill`), keyed on `videoId` so a series shows the episode's own progress, and drawn only while `0 < fraction < 1`. It reuses `WatchProgressBar` and a `remainingLabel` lifted onto `WatchProgress` — which also localised that string, hard-coded English on the Continue Watching card since it shipped. |
| **Profile hygiene**: do not push profile settings when switching, clear the previous profile's screens, crash opening Manage Profiles, keep poster-menu watched toggles to the profile that made them, erase the local data of a profile deleted elsewhere | **Mostly not applicable, one open.** `ProfileScope` namespaces every per-profile store by id and the whole store graph is rebuilt on `activeProfileId`, so screens cannot carry over and a watched toggle cannot land in another profile's library. The crash is a Compose theming crash. The last part was recorded as open and **was already true when it was written**: `ProfileStore.swift:503` erases the storage of every profile the server dropped, inside the merge loop, under the comment "A profile the server dropped is deleted here too, with its storage". Nothing in this row is open. |
| **New MDBList dynamic and liked lists start hidden** | **Open, and not portable on its own** — this line understated it for three windows. It is a rule inside `MdbListLibraryRemote.kt:27-29`, and it presupposes everything around it: `/external/lists/user`, `/lists/liked`, a persisted set of hidden list keys and a cached snapshot to diff against. Our client calls `/lists/user` alone (`MDBListClient.swift:373`) and our surface lists every non-empty owned list as a rail. The cost is the MDBList library lot, for which their `docs/architecture/mdblist-library.md` publishes the whole endpoint contract — not a default to flip. |
| **Badges for what is playing, and a badge pack to choose** | **Ported in 1.0.55, and the decline it replaces was wrong** — the only verdict this procedure has produced that was false rather than stale, so it is left visible. The motive recorded was that an imported badge set clashes with our accents. But imported packs have been drawn on the sources screen since **1.0.23**, in upstream's own file format, as line 71 of this same file says — the pack was never what the window added. What it added was *where*: matching a pack against the decoded stream instead of a release name. `PlaybackBadgeTokens.swift` builds upstream's `playbackMatchText` vocabulary from `PlayerStreamInfo`, `StreamBadgeMatcher.badges(matching:filters:)` takes the existing matcher by its other end, and `StreamRuleBadgeChip` already drew them. Off by default (`show_badges_in_player`), chrome-only, capped at four. One adaptation theirs does not need: a Dolby Vision 8.1 file reads as plain PQ in the source colorimetry, so both range strings are read or every DV file would badge HDR10 and never DV. |
| **Background downloads and silent installs on Android 12+**, the update banner and its green check | **N/A.** tvOS has neither, and a sideloaded app cannot replace itself — settled in 1.0.24, where the banner tells and does not install. |
| **Replace the libass renderer with the atlas pipeline from Plezy** | **N/A.** Our ASS rendering is mpv's own libass; there is no renderer of ours to replace. |
| **Load ExoPlayer chapters when playback is tunneled**, ExoPlayer chapters off by default | **N/A.** Both are about their own extractor, and the second is a switch for a parser we do not have. |
| Hard-coded colours to primitive tokens, duplicated code removed, never-shown views dropped from `PlayerView`, `strings.xml` renamed, RTL join-code fill, Hebrew code mapping | **N/A.** Compose and Android resource internals. |
| Latin-American Spanish, Greek, Hebrew, French, Slovak, Vietnamese, Hungarian, Portuguese | **Declined.** Translation work, not engineering: two languages against thirty-six. |

Found on the way, in no changelog of theirs: `PartyRosterUITests` launched without
`-nuvioUITesting`, so on a clean container the onboarding wizard covered Settings. The party row
still answered `exists` from underneath it, so the first assertion passed and the only symptom was
that focus never arrived — a working screen that looked broken, on every simulator nobody had used
by hand. Fixed in 1.0.53.

## The seventh window was empty, and this file was not

Run on 2026-10-23. The window first:

```
gh api repos/NuvioMedia/NuvioTV/compare/1.1.0-beta.8...main  →  {"ahead":0, "commits":0, "files":0}
```

`1.1.0-beta.8` is upstream's newest release and their `main` has not moved since the tag, so there
was nothing to read and the marker in [UPSTREAM-PARITY.md](UPSTREAM-PARITY.md) stays where it is.
**The claim that file makes was already true.** What was not true was this file.

### What the sweep found

Seven verdicts here were wrong. Every one of them in the same direction but the last:

| Row | Said | Is |
|---|---|---|
| `random_episode_enabled`, stable shuffle targets | Open, and small | Shipped — `SettingsView.swift:666`, `EpisodeShuffleStore.swift:8` |
| `always_show_landscape_clearlogo` | Open, and small | Shipped — `CardMetrics.swift:21`, `SettingsView.swift:656` |
| Press-and-hold on the audio-delay buttons | Open, and small | Shipped — the hold ramp's multiplier, `PlayerChrome.swift:1860` |
| Erase a profile deleted elsewhere | Open | Shipped — `ProfileStore.swift:503`, and already so when the line was written |
| **Watch parties** | Open and portable | Shipped across 1.0.48–1.0.50 — `Sources/Data/Party/` |
| MDBList lists starting hidden | Open, small | Open, but **not portable alone**: a rule inside a subsystem we do not have |
| **Badges for what is playing** | Declined | **The decline was false**, not stale — see below |

Five were stale, and they are all the same mechanism. **A positive verdict is written the day the
code lands, by whoever wrote it. An open line goes false later and in silence** — when the work
arrives for some other reason, in a release that was not a parity pass, and nobody walks back
through old windows looking for lines it closed. Shuffle, the clearlogo, the hold ramp, the profile
erasure and the watch parties all arrived exactly that way. The watch-party line is the clearest
case: it read "open" for three releases while two sections *below it in this same file* described
shipping the feature and then debugging its interoperability.

The badge line is worse and different. It was **classified**, and a classified line is one nobody
reads again. It declined "badge packs and what-is-playing badges" on the grounds that an imported
badge set clashes with this app's accents — but imported packs shipped in **1.0.23** and line 71 of
this file says so. The reasoning answered a question that had been settled two years of releases
earlier, and in doing so threw away the only thing the window actually contained. It is recorded as
corrected rather than quietly rewritten, because the failure is instructive and the row is cheap.

### What the sweep confirmed

The other direction was checked too, and held. All 85 backticked identifiers in this file were
resolved mechanically against the tree; 26 did not appear in `Sources/` and every one was
explicable — upstream's own class names, Apple APIs this file cites as *absent*, AetherEngine
package traits, vendored xcframeworks, and test names, which live in `Tests/` and `UITests/`.
Fifteen named capabilities were then checked by hand — `stillWatching`, `PostPlayOverlay`, the four
external players, the plugin runtime's PBKDF2 and AES, IntroDB, `LocalConfigServer`, mojibake
repair, the seven display modes, the franchise row, the episode-options overlay, `AppUpdateCheck` —
and all fifteen hold.

So this file is reliable about what it ported and was not about what it still owed. That asymmetry
is the finding, and it is why every row the sweep touched now carries a `file:line`. A row that
asserts without citing cannot be contradicted without redoing the investigation, which is what let
a false decline sit beside the line refuting it, in one document, for a whole window.

The prose sections were deliberately not swept: they describe what happened on a date, and a dated
account does not go stale. Only the tables claim to describe the present.

## Upstream moved a seventh time: 1.1.0-beta.8 → 1.1.0-beta.9

259 commits over nine days (22–31 October), 263 files, 54 changelog lines, one tag. Read over the
network at the tag, per [the skill](../.claude/skills/upstream-parity/SKILL.md).

Most of the window is theirs alone: libass rendering moved onto video frames, Simkl and MDBList got
an index for their library snapshot, a large accessibility pass, five translations. What transfers
is small. What their reasons turned up here is not: **ten defects of ours**, several worse than the
ones they fixed, and two of them able to lose a viewer's data or session.

### Defects of ours, found by reading why they needed a change

| Upstream | Ours |
|---|---|
| **Propagate cancellation instead of converting it in the Trakt refresh** | **Same defect, on MDBList, and worse.** Our Trakt client never refreshes, but `MDBListClient.refresh` swallowed every failure with `try?`, and `MDBListSession.renew` cleared the session on any nil. A timeout, being offline, or a scrobble task cancelled mid-refresh **signed the viewer out of MDBList**. Fixed in 1.0.56: a three-way `RefreshOutcome` (`MDBListClient.swift:309`). Only a 400/401/403 or `invalid_grant` clears the session (`MDBListSession.swift:49`). |
| **Pin plugin sync to the profile that started it** | **Same defect, across the whole pass.** `NuvioSyncService` read the remote profile index after an await, and read the borrow-the-primary flags many awaits later. A profile switch mid-pass could push one profile's addon and plugin lists under another's index, or over the primary's. A sync requested by the new profile was dropped while the old pass ran. Fixed in 1.0.56: everything is captured at the start (`NuvioSyncService.swift:70`), and a request from another profile runs when the current pass ends (`:73`). |
| **Don't save resume progress for live streams** | **Same defect on mpv and AetherEngine.** Both reported the live window as a duration, so every live channel wrote a resume point and scrobbled. Fixed in 1.0.56 with their rule: a duration that grows 10 s past its first reading is live (`PlayerLivePolicy.swift:22`, `MPVEngine.swift:594`), plus AetherEngine's own `isLive` (`AetherEngineAdapter.swift:175`) and the `channel` type. Progress and all three scrobbles are gated (`PlayerView.swift:1823`). The row the first ticks wrote before detection is withdrawn (`:290`). AVPlayer was already safe: a live item's duration is indefinite. |
| **Release the decoder when the app goes to the background** | **Same defect.** Leaving the app did nothing: the engine kept decoding, and the resume point was the last five-second tick. Now the chrome pauses the engine and writes the position (`PlayerChrome.swift:276`). The engine is not torn down, because tvOS suspends it and resuming in place is the better return. |
| **Eliminate playback tracking CPU and memory spikes** (Simkl, MDBList) | **Their hot path is N/A; we had our own.** We keep no tracker snapshot, so there is nothing to index. But every 5 s tick re-encoded the whole progress store, fitted the durable budget and rebuilt the Top Shelf. A sync pull did that **once per row**, up to 2,000 times on the main actor. Fixed in 1.0.56 with a batch `adoptProgress` (`LibraryStore.swift:459`) used by Nuvio sync and all three remote refreshes. Tick writes are coalesced to 30 s (`:182`); a new resume point is still written at once, and leaving the app flushes. |
| **Stop re-decoding badge rules for every batch of streams** | **Same defect, in a hotter place.** The sources screen compiled once per load. The player decoded the packs and recompiled every regex on **every chrome redraw**. Memoised on the stored bytes (`IntegrationSettingsStores.swift:593`). |
| **Honour a percent-encoded `{shape}` in custom poster patterns** | **Same defect, worse:** no placeholder matched at all, so the raw template was requested and every card fell back. Fixed with their decode of `%7B` `%7D` `%7C` and nothing else (`CustomPosterURL.swift:188`). The alternatives regex, compiled per card, is now static (`:197`). |
| **Remove main-thread jank on the QR sign-in screen** | **Same defect.** The screen redraws every second for its countdown, and each redraw built a `CIContext` and rendered the code again. Seven screens call the renderer from a view body, so the fix is in the renderer: one context and a small cache (`AddonConfiguratorView.swift:125`). |
| **Fix source navigation during scraping** | **Same defect.** Each new first row, or the playing source arriving late, took focus back from wherever the viewer had got to. Initial focus is now placed once (`InPlayerPanel.swift:469`). |
| **Fix subtitle lift after player controls hide** | **Their revision of the rule we ported in 1.0.54, so we had the old behaviour.** Upstream now drops the line at once when the controls have gone or playback is paused (`SubtitleEngine.swift:623`); the hold only covers drops while the controls are still drawn. Separately, our 3 s timeout was only re-read on some other redraw, so on a still frame the hold could last indefinitely. It is now re-committed at the deadline (`PlayerChrome.swift:184`). |

Smaller, on the way:
- **Frame rate.** mpv printed 23.976 as "24 fps" and AetherEngine printed "24.000 fps". One formatter now serves both (`PlayerEngineSurface.swift:287`).
- **Episode stills.** A failed TMDB attempt was permanent until the profile was rebuilt. It now gets three attempts (`RemoteProgressService.swift:26`), their bounded hydration retry.
- **`[John]: Hello`** lost its bracket but kept the colon (`SubtitleSDHFilter.swift`).
- **MDBList dates.** Two formatters were built per parsed date (`MDBListClient.swift:586`).
- **Avatar URLs.** A leading `/` gave `base//path` (`AvatarCatalog.swift:64`).

### The rest of the window

| Upstream | Ours |
|---|---|
| **Derive skip intro intervals from chapter titles**, and reset the button timer when chapters replace API intervals | **Ported in 1.0.56.** `ChapterSkipSegments.swift:50` uses their patterns literally: OP/ED/credits/recap/intro, post-credits checked first and never offered, 5–240 s, and Intro ignored beside an Opening. On episodes, chapters win per kind and the providers fill the gaps. On films, chapters are used only when IntroDB has nothing, because its credits marks feed the post-play card. Chapters reach the host through `PlayerChromeState` (`PlayerView.swift:1171`) and are cleared when an engine fallback reports none. The countdown is now keyed on the segment's kind (`:261`), which fixes the timer reset in the same change. |
| **Dim player controls on HDR video** | **Ported in 1.0.56.** `subtitle_hdr_dim_player_controls`, their key (`PlayerSettingsStore.swift:255`), shown under the HDR style. Applied as a colour multiply on the chrome (`PlayerChrome.swift:174`), because opacity would let the picture through the bar. Not on AVPlayer, whose controls AVKit draws. |
| **Recognise language words in release names; ignore title words when reading stream languages** | **Ported in 1.0.56, and ours was further behind than theirs was.** We matched long names as substrings: no `ITA`, `ENG`, `CASTELLANO`; "multi" matched "Multiverse"; "The Italian Job" was Italian. Now we use their alias table (`StreamFilterEngine.swift:165`) with whole-word codes, and leave out `por` `chi` `fra` as they do. The first title match is removed per field (`:207`). Hebrew was added as a language. `vff`/`vfq` stay, as ours. |
| **Improve player badge codec detection and add filename matching** | **Ported in 1.0.56.** AC-4, PCM, and the Dolby Vision base codec from its sample-entry prefix (`PlaybackBadgeTokens.swift:70`); reading "Dolby Vision" as HEVC badged AV1 DV x265. The filename may sharpen what the decoder confirms, never add a format (`:156`). This matters most for Atmos on mpv, which does not surface JOC in Matroska. Two-phase group matching: the name cannot reopen a group the decoder answered (`StreamBadgeRules.swift:362`). |
| **Map Montenegrin subtitles into Serbian (Montenegro)** | **Ported in 1.0.56.** `cnr` `mne` `me` and "Montenegrin" map to `sr-me` (`MediaLanguage.swift:154`). As upstream, this is not a catalogue entry, so a Serbian preference picks those tracks. |
| **Bluetooth media controls for internal mpv**, refresh the session after pause and seek, keep stream URLs out of media ids | **Closed in 1.0.62 — see *Backlog: Now Playing and remote commands* below.** Was: **open, and a defect of ours rather than only a port.** AetherEngine owns the now-playing session (`AetherEngineAdapter.swift:133`), but we never fill it or register its commands, so the card is empty and the commands do nothing. mpv publishes nothing at all. Needs an iPhone remote and a Bluetooth controller to verify, so it is its own release. No URL is exposed on any engine today. |
| **Long-press back to force-exit from post-play** | **N/A on tvOS.** Holding Back belongs to the system (it returns to the Home screen) and is never delivered to the app. Back already closes the card and a second press exits. |
| **Scope the stream audio delay to its audio language** | **Already true in effect.** Our delay is per session and never saved per stream, so it cannot follow the viewer into another language. Persisting it would be a new feature, not this fix. |
| Startup order (plugins after addons and watch progress), keep playing when progress cannot be saved, autoplay for episodes picked in the player, no source name on the paused player, DNS-VPN posters, SDH lines ending in a colon, controls during session seeks, update banner on light accents, the phone add-on confirmation | **Already true here.** `NuvioSyncService` already runs addons → plugins after progress. No save path can throw into playback. The in-player episode list goes through `autoPlayIfConfigured`. The pause card names no source. Poster loads are never gated on reachability. Labels are only removed when shouted. Session seeks do not raise the transport. The banner never draws text on the accent. The confirmation is a system alert. |
| **Consolidated accessibility improvements** | **Declined for this pass, and the state written down:** about sixteen labels in the app; toggles, steppers, the PIN pad and poster cards carry no VoiceOver label or value; nothing is announced. It deserves its own audit rather than a side lot. |
| ASS onto video frames, ASS render mode, libass overlay geometry and redraws, buffer stalls under libass, forced-subtitle selection (shipped and reverted) | **N/A.** Our ASS is mpv's own libass inside the render; there is no overlay of theirs to align or move. |
| Tunnelled playback to USB audio, release-the-decoder internals, logo PNG upscaling, updater dex metadata, session volume, Bluetooth `MediaSession` plumbing | **N/A.** Android platform internals. |
| Torrent engine 0.1.6, engine error reporting, keeping the local torrent alive for external players | **N/A.** No torrent engine here; see *Declined since 0.8.9*. |
| Jellyfin title lookup after details expire | **N/A while media servers are open.** We have no media server source. |
| Supporter avatars: sanitised path, fallback on failure | **N/A.** Supporter perks are declined; the standard catalogue loads by URL. |
| MKV Tracks placed after the Clusters | **N/A.** Their own range-request reader; both our engines demux. |
| Compose focus (add-on manager after QR, settings destinations, add-ons page, provider test, plugin add), QR overlay corners, hero recomposition | **N/A.** Compose layout and focus internals. The debrid and layout settings diffs (390 and 103 lines) are this work. |
| RTL alignment of server URLs, diagnostics and refresh-rate values | **N/A.** We ship English and French. |
| Greek, Turkish, Bulgarian, Slovak, French | **Declined.** Translation work. |
| CI, Gradle, unit-test repairs | **N/A.** |

Open after this window: now-playing and remote commands (above), and image downsampling. `ImageLoader`
keeps a full-resolution `UIImage(data:)` (`RemoteImage.swift:45`), so a large logo is decoded on the
main thread the first time it is drawn. That one wants measuring before it is changed.

## Upstream moved an eighth time: 1.1.0-beta.9 → 1.1.0-beta.11

Two tags in five days (3 and 5 November), 144 commits, 153 files, 31 engineering lines plus
translations. Read over the network at each tag. The weight of the window is theirs alone: a
subtitle auto-sync rework, benchmarks and baseline profiles, Android memory budgets. Two items were
big enough to put to the viewer, and both were ported in this release: anime episode renumbering and
reusing the last link.

The finding that matters is in no changelog line. Upstream added `night_mode` and
`downmix_lfe_level` to the keys their settings blob keeps on the device; reading that list meant
reading their encoder, and **our settings sync had never interoperated with theirs**.

### Defects of ours, found by reading why they needed a change

| Upstream | Ours |
|---|---|
| **Keep `night_mode` and `downmix_lfe_level` out of the profile settings blob** (one line in `ProfileSettingsSyncService`) | **Our whole settings blob was the wrong shape, and destroyed theirs.** Both apps push the same row (`sync_push_profile_settings_blob`, `p_platform: "tv"`). Theirs is `{version: 1, features: {player_settings: {key: {type, value}}}}`; ours was `{player: {key: value}}`. Neither read the other's, and whichever pushed last replaced the other's settings. We also pushed every key they keep local: engine, output layout, centre mix, amplification, frame-rate matching. Fixed in 1.0.58 by writing their shape (`SettingsBlob.swift:31`). Each key goes under their feature with their declared type, from a manifest generated out of their source (`Scripts/gen-upstream-settings-manifest.sh`, `UpstreamSettingsManifest.swift`). A value that cannot be converted losslessly is skipped, because a wrong-typed value under a known key **throws on Android's read**. Their exclusions are ported and apply both ways (`:113`). The type check reads CoreFoundation types, because `UserDefaults` hands back `NSNumber` and `as? Bool` accepts a 1 (`:191`). A push carries over the remote entries we do not hold (`:267`), since their import clears each feature it receives. A row in our old shape is read once and replaced at once (`NuvioSyncService.swift:535`, `SettingsBlob.swift:408`). Sixteen keys differ in type: four colours (hex here, ARGB `Int` there) and four numbers convert; eight do not (subtitle size and offset, card depth ×3, hero and poster-screen lists, resize mode) and stay out, pinned by `SettingsBlobContractTests`. *Corrected in the 1.2.0-beta.4 window:* the five numbers stayed out only when not whole, so defaults went out as `1` and `0` and Android's values came in unconverted; they are now converted both ways (`SettingsBlob.swift:190`). |
| **Stop the player from repeating finished source searches** | **Same defect, worse, for plugins.** Addon streams are cached for five minutes (`StremioClient.swift:519`), but every opening of the in-player Sources panel re-ran every plugin scraper: JavaScript, network and all. Now cached the same way, an explicit refresh excepted, and empty runs are not remembered (`PluginRuntime.swift:57`). |
| **Let Back leave the profile PIN screen** | **Same symptom, different cause.** The PIN step had no Back handler, so Back left the app instead of returning to the profiles. Now it returns (`ProfileSelectionView.swift:58`), installed only while a PIN is asked for, with the conditional modifier from `PartyView`. |
| **Remove the Continue Watching start threshold** | **Same defect, in five places.** The rail kept rows above 1%, *Play*'s next-up anchor needed 2%, the detail *Resume* label 1% (shown even on a **finished** film the player restarts), and Top Shelf 1%. The player resumes from any position. Now there is one rule, `isInProgress` (`LibraryStore.swift:32`): used by the rail (`:265`), the anchor (`NextUpProjection.swift:163`) and *Resume* (`MetaDetailsView.swift:369`). |
| **Mark as watched in the Continue Watching menu** | **Ours existed, and marked the whole series.** A long press on a Continue Watching card offered the series-wide row, one press from marking every episode of a show in progress. On a series card it now marks that episode only, once aired (`PosterOptions.swift:82`, `:400`), as theirs does. Catalogue posters keep the series-wide row. |
| **Fix blocked scroll in advanced settings** | **Possibly the same.** The speed-test results appear below the last button on the page, and a tvOS scroll view only scrolls to something focusable. They are now focus stops (`AdvancedSettingsContent.swift:110`). Not observed on hardware either way. |
| **Label a VPN's underlying Wi-Fi or Ethernet** | **A milder form.** Behind a VPN the path's interface is the tunnel, so the label read "Connected". It now names the physical interface from the available interfaces (`AdvancedSettingsContent.swift:166`). Untested behind a real VPN. |

### The rest of the window

| Upstream | Ours |
|---|---|
| **Remap anime episodes between add-on and TMDB numbering** (MDBList), **keep add-on numbers when the add-on has the episode** (Trakt) | **Ported in 1.0.58, and the Trakt half was an unrecorded gap from before this window**: we had no renumbering at all. `EpisodeRemap.swift:22` is their matcher (video id, then a real title, then position). `EpisodeNumbering.swift:17` applies their three rules. Writes to Trakt are remapped when season structures differ: scrobbles at `PlayerView.swift:1413`, history at `TrackingWriter.swift:150`. Trakt reads are remapped only for an episode the addon lacks (`RemoteProgressService.swift:63`). MDBList (TMDB numbering) keeps a show's numbers when both sides have the same seasons, both ways (`PlayerView.swift:1556`, `RemoteProgressService.swift:84`). MDBList's half needs the viewer's TMDB key; upstream uses its build key. Neither service's watched history is read back here, so reads are the resume points only. |
| **Fixed /reuse link stream info** | **Ported in 1.0.58, after a silent removal.** `stream_reuse_last_link_enabled` was ported once and removed in August as a setting nothing read (a6aff47); no audit line recorded it. It is back with their defaults (off, 24 h, 1–168): `PlayerSettingsStore.swift:383`. The link is saved once playback starts (`PlayerView.swift:1847`) and played first on the streams screen (`StreamsView.swift:855`), with the addon, logo and description their fix added. Stored per profile (`LastStreamLink.swift:26`). |
| **Preserve plugin stream variants in binge group autoplay**, search every source from the episode picker | **Ported in 1.0.58.** Plugin streams carry their synthetic `local-plugin-{id}|tokens` group byte for byte (`PluginStore.swift:338`), which watch parties also exchange. Their variant matcher (`PluginBingeGroup.swift:47`) is a branch of next-episode matching (`NextEpisodeSourceMatch.swift:54`), pinned by their own test literals. |
| **Run the preferred plugin scraper first on next episode**, record provider plays | **Declined.** A latency gain for their in-player plugin-only prefetch; our next episode goes through the full streams screen. |
| **Group stream cards under plugin provider headings** | **Ported in 1.0.58.** With repository grouping on, rows are grouped per provider with a heading (`PluginBingeGroup.swift:158`, `StreamsView.swift:1082`, and the in-player list). |
| **Added LFE level option for FFmpeg downmix** | **Ported in 1.0.58, and the same loss was ours:** libswresample drops the LFE when folding to a layout without one. `downmix_lfe_level` (`PlayerSettingsStore.swift:179`) reaches mpv as `lfe_mix_level` (`PlayerAudioMix.swift:70`); the row is off on 5.1/7.1 outputs (`PlaybackSettingsContent.swift:296`). |
| **Added night mode for audio playback** | **Declined, with the reason measured.** Upward compression with a limiter. Our libmpv's libavfilter is built with thirteen audio filters (`aformat amix anull aresample areverse asetrate atempo atrim equalizer firequalizer pan superequalizer volume`); no `acompressor`, no `alimiter`, no `dynaudnorm`. It needs a new FFmpeg build, which is a decision of its own. |
| **Map Cantonese subtitles into Chinese** | **Ported in 1.0.58.** `yue` `zhc` `zc` and the names map to `zh-ca` (`MediaLanguage.swift:164`), labelled "Chinese (Cantonese)" rather than Locale's "Chinese (Canada)" (`:113`). |
| **Keep the player's engine when the same stream restarts** | **Already true here.** Retries remount the engine subtree, keeping the session override (`PlayerView.swift:174`, `:628`). Another source is a new player. |
| **Prepare links off the main thread** | **Already true here.** Prepared links go into a dictionary; no list is rewritten (`StreamsView.swift:351`). |
| **Detect HDR from the decoder input format**, HLG from the HEVC alternative-transfer SEI | **Already true / N/A.** `isHDRVideo` reads `video-params/gamma`, the decoded frames (`MPVEngine.swift:56`); FFmpeg handles the SEI. Their fix is to their own MKV extractor. |
| **Fixed episode selection delay in player UI** | **Already true here.** It waited on a first DataStore read; our settings are synchronous. |
| **Fix "Hide Unreleased Content" reset** | **N/A.** Their second sync channel for home-catalog settings overwrote it; we have one channel, the blob above. |
| **Improved background decoder release opt-in** | **N/A.** tvOS suspends the app; 1.0.56 pauses on background. |
| **Subtitle auto-sync** ×10 (ASS/SSA via libass, no-fit tracking, dialogue matching) | **Declined**, consistently with the beta.7 verdict in *Declined since 0.8.9*. |
| Memory budgets for low-RAM TVs, HUD maxMemory, benchmark gate and baseline profiles | **N/A.** Android heap and build tooling. |
| Focus restoration on add-ons and plugins, add-on chip focus, shuffle button and tab-divider styling, fullscreen trailer gradient, app logo loading | **N/A.** Compose focus and layout, and no YouTube trailer path. |
| RTL ×4 (stream info, network test, sliders, subtitle offset) | **N/A.** English and French only. |
| Hebrew, Vietnamese, Spanish, Greek, French, Polish, Bulgarian, pt-BR, es-419, Slovak, and more | **Declined.** Translation work. |

Still open from earlier windows: now-playing and remote commands, the accessibility audit, image
downsampling, media servers.

## Upstream moved a ninth time: 1.1.0-beta.11 → 1.1.0-beta.12

One tag (6 November), 26 commits, 34 files, five engineering lines plus translations. Read over the
network at the tag. The window is small; what it led to is not. Reading the restored-subtitle fix
meant reading the feature it fixes, and **per-title audio and subtitle memory, which upstream has
had since March, was never ported here and never recorded**. Reading the Anime-Skip fixes turned
up a second unrecorded gap: **`kitsu:` ids, which the most common anime addon serves, had no skip
marks at all.** Both are closed in 1.0.59.

### Defects of ours, found by reading why they needed a change

| Upstream | Ours |
|---|---|
| **Drop open-ended Anime-Skip segments** | **Same defect.** Anime-Skip marks points, not ranges, and we closed the last one at the episode's length, so a lone *Intro* or *Recap* offered to skip the whole rest of the episode. Now their rule (`IntegrationClients.swift:1752`): a segment ends at the next mark, and an open-ended one survives only if it is an ending in the second half of `baseDuration` (now part of the query, `:1662`). Kept adaptation: it closes at the episode's length, not `Double.MAX_VALUE`. |
| **Pick the most complete Anime-Skip entry for an episode**, prefer AniSkip | **Same defect, and a false parity claim.** We took the first community entry for an episode, often a lone marker; now the one covering the most kinds, then the most segments, earlier on a tie (`IntegrationClients.swift:1730`). Our merge order was AniSkip, Anime-Skip, IntroDB *last*, under a comment calling it upstream's; theirs has always put IntroDB first, and is now IntroDB → AniSkip → Anime-Skip (`:1511`, used at `PlayerView.swift:1273`). The wrong order came in with 2b24f1c, an unrelated commit. |
| **Query Anime-Skip for Kitsu/MAL even without an IntroDB mapping** | **Worse here: Kitsu had nothing.** We parsed only `mal:` ids, and gave those AniSkip alone. Both are read now (`PlayerView.swift:1465`) and routed as their `getSkipIntervalsForMal/Kitsu` are (`:1344`): Simkl trades the id for MAL, AniList, IMDb and the TVDB numbering (`IntegrationClients.swift:1935`, redirect by any source at `:1989`). AniSkip by MAL, Anime-Skip by AniList, IntroDB by IMDb. On the IMDb path, Anime-Skip had depended on ARM even when Simkl had already answered the AniList id; it uses Simkl's first now (`PlayerView.swift:1305`). Needs the viewer's Simkl client id; without one a `mal:` id keeps AniSkip and a `kitsu:` id has no marks. |
| **Keep restored subtitle preference** | **The whole feature was missing.** Their `TrackPreferenceDataStore` (2026-03-17) remembers the audio and subtitle picked for a title and restores them on its next episode. **Ported in 1.0.59**, under their exact keys and values, `"<field>\|<contentId>"` (`TrackMemory.swift:41`). Their settings blob syncs the `track_preference` feature, so it does here too (`SettingsBlob.swift:47`), typed by field because the keys are per title (`:149`); a pick on the Android app is what this app restores. Picks are captured in the transport (`PlayerChrome.swift:501`, `:507`) and restored by their matcher: track id, then name, then language with the forced flag and regional variant (`TrackMemory.swift:156`, `:190`). Addon subtitles by exact addon and id only, an embedded pick falling back to an addon in its language (`PlayerChrome.swift:460`). The restore waits for every addon track, because mpv's `sub-add … select` makes each one active as it loads, with a ten-second limit (`:442`). Their beta.12 fix — a later save wrote the restored subtitle away — holds by construction: a pick reads the stored memory and changes only its own half (`TrackMemory.swift:222`). AVPlayer: addon subtitles and *Off* are remembered and restored (`PlayerView.swift:500`, `:688`); its embedded tracks are chosen in AVKit's own picker, which the app cannot see, so only the remembered audio *language* leads its selection, as it does every engine's (`:671`). |

### The rest of the window

| Upstream | Ours |
|---|---|
| **Auto-scroll truncated hero descriptions on Home**, and its carousel-hold fixes | **Ported in 1.0.59.** `hero_description_auto_scroll_enabled`, off by default (`LayoutSettingsStore.swift:70`), synced in `layout_settings`. Their timings, three passes and edge fades (`AutoScrollingText.swift:10`), on the hero description (`HomeView.swift:473`); the toggle shows while the hero is on (`SettingsView.swift:631`). Reduce Motion stands in for their animations-off check. The carousel hold is N/A: our hero follows focus, with no auto-advance and no hero trailer. |
| **Let AutoSync search further** when a restored subtitle does not fit | **Declined**, consistently with the beta.7 verdict: AutoSync is not ported. |
| Subtitle delay per video and speed per title, in the same `track_preference` feature | **Declined, and carried.** A delay is deliberately not persisted here (`SubtitleOverlay.swift:25`). Their entries are imported and pushed back untouched, so the Android app keeps them (`SettingsBlob.swift:149`). |
| **End Exo playback when the video renderer never reaches end of stream** | **N/A.** ExoPlayer waits on every renderer's `isEnded`; mpv reports end-of-file itself and AVPlayer posts `didPlayToEndTime`. |
| Vietnamese, Bengali, French, Hungarian, Japanese, Turkish | **Declined.** Translation work. |

Regenerated: `UpstreamSettingsManifest.swift` at 1.1.0-beta.12 (265 keys; one new,
`hero_description_auto_scroll_enabled`).

Still open from earlier windows: now-playing and remote commands, the accessibility audit, image
downsampling, media servers, night mode (needs an FFmpeg build with `acompressor`).

## Two settings the key sweep found (1.0.60)

No upstream window: a comparison of upstream's 265 preference keys with every key this tree names
(the third index in the parity skill, § 3). Of the 79 it lists, almost all are ExoPlayer, buffer
and Dolby Vision conversion settings with verdicts above. Two were ours and wrong, in the way the
settings blob was: both apps sync one row, and these keys did not agree.

| Upstream | Ours |
|---|---|
| **`stream_auto_play_source`**: `ALL_SOURCES`, `INSTALLED_ADDONS_ONLY`, `ENABLED_PLUGINS_ONLY`, with `stream_auto_play_selected_addons` / `_plugins` | **Same key, other values.** Ours held `ANY`, `DEBRID_ONLY`, `CACHED_ONLY` since d6fdb15, so each app read the other's choice as its own default, and the two selection lists did not exist. Now their values (`SettingsModels.swift:355`) and their scoping, source then selected names, empty meaning all, plugins-only falling back to addons when plugins are off (`StreamFilterEngine.swift:481`). Plugins are matched by the scraper's own name, since a stream's addon name is the repository when grouped. Lists in Settings → Playback (`PlaybackSettingsContent.swift:518`), fed from the names the streams screen uses (`StreamsView.swift:847`). Our two debrid narrowings are kept under a key of our own, `stream_auto_play_debrid_filter` (`SettingsModels.swift:370`), and old values migrate (`PlayerSettingsStore.swift:16`) without stamping the settings as locally changed (`PreferenceStore.swift:92`). |
| **`auto_skip_segment_types`** in `player_settings`, values `intro` `recap` `outro` `movie-credits` | **Same set, other name.** Ours was `auto_skip_segment_kinds` in the skip-intro store with `movieCredits`, so it never synced. Now their key and values (`IntegrationSettingsStores.swift:536`), routed to their feature (`SettingsBlob.swift:71`), migrated once (`IntegrationSettingsStores.swift:480`). |

Still without a verdict from the sweep: `resolution_matching_enabled` (likely N/A: tvOS's display
criteria carry dynamic range and frame rate, not resolution) and `skip_silence` (ExoPlayer's
silence skipping; mpv has no equivalent filter in our build).

## Upstream moved a tenth time: 1.1.0-beta.12 → 1.1.0-beta.13

One tag (8 November), 29 commits, 26 files, sixteen engineering lines, mostly Android crash
fixes, plus translations. Read over the network at the tag. Two of their fixes are defects of
ours as well; one is a numbering rule to port. The key sweep (skill § 3), rerun at this tag, finds
nothing new: 76 keys, all with verdicts.

### Defects of ours, found by reading why they needed a change

| Upstream | Ours |
|---|---|
| **Drop duplicate catalogs from the hero catalog picker** | **Same defect, wider.** The catalog order adds every available catalog not already listed, so a manifest that lists one catalog twice put the same id twice, and the Catalog Order screen, where the hero catalogs are chosen, tells its rows apart by id. Repeats are now kept once, the first, including any already saved (`AddonStore.swift:475`, `:479`). |
| **Keep editor source keys unique for repeated sources** | **Same defect, reached through sync.** Ours never adds a source twice (`CollectionStore.swift:154`), but a collection made on the Android app can hold one twice, and our folder editor and folder tabs were keyed by the source's id. Now by upstream's occurrence keys, `id`, `id#1`… (`CollectionModel.swift:190`, used at `CollectionFolderView.swift:42` and `CollectionFolderEditorView.swift:70`). |

### The rest of the window

| Upstream | Ours |
|---|---|
| **Keep episode numbers on writes when Trakt has the episode** | **Ported in 1.0.61.** Writes to Trakt went by whole-show position once season structures differed, so one extra early episode on Trakt shifted every later scrobble and watched mark (their case: *The Block*, S2E15 sent as S2E13). Now an episode Trakt also has keeps its number, after a unique title match and before the position (`EpisodeRemap.swift:47`, writes only: `EpisodeNumbering.swift:46`). Reads and MDBList unchanged, as upstream. Their three test cases are ours. |
| **Read a stored playback speed of any number type** | **Already true here.** We never read it; the blob takes any JSON number for `playback_speed\|…` and re-exports it typed float (`SettingsBlob.swift:153`). |
| Updater corruption handler, installer fallbacks ×3 | **N/A.** Their APK updater; ours reads the sideloading feed. |
| Job scheduler crashes, ProGuard for CloudStream, file export below Android 10, diagnostics report queue | **N/A.** Android platform. |
| Accept a missing title on the stream and player routes | **N/A.** Compose navigation arguments; our routes are typed values. |
| Subtitle width measuring when the cue list empties | **N/A.** Their Compose subtitle renderer. |
| End parallel reads at a short chunk | **Declined**, with the parallel downloader (*Declined since 0.8.9*). |
| AutoSync timeline waiters | **Declined**, with AutoSync. |
| Vietnamese, Greek, French, Swedish, Polish, Hungarian | **Declined.** Translation work. |

Regenerated: `UpstreamSettingsManifest.swift` at 1.1.0-beta.13 (265 keys, none new).

## Backlog: Now Playing and remote commands (1.0.62)

From the backlog (`parity-backlog`), not an upstream window; the marker does not move. Open since
1.1.0-beta.9 as a defect of ours: during playback the system Now Playing card was empty, and the
iPhone Remote, Control Center and Bluetooth controllers did nothing.

| Upstream | Ours |
|---|---|
| **Player `MediaSession`**: title, "S1:E2 – episode" or year, poster or backdrop artwork (`PlayerMediaSessionMetadata.kt`) | **Ported.** `NowPlayingPublisher.swift:38` publishes the title and the line the streams screen already builds ("S01E01 · Episode"); artwork is the poster, else the backdrop, decoded before it is wrapped (`:126`). Adaptation: no media id at all, so no stream URL or name can reach the session, which is what their URL rule protects. |
| **mpv session commands**: play/pause, seek in the item, seek back and forward, none of it live (`MpvMediaSessionPlayer.kt`) | **Ported, for both custom engines.** Play, pause, toggle, scrub, skip ±10 s like the transport, and next episode when one has aired (`:142`, policy at `:26`); seeking is off on live streams. Commands go straight to the engine, so a watch party publishes them, or refuses them for a guest, as it does a press in the transport. |
| *Where it lives* | AetherEngine's native path owns an `MPNowPlayingSession` that tracks the clock itself; the engine hook hands it over (`PlayerEngineSurface.swift:156`, `AetherEngineAdapter.swift:393`). mpv and Aether's software path publish through the shared centres, with the clock written when it jumps (`NowPlayingPublisher.swift:109`). The session appears only once Aether's native host exists, so the chrome re-binds on the first frame (`PlayerChrome.swift:276`) and unbinds on exit (`:267`). Checked in the simulator through the player harness: mpv binds the shared centres with six commands; Aether starts there and moves to its own session about a second later. AVPlayer is unchanged: `AVPlayerViewController` publishes its own card. |

Not verified here: the card and buttons on the iPhone Remote and a Bluetooth controller against a
real Apple TV.

Still open from earlier windows: the accessibility audit, image downsampling, media servers, night
mode (needs an FFmpeg build with `acompressor`; AetherEngine's `AVSampleBufferAudioRenderer` path
has no hook either, checked 2026-11-08).

## Upstream moved an eleventh time: 1.1.0-beta.13 → 1.1.0 (stable)

One tag (8 November), 8 commits, 4 files: two defaults and Hungarian translations. The release
notes are a summary of the whole 1.1.0 cycle rather than of this window, so every line of them was
also checked against this file; one had no verdict anywhere.

| Upstream | Ours |
|---|---|
| **Forced subtitles on by default** | **Already true here.** `subtitle_use_forced_subtitles` defaults to true (`PlayerSettingsStore.swift:235`). |
| **AutoSync on by default** | **N/A.** AutoSync is declined (*Declined since 0.8.9*). |
| Hungarian translations | **Declined.** Translation work. |
| **Streams that only have a YouTube id now play** (8e2bef36, 1.1.0-beta.2; auto-play in 3bc511aa, beta.3) | **Missed by the beta.2 and beta.3 passes; ported in 1.0.63.** A stream carrying only a `ytId` has no URL and is not a torrent, so selecting one did nothing, exactly their bug. Upstream resolves it with an in-app extractor; their builds without in-app YouTube playback open the watch page instead, which is our only path (`TrailerLauncher.swift:45`). So such a stream hands off to the YouTube app from the streams screen (`StreamsView.swift:956`) and the in-player list (`InPlayerPanel.swift:575`), and is drawn as playable only when that app is installed (`StreamsView.swift:1176`; detection at `Models.swift:605`). Auto-play does not pick it, as upstream's fix applies only to builds that play it in-app. |

The rest of the notes is accounted for in earlier sections, with these confirmed by name: Jellyfin
and Emby (open), MDBList lists (open), Nuvio Engine (N/A), ambient mode (open), background
trailers and true-black letterbox (declined), night mode (blocked), AutoSync (declined), the
subtitle lift (ported in 1.0.47 and 1.0.54), episodes rated 9.7+ (declined), long-press Back on
post-play (N/A), audio delay per language (already true in effect), libmpv failure causes (ported
in 1.0.45).

Regenerated: `UpstreamSettingsManifest.swift` at 1.1.0 (265 keys, none new).

Still open from earlier windows: the accessibility audit, image downsampling, media servers, night
mode (needs an FFmpeg build with `acompressor`; AetherEngine's `AVSampleBufferAudioRenderer` path
has no hook either, checked 2026-11-08).

## Issue #8: the source list, as upstream loads it (1.0.64)

No upstream window: a fix for [issue #8](https://github.com/vatax3/NuvioTVOS/issues/8) — one
addon with nothing for a title held every other addon's sources off screen until its request gave
up. Read against `StreamScreenViewModel.kt`, `StreamRepositoryImpl.getStreamsFromAllAddons`,
`SourceStatusFilterChip.kt` and `AddonFilterChips` at the 1.1.0 tag. A first version shipped seven
differences from upstream without saying so; every one is now a verdict below.

| Upstream | Ours |
|---|---|
| Each source is emitted as it answers; scrapers run alongside addons | **Ported.** `StreamsViewModel.load` publishes per arrival, addons and scrapers in one fan-out. Ours had collected every addon, then started the scrapers. |
| Sections in installed-addon order, plugins after them in arrival order (`orderAddonStreams`) | **Ported** (`StreamGroupOrdering`). Ours was alphabetical. Upstream's direct-debrid and native-server sources, which it lists first, do not exist here. |
| Status chips: loading for every source asked, success once it has streams, error for whatever is still loading when the search ends, removed after 1.6 s; the refresh chip spins while any is loading | **Ported** (`SourceChips`, `SourceStatusChip`). An addon that answers with nothing stays loading until the end, as upstream's never reaches `mergeSourceChipStatuses`. Shimmer and the two-shake error are SwiftUI animations of the same timings. |
| Direct auto-play flow: a loading cover ("Finding stream source") instead of the list while auto-play may pick; instant, bounded and unlimited waits; 60 s hard limit that also cancels the search | **Ported** (`StreamAutoPlayPolicy`, `StreamsView.considerAutoPlay`). The cover is `PlayerLoadingOverlay`, which upstream's `LoadingOverlay` also serves for. Regex auto-play without a usable pattern turns auto-play off for the screen. |
| Timeout slider: 0–10, 15, 20, 25, 30 s and Unlimited, shown whatever the mode; old values move to the nearest | **Ported** (`StreamAutoPlayPolicy.timeoutValues`, `SettingsStepperRow(values:)`). Ours was a 0–30 stepper shown only with auto-play on. |
| Instant-playback preparation starts on the first sources ready for it, once per load | **Ported** (`launchPreparationIfReady`). Ours waited for the end of the search and auto-play. |
| Refresh resets the filter to All and shows the loading state until the first source answers | **Ported.** Ours kept the old list and the chosen tab — a behaviour of our own, not upstream's, despite the 0.8.5 row in UPSTREAM-PARITY.md. |
| A first page of 100 streams, extended near the end of the list | **N/A.** Compose list paging; `LazyVStack` builds rows on demand already. |
| Focus follows the first result as earlier sources arrive | **N/A.** Compose focus restoration; the tvOS focus engine keeps focus on the row it was on. |

Not part of this pass, noticed while reading: upstream's chip row selects a filter as focus moves
along it; ours selects on press.

## Upstream moved a twelfth time: 1.1.0 → 1.2.0-beta.1

One tag (13 November), 99 commits, 153 files, about thirty engineering lines plus translations.
Read from a worktree at the tag. The two indexes agreed on the weight: eleven new preference keys —
three for falling back to the next source, five for the subtitle style, `chapter_title_enabled`,
`continue_watching_click_action`, and the pending provider marks — and the largest new files are the
subtitle appearance editor, the font import and the source fallback. `UpstreamSettingsManifest.swift`
was regenerated at the tag (275 keys).

### Defects of ours, found by reading why they needed a change

| Upstream | Ours |
|---|---|
| **Key Continue Watching cards by show** (`4eb7dda70`, not in the notes) | **Same defect.** The row iterated entries by their episode id, so a card moving on to the next episode was a new item and focus fell to its neighbour. Keyed by show (`CatalogRowView.swift:187`). |
| **Use End Credits chapters for movie recommendation timing** | **Same defect.** "End Credits" chapters arrive as outros (`ChapterSkipSegments.swift:70`) and the film trigger only read `movieCredits`, so it fell back to the percentage. An outro in the second half now counts (`PostPlayRecommendation.swift:149`). |
| **Let poster menus mark YouTube and other add-on videos watched** | **Same defect.** "Mark as watched" was offered to films only, so a single video of any other type had none. Every type but series, tv and anime is now one item (`Models.swift:353`, `PosterOptions.swift:89`); tracking writes stay films-only, since the writers file anything else under shows. |
| **Choose what selecting a Continue Watching item opens** | **An undocumented divergence.** Ours always opened the details page; upstream's default opens the stream. Ported with their default (`SettingsModels.swift:524`, `LibraryStore.swift:297`). |
| **Fallback to the next source, blocked by the engine switch on error** | **An undocumented divergence.** Our engine switch on error defaulted on since the first settings pass (d6fdb15); theirs is off. Now off (`PlayerSettingsStore.swift:53`), so the fallback is usable by default as upstream's is. |

### The rest of the window

| Upstream | Ours |
|---|---|
| **Fall back to the next matching source on failure**, with a start-up time limit and a number of sources | **Ported.** The three keys and their ranges (`PlayerSettingsStore.swift`, rows at `PlaybackSettingsContent.swift:501`); an auto-selected playback carries `SourceFallbackState` across the in-place switch (`Router.swift`, `PlaybackRequest.autoSelection`); the next candidate is upstream's selection minus tried keys and other copies of the failed torrent (`SourceFallback.swift:49`); started from any engine error or the start-up watchdog (`PlayerView.swift:695`, `:776`). A failed chain forgets the reused last link. |
| **Refresh expired saved and tokenised links** | **Ported.** Upstream's credential-key heuristics (`ExpiredLinkRefresh.swift:24`) and candidate scoring; the same addon is asked again past the cache and the link re-resolved (`PlayerView.swift:625`). Order as theirs: refresh, then fallback, then engine switch (`PlayerView.swift:595`). mpv and AetherEngine now report errors to the host before drawing their card (`PlayerChrome.onPlaybackError`). |
| **Chapters setting for both engines and a chapter title toggle**, moved to Player Interface | **Ported, with the title it toggles.** `exo_chapters_enabled` now hides the chapter button, marks and title on every engine, off by default as theirs (`PlayerSettingsStore.swift:550`, `PlayerChrome.swift:1244`); skip intro still reads chapters. The current chapter's title above the bar and in the seek readout had never been ported; it is now (`PlayerChrome.swift:1250`). Both keys local-only, as upstream excludes them (`SettingsBlob.swift:92`). |
| **Subtitle font, background roundness and drop shadow**; style rail cards; appearance editor with live preview; import fonts from a phone; stale font flash; colour row focus | **Ported.** Five synced keys clamped as theirs; built-in default/serif/monospace and imported fonts (`SubtitleFonts.swift:68`, validation verbatim at `:26`), registered with CoreText. The overlay draws font, roundness and shadow with their scaling (`SubtitleOverlay.swift:200`). On mpv, upstream's way: a text track in a non-default style is hidden in mpv and its `sub-text/ass` drawn by the overlay (`MPVEngine.swift:827`, parser `MpvSubtitleText.swift:16`). Font, Background and Drop Shadow sections in the player panel (`PlayerChrome.swift:1621`), the editor with preview (`SubtitleAppearanceEditorView.swift:7`), and `/api/font` on the local server (`LocalConfigServer.swift:142`). The flash and focus fixes are Compose. |
| **Keep a series in Continue Watching while its next-up is rebuilt**, stable metadata, keep the series title on the next episode | **N/A.** Our rail is a synchronous projection of progress and cached episodes (`LibraryStore.continueWatching`), with no asynchronous rebuild, snapshot or enrichment overlay; the title is the series preview's. |
| **Refresh Continue Watching when an upcoming episode airs** | **Ported.** The next release of a watched series' episode is found (`LibraryStore.swift:287`) and the rail re-run just after it, waiting in 15-minute steps, and on returning to Home (`HomeView.swift:274`). |
| **Pull watch state early on startup and after in-app navigation** | **Already true here.** Progress is pulled second, after the library (`NuvioSyncService.swift:116`), and a sync runs when the player closes (`RootView.swift:127`) and on every return to the foreground. |
| **Keep single-item marks while a tracking provider is the source** (`bd09e354f`) | **Already true here.** Provider progress is adopted into local progress, never replaces it (`RemoteProgressService.swift:72`), so a mark the provider does not report stays. |
| **Focus the playing stream when the source panel opens** (`f4e4d64b3`) | **Ported.** The playing source takes focus when it arrives after other results, unless the viewer has moved, any direction counting (`InPlayerPanel.swift:473`). |
| **Slow the hero description auto-scroll to a reading pace** | **Ported.** 2.5 s a line, measured in lines (`AutoScrollingText.swift:25`). |
| **Check mark for saved lists in the list picker** | **Already true here** (`TraktListPicker.swift:112`). |
| **Log Trakt token refresh failures, skip progress polling while signed out** | **Already true here.** Every remote progress pull returns without a token (`RemoteProgressService.swift:59`). |
| **Hero description scroll and landscape backdrop setting in folders following home** | **N/A.** Our folders following the home layout render rails, not the Modern hero. |
| **Use the audio clock when mpv video time drops to 0** | **Declined, doubt written down.** An `h264_mediacodec` artefact on PTS-less HLS packets; our mpv decodes with VideoToolbox or FFmpeg, and no report shows the symptom here. Port it the day one does. |
| **SPS/PPS init segment for HLS**, **HDR10+ OBUs from AV1**, **DASH MIME hints**, **pinned audio capabilities for forced AC-3**, **letterbox bars above the libass overlay**, **thermal headroom polling** | **N/A.** ExoPlayer's data sources, extractors and audio sink, their libass overlay, and an Android thermal API. |
| **Restore the episode being watched after process death** | **N/A.** Android's back-stack restoration; tvOS relaunches at Home. Their other half — saving progress when mpv pauses, so a paused player killed later resumes there — is covered differently: progress is written whenever the app leaves the foreground (`PlayerChrome.swift:301`), which is when tvOS can end it. |
| **Cloudstream stub MainActivity** | **N/A.** No Cloudstream plugins. |
| **Search refresh on field focus, focus back to the last input, Library grid reflow, recomposition detection** | **N/A.** Compose recomposition and focus. |
| Lithuanian, Dutch, Greek, Spanish, French, Hebrew, Japanese, Polish, Portuguese, Turkish, Vietnamese, Indonesian, es-419 | **Declined.** Translation work. |

Open after this window: card watched badges are never drawn — `CatalogRowView.watchedIds`
(`CatalogRowView.swift:14`) is declared and never passed, so upstream's badges on Home and in
collections, which this window's single-item marks extend, have no counterpart. Found while porting
that line; not a regression. Still open from earlier windows: the accessibility audit, image
downsampling, media servers, night mode.

## Upstream moved a thirteenth time: 1.2.0-beta.1 → 1.2.0-beta.3

Two tags (16 and 20 November), 276 commits, 365 files, about forty-five engineering lines plus
translations. Read over the network. The compare API stops at 300 files, which this window
exceeded in its second half, so the file list was taken from a diff of the two tags' git trees.
The indexes: six new preference keys (`hardware_bitmaps_enabled`,
`focused_poster_trailer_continue_in_details`, `detail_season_posters_enabled`,
`tmdb_use_season_posters`, `trailer_subtitles_enabled`, `rating_source`). The weight is in the
largest files: Compose drag reordering, Plex and Silo media servers, tracking addons, an
audio-based subtitle sync and viewer ratings. `UpstreamSettingsManifest.swift` was regenerated at the
tag (283 keys). The generator's list of synced features now includes `ambient_mode_settings`
(`gen-upstream-settings-manifest.sh:32`), which upstream added to its blob in 96d42a4d7. Our
export already carried a feature it does not know (`SettingsBlob.swift:285`), so the Android app's
ambient settings were never at risk.

The findings that matter are three settings both apps write to the same blob that did not agree,
and two of them are older than the window. No changelog line mentions either of those two.

### Defects of ours, found by reading why they needed a change

| Upstream | Ours |
|---|---|
| **Order same-day upcoming episodes by release time** (b37084be7) | **The setting it sorts under never interoperated.** `continue_watching_sort_mode` took `RECENT`, `ADDED` and `ALPHA` here and `DEFAULT`, `STREAMING_STYLE` and `SPLIT_UPCOMING` there (since July). Each app read the other's value as its own default. Upstream's three modes are now ported exactly (`SettingsModels.swift:552`): `sortTimestamp` brings forward a next-up episode that aired since the show was last watched, within 60 days (`LibraryStore.swift:89`); Streaming Style puts unaired episodes last, soonest first (`:473`); the Separate Upcoming Row splits them out (`:494`, row at `HomeView.swift:326`); same-day episodes are ordered by time (`:509`). Old values are cleared at launch (`LayoutSettingsStore.swift:16`). Recently added and A–Z had no upstream counterpart and are removed. Adaptation: the episode cache keeps a `Date`, so a date-only release is not told apart from midnight UTC. |
| **Restore Follow addons order so the catalog list reorders by addon manifest** (b6ce5a389) | **Catalogue moves did nothing on Home by default.** `follow_addons_order` defaulted on here since d6fdb15 and off upstream at every tag checked. The Catalog Order screen showed the saved order and moved catalogues; Home, following the manifest, ignored them. The default is now off (`LayoutSettingsStore.swift:269`). With following on, the screen lists Home's real order and only collections move (`AddonStore.swift:420`). A collection then steps past a whole addon's run of catalogues, as upstream's `reorderCollectionInDraft` does (`HomeRowOrder.swift:171`, used at `AddonStore.swift:392`). The switch is on the screen itself, as theirs is (`AddonManagerView.swift:330`). The *Implemented* list's "addon catalog ordering" was not true before this. A further quirk: collections were swapped in storage order while being listed pinned first, so a move could change nothing on screen. They now move within the list as shown (`CollectionStore.swift:111`). |
| **Outline width control** (2491dccef) | **Ours was out of their range.** `subtitle_outline_width` took 0–6 in halves here; upstream clamps a whole number to 1–5, and the blob types it `Int`. Clamped on read and write (`PlayerSettingsStore.swift:313`), with the control in the appearance editor too (`SubtitleAppearanceEditorView.swift:184`). A width other than 2 sends mpv text subtitles to the overlay (`SubtitleEngine.swift:150`), and the overlay's outline follows their halved scale (`SubtitleOverlay.swift:239`). |
| **Fall back past an auto-selected source whose debrid result can't be played** (d020e4af7) | **Same defect.** A debrid result that failed to resolve on the source screen ended auto-play there, because the player's fallback only starts once something plays. Now resolved through upstream's loop (`SourceFallback.swift:75`, used at `StreamsView.swift:1191`). The keys tried and the count go to the player, whose fallback continues from them. |
| **Match TorBox alternative-hash cache answers** (89989cf2b) | **Same defect.** TorBox answers an alias hit under the canonical hash; we read it as not cached, so cached-only filtering and auto-play dropped the stream. Their resolution, verbatim (`DebridClient.swift:197`). |
| **Match external episode ratings to the addon's episode order** (e2ecb1c5f) | **Same defect, wider.** TMDB's season N was merged into the addon's season N by episode number. For anime split differently on each side, that filled one episode with another's title, overview, still, air date and rating, not only the rating. Their alignment is ported verbatim (`EpisodeAlignment.swift:32`) and pairs every field (`MetaDetailsViewModel.swift:255`). That reach is wider than upstream's, which aligns ratings only. |
| **Hide talk show guest appearances from filmography** (51ebccc1c) | **Same defect, worse.** Sorted newest first, late-night guest spots led the rail. Their rule: genre 10767 unless the character names a host (`IntegrationClients.swift:686`, applied at `:414`). |
| **Give hero descriptions more time before and after auto-scroll** (87b344693) | **Same values copied in 1.0.67.** 6 s and 4 s now (`AutoScrollingText.swift:24`). |
| **Add confirmation dialog before deleting a plugin repository** (2f58e48e5) | **Same defect** (`PluginsSettingsContent.swift:132`). It also showed that **removing an addon** never asked here, though upstream always has. Now it asks (`AddonManagerView.swift:52`). |
| **Readable empty state title** (05addea18, 9981725ab) | **Same defect.** "Your library is empty" showed when a type filter hid what was saved. Upstream's wording now (`LibraryView.swift:131`). |
| **Keep the playback position when switching source** (520fb67cc) | **Mostly true already, with a gap.** A switch resumed from the saved progress, which can be 5 s old and does not follow a seek back. The live position is now passed (`InPlayerPanel.swift:626`, `Router.swift:158`, read at `PlayerView.swift:2169`). |

### The rest of the window

| Upstream | Ours |
|---|---|
| **Show the Stremio subtitle label** (a15263778, 12c125ef9) | **Ported.** `label` decoded (`StremioClient.swift:385`) and used as the title (`Models.swift:385`, `PlayerChrome.swift:452`), the language staying beneath it. |
| **Keep subtitle colors and positions in the styled overlay** (2c5398e85, eacad43c0) | **Ported.** `\c` / `\1c` colours, reset by `\r`, and all nine `\an` positions (`MpvSubtitleText.swift:55`). Colours are scaled by the HDR dimming and the text opacity (`:80`, `SubtitleEngine.swift:189`) and placed per position (`SubtitleOverlay.swift:164`). The outline is a shadow of the outline colour, so file colours never tint it, as theirs draws it uncoloured. |
| **Movies / Series filter to filmography** (e13bf2275) | **Ported** (`CastDetailView.swift:301`, tabs at `:42`), offered only when both kinds exist. |
| **Keep merged dialogue centered next to side cues** (1768224fb) | **N/A.** ExoPlayer's cue merging; we stack cues rather than merge them. |
| **Draw styled subtitles at the ExoPlayer size on mpv** (eea656fd1) | **Already true here.** One overlay sizes text on every engine (`SubtitleEngine.swift:194`). |
| **Stop resolving every subtitle language on each menu build** (d1b9ba4ce) | **Already true here.** No regex, no sort (`MediaLanguage.swift:106`). |
| **Keep the selected subtitle marked after browsing another language** (baa51c062) | **N/A.** Their language rail; ours is one list. |
| **Let the next episode's auto-selected source fall back too** (b10a11d70) | **Already true here.** The next episode opens the source screen, whose fallback now covers it. |
| **Loading screen during in-player episode search** (ec3863cea) | **N/A.** Our episode panel opens the source screen rather than searching in the player. |
| **Retry once over HTTP/2 after a 403 for streams with proxyHeaders** (2cba17e43) | **Declined, doubt written down.** AVPlayer and AetherEngine negotiate HTTP/2 themselves. mpv's FFmpeg HTTP is 1.1 only (`MPVEngine.swift:233`) and would need a local proxy. Port it the day a report names an mpv 403. |
| **Audio-based subtitle sync fallback** (2defc5246 and ~27 more) | **Declined**, with automatic subtitle sync. ~9,000 lines, an ONNX runtime, a 74 MB speech model and a PCM tap on each engine. |
| **Title and episode ratings and a rating source** (761d18801, 6f9754b46, 6055873d4, c4b07d284, 62888d688) | **Open.** The viewer's own 1–10 rating through Simkl or MDBList, off by default upstream; ~800 lines. `rating_source` is in the manifest. |
| **Season posters in the season tabs** (0a35557e0) | **Open.** Opt-in upstream, both keys off by default; ~250 lines. |
| **Stremio player and library tracking addons** (868e6a4f0, 9c86bb0e0, d1215e03e) | **Open.** Events to addons declaring `player` or `library`, with install consent. Nothing syncs; a tracking addon pulled from the account simply receives nothing here. ~500 lines. |
| **Plex Media Server, Silo, Jellyfin and Emby sign-ins per profile, media-server subtitles** | **Open, with media servers.** Plex ~3,000 and Silo ~3,800 lines on top of Jellyfin/Emby. Their sync goes through `sync_push_media_servers`, not the settings blob. |
| **Decode posters at card size** (0845ea3b7) | **Open, as image downsampling.** Same class: every image is decoded at full size (`RemoteImage.swift:45`). |
| **Hardware image decoding setting** (1ffb58f37) | **N/A.** An Android 11 graphics-memory workaround. |
| **Home trailers** ×6 (continue on details, hero location, expanded posters, hidden hero details, hand-off state, pause under cast) and **subtitles on trailers** ×7 | **N/A.** Trailers hand off to the YouTube app (`TrailerLauncher.swift:6`). |
| **Keep focus on a Continue Watching card that moves to the front** (0042e28e7) | **Already true here.** Cards are keyed by show (`CatalogRowView.swift:185`). |
| **Keep focus in the open sidebar while Home loads** (520a0568f) | **Already true here.** The content is disabled while the sidebar is open (`SidebarScaffold.swift:163`). |
| **Collection editor unsaved-changes dialog** (e5ec2c26c) | **Already true here.** Every edit is written at once (`CollectionManagerView.swift:160`). |
| **Pinned collections locked at the top** (2e384e558), **hide the addon URL on its card** (193e94ef1) | **Already true here.** Pinned collections sit above the catalogues and outside the order; the URL shows only until the manifest loads (`AddonManagerView.swift:275`). |
| **TvReorderList** across catalogs, addons, collections, folders, sources and MDBList providers, with its persistence hardening | **N/A.** Compose drag-and-drop; we move with buttons and write each move synchronously. |
| **Label stream tests by connection count** (9ad4f4f5b) | **N/A.** Strings of the parallel tester, declined with the downloader. |
| **ExoPlayer back buffer and DV7 overrides** (2cd82e788, 362b91140), **mpv-android-lib 0.2.1** | **N/A.** |
| **Updater**: optimized-install warning, stop asking after a cancel | **N/A.** Our update check is a passive line on About. |
| **Hide the keyboard when ambient mode starts** (c91ecb4ff), **ambient settings in the blob** | **N/A while ambient mode is open.** |
| Compose focus and RTL: add-on focus after QR, profile editor, avatar picker, collection GIF toggle, collection import, Classic hero gradient | **N/A.** |
| Arabic, Slovak, Portuguese (Portugal), Turkish, Polish, Hebrew, French server strings | **Declined.** Translation work. |

Still open: tracking addons, viewer ratings, season posters, media servers (now Jellyfin, Emby,
Plex and Silo), image downsampling, the accessibility audit, night mode, ambient mode, and the
card watched badges found in 1.2.0-beta.1.

## Upstream moved a fourteenth time: 1.2.0-beta.3 → 1.2.0-beta.4 (and 1.1.1)

Two tags: `1.1.1` (21 November, stable, three lines, all cherry-picks that beta.4 also carries) and
`1.2.0-beta.4` (24 November), 345 commits and 362 files. Read over the network; the compare API
stops at 300 files, so the file list came from a diff of the two tags' git trees. The indexes:
sixteen new preference keys (fourteen `ass_subtitle_*` and `subtitle_customize_ass`,
`simkl_rewatch_mode`, `simkl_watched_threshold_percent`). The weight is in the largest files: a
built-in Usenet subsystem with a Go engine, Simkl rewatches, and Blu-ray clip playback for ExoPlayer.
`UpstreamSettingsManifest.swift` was regenerated at the tag (299 keys, none retyped). The whole-tree
sweep of keys we never name found nothing outside the window.

The pass ships over several releases: 1.0.69 carries everything below except Simkl rewatches past
their threshold, which follow in 1.0.70 and 1.0.71. The marker moves after the last of them.

One release-note line has no code behind it: **"Implementation of the frosted glass sidepanel, with
ON/OFF toggle"** (@Rasimsson). Their PR #95, "Sidepanel", was closed unmerged and no file in the tag
touches a side panel. Not in the release.

### Defects of ours, found by reading why they needed a change

| Upstream | Ours |
|---|---|
| **Fall back to the next source on VC-1 and tunneled decoder failures** (44549e9a0) | **Same class, and the whole in-player fallback never ran on two engines.** mpv and AetherEngine lift their loading state when they fail, so the cover lifts and their error card can be read. The player took that report for a start: it saved the dead link for reuse, and the fallback and the startup timeout, which only act on a source that has not started, both gave up. Upstream's fallback, ported in 1.2.0-beta.1, had never fired on either engine. The error is now handled first (`PlayerChrome.swift:341`), and a failed engine session's last report is not a start (`SourceFallback.swift:107`, read at `PlayerView.swift:1142`). Keyed by engine session, so a switch to another engine starts afresh. |
| **Restored ASS/SSA sizing** (233dd1f3b) | **Same defect.** Our default, "apply size and position only", is mpv's `scale` mode, which reads `sub-scale`, and our size was a font size. The size never reached a styled track. Now `sub-scale` (`MPVEngine.swift:464`), with the separate style below. |
| **Keep a separate subtitle style for ASS/SSA** (8ce69c2a1), read for its keys | **Two shared keys never meant the same thing.** `subtitle_size` is a 1.0 scale here and a 100 percent there; `subtitle_vertical_offset` is a dp distance here and a −20…50 step there. An Android 100 arrived as a hundredfold scale, our 1.0 reached it as 1%, and offsets moved the line to unrelated heights. The beta.11 row above says these keys "stay out" of the blob: true only for values that are not whole numbers, so the defaults went out as `1` and `0`. Both are now converted (`SettingsBlob.swift:190`), the offset through the height each app's mpv draws the line at (`SubtitleEngine.swift:743`), and a stored percentage is read as one (`PlayerSettingsStore.swift:350`). The sweep for the same mismatch found the three card depth sliders (0–1 here, 0–100 there), converted the same way (`LayoutSettingsStore.swift:241`). Their defaults also differ from upstream's (50/35/40 against 28/10/0); left as they are, see *Still open*. |
| **Match ampersand filename variants** (4b71d71ae) | **Same defect, wider.** Our debrid file pick compared the exact basename, then played the largest file, which in a season pack is the wrong episode; TorBox and Premiumize also ignored the addon's file index. Upstream's whole `selectDebridFile` is ported (`DebridFileSelection.swift:20`): filename, then `&` read as `and` (`:67`), then the requested episode's `SxxEyy` or `NxM`, and nothing when either hint was given and no file answers it. Only a hint-less request falls back to the index and the largest file. The episode comes from the source request (`StreamsView.swift:140`). |
| **Sync the launcher Continue Watching channel when it changes** (02a9afc85) | **Same gap on the Top Shelf.** The snapshot was rewritten on every save but tvOS was never told, so the shelf could show a finished episode until it next read the extension. Now announced, debounced, when the listed titles change (`TopShelfSnapshot.swift:66`). The shelf also used a fixed 90% where Continue Watching uses the watched threshold (`:35`). |
| **A resumable playback row was read as watched from its percentage** (c52e203d2) | **Same defect.** A Simkl playback row is a position the account keeps open; read against the threshold, a row above it dropped out of Continue Watching. It is now held just under the threshold (`RemoteProgressService.swift:310`). |

### The rest of the window

| Upstream | Ours |
|---|---|
| **ASS/SSA style, opt-in** (8ce69c2a1): fourteen keys, a *Customize ASS/SSA* switch in the player | **Ported.** `AssSubtitleStyle` (`SubtitleEngine.swift:702`) and its keys under upstream's names, defaults and ranges (`PlayerSettingsStore.swift:402`). mpv picks the style by the selected track's codec and re-applies on a track change; the override is upstream's: `no` for text, `force` when customised, `scale` when only the size differs from 100% (`MPVEngine.swift:464`). The in-player appearance panel edits whichever style is in effect and offers only the size until *Customize* is on (`PlayerChrome.swift:1462`). Our three-way "Apply to styled subtitles" setting is retired; a chosen scale or force is carried over (`PlayerSettingsStore.swift:20`). |
| **Simkl watched threshold** (0f257bede, 8dd4a352b, 6ec5cff4a, f421e703e) and **`PlayerContentEndPolicy`** (b694bf798) | **Ported.** `simkl_watched_threshold_percent`, 80–100 (`IntegrationSettingsStores.swift:260`), sent on every scrobble as `min_progress` (`IntegrationClients.swift:2636`), or the IntroDB credits marker read five seconds early when there is one (`SimklRewatchPolicy.swift:11`, `PlayerView.swift:1795`). While Simkl is the progress source the local watched bar rises to the same number (`SettingsStore.swift:165`). |
| **Simkl rewatches** (PR #3653, ~120 commits): Off / Ask / Automatic on Pro and VIP accounts, Continue Watching and Details following an open run | **Ported**, recording in 1.0.70 and the rest in 1.0.71. Upstream builds it on a stored copy of the account and our Simkl client kept none, so that came first: the sync engine (`SimklSyncEngine.swift:39`), the run derivation (`SimklRewatchRuns.swift:44`) and a per-profile store (`SimklAccountStore.swift:16`). *Track Rewatches* is under Simkl in Settings, with the upgrade dialog on other plans (`IntegrationsSettingsContent.swift:29`). A finished stop asks for a rewatch under upstream's rules (`SimklRewatchPolicy.swift:136`, sent at `PlayerView.swift:1825`, answer parsed at `IntegrationClients.swift:2708`). Semi-automatic asks before playback (`StreamsView.swift:1186`, prompt at `RootView.swift:153`, answers in `SimklRewatchConsent.swift:14`). Continue Watching follows a run newer than the series' own position (`LibraryStore.swift:411`). A run card's removal closes the run on Simkl (`PosterOptions.swift:412`, body at `SimklRewatchWriter.swift:59`), and its mark advances it optimistically (`SimklAccountStore.swift:74`). In Details, covered episodes get the rewatch badge (`ContentCards.swift:401`) and Play follows the run (`MetaDetailsViewModel.swift:83`). The episode menu adds Mark as rewatched / not rewatched (`EpisodeOptionsPolicy.swift:74`, `EpisodeOptions.swift:247`), and a mark of a repeat travels as a rewatch (`TrackingWriter.swift:235`). Named divergences: Simkl's answer to a rewatch mark shows in the episode menu, which stays open, because the app has no toast; the run is only offered from Continue Watching when this device has the series' episodes cached; the upgrade page is a QR code (`SimklRewatchUpgradeView.swift:6`), since tvOS has no browser; the prompt is a system alert with a *Not now* button standing for upstream's Back; nothing is recorded from external players, which give no progress back; the library mirror is in purgeable Caches with the runs also stored durably; `/sync/playback` stays with `RemoteProgressService` rather than the snapshot; the French strings are ours. **Unverified on hardware**: no Pro or VIP account was available, so it ships on upstream's fixtures. |
| **Blu-ray BDAV/BDMV M2TS over HTTP and ISO, subtitles by audio and LPCM / DTS-HD on clips** (4bd2502d2 and ~15 more) | **Readers N/A; disc images ported differently.** The readers are ExoPlayer DataSources; mpv already plays `.m2ts`. An `.iso` now goes to AetherEngine, which reads disc playlists over HTTP (`PlayerEngineRouting.swift:78`), with upstream's disc titles: offered when there is more than one, the opening title is the feature, an extra plays from its start and never counts as progress, and its end or failure returns to the feature where it was left (`AetherEngineAdapter.swift:522`, `AetherPlayerView.swift:84`, panel at `PlayerChrome.swift:1291`). "Subtitles by audio" is the audio-based sync, declined. |
| **Built-in Usenet** (53dffdd1a and ~60 more): Newznab indexers, NNTP providers, a connection tuner, HUD statistics, phone setup, ranking presets | **Declined**, see *Declined since 0.8.9*. A GPL-3.0 Go engine started as a child process (`UsenetSidecar.kt:475`); tvOS allows no subprocess, Go has no official tvOS target, and the engine's NZB cache needs durable storage tvOS does not give. Over 10,000 lines. Its licence is not the reason: ours is GPL-3.0 and ships for sideloading. |
| **`nzbUrl` streams** (same commit) | **Ported, the part that is not Usenet.** An addon stream carrying only an NZB is recognised (`Models.swift:609`), so its `externalUrl` is never opened and its hash never resolved as a torrent. The row stays unplayable. |
| **Streaming type in the player HUD** (f57709996, 742dfbe29) | **Ported** without the kinds we cannot play (no P2P, no media servers, no Usenet): Cloud, Local, or Direct with its addon (`PlaybackStats.swift:111`). |
| **Format badge for styled subtitles** (4db6cbabd) | **Already true here**, as the format in the track's details line. Their names now, DVB and the `pgssub`/`dvdsub` aliases included (`PlayerEngineSurface.swift:303`). |
| **Render ASS with Laskco's libass fork** (1a1871023) | **Declined.** It replaces the libass inside ExoPlayer's ASS renderer, for faster blur on armeabi-v7a televisions. Ours comes from mpvkit (`fetch-mpv.sh:22`). Revisit if heavy typesetting stutters on an Apple TV HD. |
| **Embedded-subtitle sync faster on TV hardware; embedded subtitles on hosts that reject HTTP/1.1** (2a2c4849f, 80b1b33db, 2ed752298) | **N/A.** Both are inside the automatic subtitle sync's Matroska index loader, declined. |
| **Keep the auto-play cover while a Usenet stream hands off; Usenet settings, tuner, HUD statistics; anime catalogue ids by IMDb id** (de0616228, 170be2eb8) | **N/A with built-in Usenet.** The anime id search feeds the Newznab query only. `StreamRanking` and `StreamFallbackSession` are Usenet-only too (`docs/USENET_SORTING.md` upstream). |
| **Restore the episode being watched after process death** (8c8028085), **keep the playback position when switching source** (f4ce0aa64) | **Already true here.** tvOS relaunches at Home and nothing replays a stale player route (`RootView.swift:144`). The second is a cherry-pick of 520fb67cc, handled in the previous window. |
| **Apply saved hero sources before the first catalogue load** (a0ec0aeae) | **Already true here.** The sources are read from settings on appear (`HomeView.swift:78`). |
| **Simkl: don't retry a daily-quota 429; report a natural end at 100; no start above 80%** (7435aab17, ef1e98c33) | **Already true here.** `IntegrationHTTP` never retries (`IntegrationClients.swift:10`); the start gate is at 80 (`PlayerView.swift:1809`). |
| **Open the audio picker with the remote's audio-track key** (8b6ac91b1, 928244de2) | **N/A.** An Android remote key; the Siri Remote has none (`PlayerRemotePolicy.swift:40`). |
| **Keep the Skip Intro button rounded while it fades** (695a51e9c) | **N/A.** A Compose offscreen-alpha artefact. |
| **Gray Home collection covers on cold loads, focus skipping in the collection editor** (98264d32f, 9f753b3b1, 61e54f7d0, bf210ec51) | **N/A.** Their glow re-requested every cover; we have no glow, and `ImageLoader` merges identical requests (`RemoteImage.swift:19`). The focus bug is Compose's. |
| **Trailers**: folder trailers continue on details, Home visible while details fades in, trailer subtitles on first load, trailer on details from More like this; **smooth scroll to episodes, details background drawn once** | **N/A.** Trailers hand off to the YouTube app (`TrailerLauncher.swift:6`); the rest is Compose performance. |
| **Launcher Continue Watching channel** itself, **Wi-Fi optional**, **CloudStream `.cs3` stub activity** | **N/A.** Android launcher, manifest and plugin host. The Top Shelf counterpart is above. |
| Portuguese, Portuguese (Brazil), Vietnamese, French, Arabic, Polish, Slovak, Hebrew, Hungarian strings | **Declined.** Translation work. |

Still open: a disc title's own chapters
(AetherEngine's `discChapters` are not listed, `AetherEngineAdapter.swift:246`), the card depth
defaults that differ from upstream's, tracking addons, viewer ratings, season posters, media
servers (Jellyfin, Emby, Plex and Silo), image downsampling, the accessibility audit, night mode,
ambient mode, and the card watched badges found in 1.2.0-beta.1.

## Backlog: card watched badges, card depth, season posters (1.0.72)

No upstream window was read; the marker stays at 1.2.0-beta.4. Each item was re-read at that tag
before it was ported.

| Upstream | Ours |
|---|---|
| **Watched badges on poster cards** (`movieWatchedStatus`, `HomeViewModelCatalogPipeline.kt`; open since 1.2.0-beta.1) | **Ported.** The badge existed and no screen fed it: `CatalogRowView.watchedIds` was declared and never passed. A card now reads it itself (`ContentCards.swift:177`) on every surface upstream badges: Home rows, collections, See All, search, Discover, the library, filmographies, More like this. A film, or any one-video type (`HomePosterWatchedTest`'s `youtube`), is watched when its own id is; a series when every aired episode is (`LibraryStore.swift:305`), the rule the poster menu already used and now shares. Adaptation: upstream reads a series' episodes from its Continue Watching pipeline, we read the episodes cached for it, so a series this device never opened has no badge rather than a guessed one. |
| **Card depth** (`CardDepthStyle.kt`, `CardDepthEffect.kt`, `LayoutCardSettings.kt`; the "defaults" line of the previous section) | **A defect, wider than the line said.** Not three defaults but five, and the effect itself: ours darkened the edges and drew a diagonal sheen, upstream's is a 1 dp white rim fading down the card by the coverage value and a white sheen over the top 22%. Two apps read the same synced keys and drew different cards. Ported: the defaults (off; every surface on; 28/10/0) (`CardMetrics.swift:89`), the rim and sheen (`:128`, drawn at `:151`), the episode cards' 12% outline when depth is off (`ContentCards.swift:475`), and the settings: Subtle/Balanced/Bold, Off/Soft/Bright and Top only/Half/Full outline presets, fine-tune over upstream's ranges, the surfaces and Reset to Default (`CardDepthSettingsSection.swift:9`, reset at `LayoutSettingsStore.swift:261`). Adaptation: fine-tune is three steppers under the presets rather than a dialog with a preview poster. A viewer who never touched the setting loses the effect, as an Android viewer never had it. |
| **Season posters in the season tabs** (0a35557e0): `detail_season_posters_enabled`, `tmdb_use_season_posters` | **Ported.** `app_extras.seasonPosters` keyed or in season order, and `seasonPosterByNumber` (`StremioClient.swift:855`); a video's `seasonPoster` or `season_poster_path` (`:848`); TMDB's season posters when that source is on (`MetaDetailsViewModel.swift:272`). The tabs become 2:3 posters 150 dp tall when any season has one, the others showing the series poster (`MetaDetailsViewModel.swift:42`, `SeasonPosterTabs.swift:8`, used at `MetaDetailsView.swift:657`). Both keys off by default (`LayoutSettingsStore.swift:356`, `IntegrationSettingsStores.swift:397`), in Layout and in TMDB settings. Adaptation: TMDB's posters come from the show's season list in one request (`IntegrationClients.swift:639`), where upstream takes each season's from its episode request; same poster, and a season whose episodes number differently from TMDB's still gets it. |
| **A disc title's own chapters** (carried as open since 1.0.69) | **Withdrawn: not an upstream feature.** Upstream's Blu-ray code at 1.2.0-beta.4 (`BlurayPlaylistResolver`, `BlurayClipInfo`, `PlayerRuntimeControllerDiscTitles`) lists no chapters. The line recorded something AetherEngine offers (`discChapters`, `AetherEngineAdapter.swift:246`), on a seek axis that cannot be checked without a disc. Not a parity item. |

Still open: tracking addons, viewer ratings, media servers (Jellyfin, Emby, Plex and Silo), image
downsampling, the accessibility audit, night mode (re-checked: our FFmpeg still carries thirteen
audio filters and no compressor), and ambient mode.

## Upstream moved a fifteenth time: 1.2.0-beta.4 → 1.2.0-beta.5

One tag, `1.2.0-beta.5` (4 December), 297 commits and 421 files. Read over the network; the compare
API stops at 300 files, so the file list came from a diff of the two tags' git trees. The indexes:
four new preference keys (`calendar_view_mode`, `modern_poster_labels_enabled`, `zero_dovi_level5`,
`debrid_format_server_results`). The weight is an episode calendar (~2,900 lines, a sidebar
destination synced through two shared RPCs) and Continue Watching premieres built on it, then
Usenet and RTL work. `UpstreamSettingsManifest.swift` was regenerated at the tag (302 keys, none
retyped). The whole-tree sweep of keys we never name found one new line, `debrid_format_server_results`
(media server results, N/A below); the other 81 are unchanged from the last pass.

Ships whole in 1.0.73.

### Defects of ours, found by reading why they needed a change

| Upstream | Ours |
|---|---|
| **Stale episode resumes hide Next Up** (c894e43c, 70f3522c, 199c12b9) | **Same defect.** A half-watched episode always represented its series on the rail, so E05 abandoned and E06–E08 finished afterwards kept the series on E05, and Next Up never offered E09. Their rule is ported (`NextUpProjection.swift:202`): a resume is stale once an episode was finished after it — any, or with *Next up from furthest episode* only one at or past its position. Applied before the rail's one-row-per-series pass (`LibraryStore.swift:375`). |
| **Keep "show only preferred languages" from hiding every subtitle** (83d26625) | **Same defect, worse.** The player ordered and filtered addon subtitles against the *stored* language, and the default is the `device` placeholder, which matches no track: the preferred-language ranking never applied by default, and with the filter on every track outside the secondary language was hidden. The stored value is now resolved first, `none` and `forced` count as no language (`SettingsStore.swift:270`), and tracks of unknown language pass the filter as upstream's do (`SubtitleEngine.swift:412`). Our guard against filtering with no language at all was already true (`:408`). |
| **Restore Show Chapters from cloud** (#4834) | **Same defect.** `exo_chapters_enabled` sat in our device-local list as it did in theirs, so it never synced. Removed (`SettingsBlob.swift:92`). |
| **Show MPV content warnings after playback starts** (5cd847de) | **Same defect, in part.** Ours waited only for the loading state, and had no shown-once flag, so a source fallback showed the guide again. Now once, after playback has started (`PlayerView.swift:1242`). |
| **Do not blur series artwork given as an episode thumbnail** (d3e3349b) | **Same defect, wider.** Our Next Up card blurred whatever it showed, including the series backdrop drawn for want of a still. Now only a real episode still is blurred, never series artwork handed over as one (`ContentCards.swift:324`). |
| **Use the catalog cursor for Discover pagination** (7fae6331) | **Same defect, in three places.** Discover, Home rows and See All asked for the next page at the count of *unique* items, so a page overlapping the last undercounted the addon's offset and fetched the overlap again. All three now follow the requested skip plus the page size (`DiscoverView.swift:23`, `HomeViewModel.swift:20`, `LibraryView.swift:195`). |
| **Unicode-aware episode title matching** (d13c91b1) | **Same defect.** Episode remapping kept ASCII letters only, so every Hebrew, Cyrillic or Japanese title normalised to nothing and "Pokémon" to "pok mon". Their `normalizeForMatching` is ported (`EpisodeRemap.swift:82`). |
| **Identify Nuvio requests with User-Agent** (ee4196cf), read for its call sites | **A divergence older than the window.** A provider's `fetch` without a User-Agent got `NuvioTV/1.0` here and a browser string upstream — the one the sites providers scrape expect. Now theirs, with the `Nuvio/<version>` token this release adds, and repository requests carry `Nuvio/<version> NuvioTV/1.0` (`PluginRuntime.swift:833`). |
| **Auto-play streams that are nuvio:// links** (216ca300), read for the external-stream path | **A defect the line did not name.** `streamURL()` falls back to `externalUrl` as upstream's `getStreamUrl` does, but every caller of theirs routes an external stream away first and ours did not, so a web-page link could be handed to the player or auto-played. External streams now never resolve to a playback URL (`StreamsView.swift:546`); a `nuvio://` one opens in the app and may be auto-played, a web page is shown unplayable (`Models.swift:665`). |

### The rest of the window

| Upstream | Ours |
|---|---|
| **Episode calendar** (#4945, ~40 commits): month and agenda views, a day panel, premiere and new-season badges, repeated anime episodes once, blur and thumbnails following Continue Watching, Simkl statuses, read-only MDBList lists left out, `calendar_view_mode` | **Ported.** Their policy is verbatim — trim to 62 days back and 60 episodes, refresh three hours after the next episode, retry with backoff to a day, a week for a missing series (`CalendarCore.swift:217`) — as are their targets: recent activity, then the library watching-first and completed-last, dropped and on-hold out, 150 plus any with an episode coming (`CalendarCore.swift:427`). The schedule is the first addon meta with a name (`CalendarStore.swift:186`). Synced through `sync_pull_calendar_series` and `sync_push_calendar_series` with their parameters (`CalendarStore.swift:226`, `:237`); the payloads are pinned by their own contract fixtures in `CalendarTests`, including Postgres's microsecond cursor, which `ISO8601DateFormatter` refuses and which would have made every pull a full one. A sidebar destination (`CalendarView.swift:9`), `calendar_view_mode` stored by name (`LayoutSettingsStore.swift:124`). Adaptations: our sources are the progress table (their progress and watched items are one table here), the local library and the Simkl account's shows (`CalendarSources.swift:25`); MDBList lists are not in our local library, so their exclusion has nothing to act on; the day panel sits under the month grid; the agenda is a row per day; schedules are not held back while the player is open; stored in the purgeable tier, since every row can be refetched or pulled. **Unverified on hardware with a populated account**: the simulator shows the screen and its empty state, the data path is covered by the tests. |
| **Premieres of never-watched library series in Continue Watching** (6ecf6c65) | **Ported** (`CalendarSources.swift:121`, merged at `LibraryStore.swift:399`): S01E01 from seven days ahead when unaired episodes are shown, until sixty days after, dismissible as Next Up is. Clearing the Continue Watching cache checks every schedule again (`AdvancedSettingsContent.swift:77`). |
| **ClearKey DRM from add-on keys, on ExoPlayer and libmpv; the host's keys shared with party guests** (89520996, c32f495e, 3a40ffb1) | **Ported on mpv.** The three shapes, hex or base64url, normalised as theirs (`ClearKeys.swift:13`); FFmpeg's `cenc_decryption_keys` and `decryption_keys` through `demuxer-lavf-o` (`MPVEngine.swift:245`); carried through the request, the reused link and source switches; `clear_keys` in the party stream (`PartyModels.swift:101`). Named divergence: AetherEngine exposes no demuxer options or decryption, so a ClearKey stream goes to mpv, never falls back to another engine (`PlayerEngineRouting.swift:85`) and is never handed to an external player (`StreamsView.swift:1285`). |
| **Watched toggle for series in the details hero** (#4835) | **Ported, with the toggle itself.** Our hero had no watched button at all, for films either — a gap older than the window. Now for films, one-item videos and series with aired main-season episodes (`MetaDetailsView.swift:525`), through the poster menu's marking, moved to `TitleWatchedMarker.swift:8` so both write the same rows. |
| **Optional poster labels for the Modern layout** (564e23b3) | **Ported, and a divergence corrected.** Our Modern layout read `poster_labels_enabled`, on by default; theirs never drew labels and now reads its own key, off by default (`LayoutSettingsStore.swift:131`). *Show labels* edits whichever key the selected layout reads. A Modern viewer who never touched it loses the labels, as an Android viewer never had them. |
| **Age rating, status and ratings in the Classic hero** (d0925c79, 91c72eed) | **Ported** as their outlined badge, the age rating and the localised status split by a hairline, in the meta row both our layouts share (`HomeView.swift:777`). |
| **Load hero catalogs eagerly when they are also home rows** (acfbd4a0) | **Ported** (`HomeViewModel.swift:141`). |
| **Advance to the next season past the episode row edge** (0c757253) | **Ported** (`MetaDetailsView.swift:656`): Right past the last episode, Left past the first, in tab order, a held key crossing once. |
| **Read add-on subtitles served as ZIP; pick the playing episode's from a season pack** (d10939d8, e3df2ce0) | **Ported** (`SubtitleArchive.swift:15`), with no dependency: the central directory read here, DEFLATE through Compression. Their rules: subtitle extensions only, `__MACOSX` skipped, a pack's episode or nothing, otherwise the largest, 8 MB and 256 entries. Adaptation: neither engine reads archives and both fetch subtitle URLs themselves, so the chrome resolves each first (`PlayerChrome.swift:453`); a zipped track on AetherEngine joins as an overlay track, not a native rendition. |
| **Localised runtime units** (aeddda7f) | **Ported** for the runtime we write ourselves, TMDB's (`MetaDetailsViewModel.swift:478`); an addon's runtime is shown as the addon wrote it. |
| **Keep chapters when binging with Play Next Episode** (#4824) | **Already true here.** Their loss comes from an in-place `loadfile replace`; our next episode opens a new player and engine (`PlayerView.swift:2181`). |
| **Preserve pause intent during MPV startup** (46ca03bf) | **Already true here.** Nothing unpauses mpv at load, and `pause` survives `loadfile` (`MPVEngine.swift:309`). |
| **Auto-advance the hero carousel while it has focus** (87544aee) | **N/A**, as recorded in 1.0.59: our hero follows focus and has no carousel (`heroCandidates`, `HomeViewModel.swift:103`, is unused). |
| **Auto-scroll descriptions in expanded Classic cards** (8af1638a) | **N/A.** Our expanded cards carry no description. |
| **Retry playback with a non-browser User-Agent on 428/403** (64bd09ad, bfb71eb6) | **Declined, with the doubt written down.** Upstream's mpv sends a Chrome User-Agent by default, and the fallback exists for servers that refuse it; ours sends libmpv's own, so the main trigger cannot occur. What remains is an addon that sets a browser agent in `proxyHeaders` and a server that refuses it, which would need mpv's HTTP status read from its log. Port it the day a report names it. |
| **Episode ratings straight from SeriesGraph** (5af009b4) | **Re-read; the verdict holds.** The service is still behind the blank build-time `IMDB_RATINGS_API_BASE_URL` (UPSTREAM-PARITY.md, *per-episode rating*). |
| **Opt-in Dolby Vision Level 5 offset zeroing** (`zero_dovi_level5`), MKV Cues read in one go, non-tunneled startup on a placeholder surface, buffering pause, probe through the playback client, honour plugin stream type, MPV hardware decoding to hardware direct, mpv-android-lib 0.2.2 | **N/A.** ExoPlayer's Dolby Vision rewrite and extractors, MediaCodec, and their Android mpv build. |
| **Usenet**: release names, templates for built-in and media server results (`debrid_format_server_results`), namesakes and air dates, mixed indexers, RAR5 recovery records, dead NNTP connections, the notice dialog, the engine on 32-bit Android | **N/A with built-in Usenet and media servers**, declined and open respectively. |
| **Memory-only torrent cache**, nuvio engine 0.1.7 | **N/A.** No torrent engine here. |
| **Complete shared Trakt episode lookups after failures** (dcd6624a) | **N/A.** We share no in-flight episode-mapping requests. |
| Skeleton shimmer, light catalog cards, TvReorderList scrolling, sidebar blur on collapse, rating stars on narrow dialogs, detail meta prefetch, MDBList generated adapters, cached first-frame ratings, personal rating index, details stutter, season tabs in view, upward focus from season posters, the addon-delete crash, list picker on 720p, collection hero video, baseline profiles | **N/A.** Compose layout, focus and performance. |
| Optimized update installs, refreshed plugin repositories and panel pull on foreground, auth diagnostics removed, CI | **N/A.** Android updater, DEX plugins, their diagnostics backend and build. |
| RTL navigation, mirrored scrims and animations, text direction, grapheme initials, Hebrew | **N/A** while we ship English and French. |
| Arabic, French, Greek, Dutch, Slovak, Romanian, Croatian, Hungarian, Italian, Polish, es-419 strings | **Declined.** Translation work. |

Still open: tracking addons, viewer ratings, media servers (Jellyfin, Emby, Plex and Silo), image
downsampling, the accessibility audit, night mode, ambient mode, and the 428/403 User-Agent
fallback for an addon-supplied browser agent.

## Backlog: MDBList rating order and hero ratings, TMDB Collections (1.0.74)

No upstream window was read; the marker stays at 1.2.0-beta.5. Neither item was on the "Still
open" line. The key sweep found them: `mdblist_rating_order`, `mdblist_show_on_hero` and
`tmdb_use_collections` were in the manifest with no verdict in this file and no reader in our tree,
so the Android app's choices under those keys were ignored here. Each was read at 1.2.0-beta.5
before it was ported. The other keys the sweep prints are ExoPlayer, buffer, Dolby Vision, trailer,
parallel-download and ambient keys under verdicts named by feature, or legacy keys routed in
`SettingsBlob.swift`, with one exception, listed at the end.

| Upstream | Ours |
|---|---|
| **Rating order** (`mdblist_rating_order`, `MDBListSettings.kt`, `MDBListRatingsRow.kt`) | **A defect.** Our ratings row used a fixed order of its own (IMDb, TMDB, RT, Audience, Metacritic, Trakt…). Upstream's order is IMDb, Trakt, TMDB, RT, Audience, Letterboxd, Metacritic, MAL, and the viewer can change it. Ported: their default and comma-joined storage (`IntegrationClients.swift:867`, `:903`; `IntegrationSettingsStores.swift:507`), `enabledRatingOrder()` (`:517`), the row's ordering and limit (`IntegrationClients.swift:858`), and their number formatting (`:887`): IMDb, TMDB and Letterboxd always to one decimal, other sources as a whole number when they are one. The detail strip follows the order (`FocusableCard.swift:376`). The order is reordered in settings, where the switches are also listed in it (`IntegrationsSettingsContent.swift:575`). Adaptations: up and down buttons, as for the stream sorter, where upstream moves a row in a drag mode; a coloured label per source where upstream draws its logo. A provider name this app does not know keeps its place through a reorder, so the Android app's list survives one made here. |
| **Source defaults** (`MDBListSettingsDataStore.kt`) | **A defect, found while porting the order.** Trakt, Letterboxd and MyAnimeList defaulted to off here and on upstream (`IntegrationSettingsStores.swift:485`). A viewer who never touched those switches now sees those scores, as an Android viewer always has. |
| **Use Ratings on Hero** (`mdblist_show_on_hero`, `ModernHomeHero.kt`, `HeroCarousel.kt`) | **Ported** (`HomeView.swift:670`, drawn at `:641`): the first three enabled sources with a score replace the IMDb score in the hero's meta row. The Modern hero draws them only while ratings are visible on Home, the Classic hero always, as in upstream. Off by default (`IntegrationSettingsStores.swift:501`), with a switch in MDBList settings (`IntegrationsSettingsContent.swift:567`). The detail page and the hero share one loader that uses the viewer's credential (`MDBListClient.swift:895`). Adaptation: the scores are fetched for the title on the hero when it gets there, where upstream enriches every hero candidate in advance. Our Grid layout has no hero, so there is nothing to draw there. |
| **Collections** (`tmdb_use_collections`, `MetaDetailsViewModel.kt` `loadCollectionAsync`) | **A defect.** The franchise row was ported in 1.0.27 without its switch, so turning it off on Android did not hide it here. Now read where the row is loaded (`MetaDetailsViewModel.swift:437`), on by default (`IntegrationSettingsStores.swift:427`), with a switch in TMDB settings after More like this (`IntegrationsSettingsContent.swift:526`). |

The stale *External players* row and its *Partial* entry, which still said "no skip-segment
forwarding" after 1.0.48 closed it as *Forced*, are corrected above.

Still open: tracking addons, viewer ratings, media servers (Jellyfin, Emby, Plex and Silo), image
downsampling, the accessibility audit, night mode, ambient mode, the 428/403 User-Agent fallback
for an addon-supplied browser agent, and TMDB enrichment on Modern Home (`tmdb_modern_home_enabled`,
off by default upstream; found by this sweep and not yet scoped).

## Backlog: tracking sources, TMDB on the Home hero (1.0.75)

No upstream window was read; the marker stays at 1.2.0-beta.5. The second item was on the last
"Still open" line. The key sweep found the first: `remembered_watch_progress_source` and
`remembered_library_source_mode` had no verdict, and reading why led to the values of the two
keys we do name. Of the sweep's other unverdicted keys, `debrid_stream_badge_rules` is upstream's
legacy migration key (`StreamBadgeSettingsDataStore.kt`, read once and removed), so **N/A**: ours
was always `stream_badge_rules`. `addon_setup_skipped`, `compose_highlighter_enabled`,
`memory_only_vertical_scroll`, `scraper_settings` and `playback_issue_reports_enabled` are
first-run, Compose debug and scrolling, DEX plugin and diagnostics-backend keys, also **N/A**.

| Upstream | Ours |
|---|---|
| **`watch_progress_source` values** (`TraktSettingsDataStore.kt`: `TRAKT, SIMKL, MDBLIST, NUVIO_SYNC`, an unknown value read as `TRAKT`) | **A defect, the costliest kind: one key, different values.** We stored `LOCAL`, a name their enum lacks, so choosing it here switched the Android app to Trakt. Now `NUVIO_SYNC` (`SettingsModels.swift:577`), with a stored `LOCAL` migrated without stamping the settings newer (`IntegrationSettingsStores.swift:157`) and one pushed by an older build still read as Nuvio (`:173`). `library_source_mode` already used their names (`LOCAL, TRAKT, SIMKL, MDBLIST`, `LibraryModels.kt`). The labels are theirs, Nuvio Sync and Nuvio Library (`SettingsModels.swift:598`), in place of our "This device". |
| **Source defaults** (`DEFAULT_WATCH_PROGRESS_SOURCE`, `DEFAULT_LIBRARY_SOURCE_MODE`, both `TRAKT`) | **A defect.** Ours defaulted to the fallback itself, so a viewer signed into Trakt who never chose read Trakt on Android and Nuvio here. Both default to Trakt now (`IntegrationSettingsStores.swift:173`, `:182`); `TrackingSources` already resolved an unconnected account to the fallback. |
| **Remembered sources** (`TrackingSourceController.kt`: `reconcileConnectedProviders`, `selectWatchProgressSource`, `selectLibrarySourceMode`) | **Ported exactly, at the user's choice.** A source whose account is not connected is rewritten to the fallback and remembered; reconnecting restores it, but only over the fallback; a choice made by hand forgets it (`IntegrationSettingsStores.swift:189`, `:201`, `:215`). Run as theirs is, from the tracking settings while they are open, on every change of the connected accounts (`IntegrationsSettingsContent.swift:350`); the pickers choose through it (`:295`). Their `TrackingSourceMemoryTest` cases are ported. Known and accepted: sign-ins are per device, so a device without Trakt rewrites a Trakt choice made on another to the fallback for every device until that one restores it, as between two Android devices. Our readers had kept the choice and resolved it at read time, which pushed nothing; the user chose upstream's bytes over that. |
| **TMDB enrichment of the Home hero** (`tmdb_modern_home_enabled`; `onItemFocusPipeline`, `updateCatalogItemWithTmdb`, `HomeViewModelPresentationPipeline.kt`) | **Ported**, and the switch was the small half: our Home had no TMDB enrichment in any layout. The title on the hero is fetched 220 ms after focus settles (`HomeHeroEnrichment.swift:16`, `:66`, run from `HomeView.swift:45`) whenever TMDB is on, on Modern only with *Enable on Modern Home*, and only when artwork, basic info or details is on (`HomeHeroEnrichment.swift:19`). Their merge (`:28`): backdrop and logo, description and genres, runtime, age rating and status, and the localised title on Modern only, never the poster. The client now carries the localised title and status (`IntegrationClients.swift:307`, `:313`). Off by default (`IntegrationSettingsStores.swift:507`), with the switch in TMDB settings (`IntegrationsSettingsContent.swift:512`). Switching it off shows the catalogue's fields at once (`HomeViewModel.swift:110`). Adaptations: only the hero title is enriched, because our rows draw none of these fields and our Grid has no hero; titles are found by IMDb id, as the detail page finds them, where upstream also resolves `tmdb:` ids; the runtime is written with `RuntimeFormat`. **Unverified on hardware with a TMDB key**: the merge and the gate are covered by tests. |

Still open: tracking addons, viewer ratings, media servers (Jellyfin, Emby, Plex and Silo), image
downsampling, the accessibility audit, night mode, ambient mode, and the 428/403 User-Agent fallback
for an addon-supplied browser agent.

## Backlog: image downsampling (1.0.76)

No upstream window was read; the marker stays at 1.2.0-beta.5. The item was on the last "Still
open" line. Re-checking that line also settled the status table's last *Missing* clause in Detail
and metadata: upstream's per-episode IMDb scores (`ImdbEpisodeRatingsRepository.kt`,
`EpisodeRatingsSection.kt`) come from `SeriesGraphApi`, whose base URL is the build secret
`IMDB_RATINGS_API_BASE_URL`. That is their backend's private contract, so it is **declined** and the
row says so.

| Upstream | Ours |
|---|---|
| **Decode posters at card size** (0845ea3b7: `ContentCard.kt`, `ModernHomeRows.kt`, Coil request sizes) | **Ported.** Every image was decoded at full size, and lazily on the main thread when first drawn (`UIImage(data:)`). Now each `RemoteImage` reports the size it is laid out at (`RemoteImage.swift:229`), and the loader decodes off the main thread at the pixels that size needs for its content mode, never larger than the image (`:96`, `:132`), rounded up to 32 pixels so a frame moving by a point does not decode again (`:21`). The memory cache is keyed on the decoded size (`:60`). The same image at a new size, such as a card expanding on focus, stays on screen until the new decode replaces it (`:243`). Adaptation: Coil is told a size per request; here the view measures its own, which also covers the expanded-card case upstream fixed by hand. |
| **Prefetch keys matching card keys** (same commit, `ModernHomeModels.kt`) | **N/A as written**: our `prefetch` has no caller. It now only warms the disk cache (`RemoteImage.swift:146`), so it cannot decode an image at a size no card uses. |

Seen in the simulator at 4K: posters, the hero backdrop and the hero logo load and draw sharp.
Not measured on an Apple TV HD, where the memory saving matters most.

Still open: tracking addons, viewer ratings, media servers (Jellyfin, Emby, Plex and Silo), the
accessibility audit, night mode, ambient mode, and the 428/403 User-Agent fallback for an
addon-supplied browser agent.

## Backlog: tracking addons (1.0.77)

No upstream window was read; the marker stays at 1.2.0-beta.5. The item was first on the last
"Still open" line. The key sweep at the marker found no key without a verdict: the 55 keys it
prints are all on upstream's device-only list, which `SettingsBlob.swift:84` already mirrors, or
belong to ambient mode (still open) or to the focused trailers (declined in
`UPSTREAM-PARITY.md`). Night mode is still blocked: the bundled libavfilter still has `volume`
and `aresample` and no compressor.

| Upstream | Ours |
|---|---|
| **Player events** (868e6a4f0: `PlayerRuntimeControllerPlaybackEvents.kt`, `emitAddonPlayerEvent`) | **Ported.** `start` when playback runs (`PlayerView.swift:1163`), `pause` on the viewer's pause, `stop` once at every point that already ended our scrobbles: closing, the natural end and the next episode (`:1777`). After a seek, the current state is sent again 700 ms later (`:1270`). Same rule as upstream's, as a value (`AddonEvents.swift:132`): no pause before a start, no repeated action, stop only for a video that was started. Same gate on debrid placeholder clips, durations of 1 to 120,999 ms (`:27`). Adaptations: a seek is recognised as a jump in the reported position, because the seek happens inside the engine and nothing reports it to the screen. A pause caused by AirPods changing route is not reported, as for Simkl and MDBList, because the player resumes it on its own. |
| **Library events** (`LibraryRepositoryImpl.kt`, `withAddonLibraryEvent`) | **Ported.** `libraryAdd` / `libraryRemove` from the three places the viewer toggles the library: the detail page (`MetaDetailsView.swift:520`) and the poster menu, both directly and after the Simkl warning (`PosterOptions.swift:311`, `:424`). Each of these flips the membership, so upstream's before-and-after comparison always finds a change here. |
| **Watched and unwatched events** (`WatchProgressRepositoryImpl.kt`: `markAsCompleted`, `markAsCompletedBatch`, `removeFromHistory`, `removeFromHistoryBatch`) | **Ported.** Manual marks only, from the title marker (`TitleWatchedMarker.swift:35`, `:79`), the episode menu (`EpisodeOptions.swift:291`) and the Continue Watching episode mark (`PosterOptions.swift:380`). A film is sent as the title, and episodes as `videoId` lists of up to 100 (`AddonEvents.swift:60`). As upstream does, anything already in the requested state is left out. The episode id falls back to `<series>:<season>:<episode>`. Adaptation: the type sent is the one on screen, where upstream looks it up in stored history; both are the addon's own type. Removing a title from Continue Watching and "Start from beginning" clear progress, not history, and send nothing, as upstream's `removeProgress` does. |
| **Delivery** (`AddonEventDispatcher.kt`, 9c86bb0e0) | **Ported.** `<base>/<resource>/<type>/<id>/<extra>.json` with the base's query moved to the end, and Java `URLEncoder` encoding with `%20` (`AddonEvents.swift:72`). Recipients are matched by upstream's `supportsResource` rule (`:39`). Each addon gets its own ordered queue, so a slow one delays nobody else (`:217`). Each request is a GET with `Cache-Control: no-cache`, a 10-second timeout and the answer unread (`:251`). Adaptation: the caller passes in the profile's addon list, because the list here belongs to the profile; recipients are still chosen when the event is sent. |
| **Consent on install** (`TrackingAddonConsentController.kt`, `TrackingAddonConsentDialog.kt`, `AddonManagerViewModel.kt`) | **Ported.** An addon declaring `player` or `library` is installed only after the box is ticked (`AddonStore.swift:267`, `TrackingAddonConsent.swift:28`, `TrackingAddonConsentDialog.swift:6`), on the three screens that install: the manager, the configurator and first run (`:107`). Cancelling leaves the typed URL in place and shows no message. A second request answers the first with no. Upstream's English text is used exactly. The account's own addon list installs without asking, as upstream's sync does. |
| **Deep link and QR page consent** (`DeepLinkHandler.kt`; d1215e03e: `AddonWebPage.kt`, `AddonConfigServer.kt`) | **N/A**: we have no addon deep link and no QR addon page. Our QR hand-off only opens an addon's own configuration page. |
| **External player stop** (`ExternalPlaybackTracker.kt`) | **N/A**: a tvOS hand-off returns no position (`ExternalPlayers.swift`), so there is nothing to report. |
| **Media-server ids dropped** (`ServerItemRef.isServerId`) | **N/A**: we have no media servers. |

Pinned by `Tests/BacklogTrackingAddonsTests.swift`, which reuses the literals from upstream's
`AddonEventDispatcherTest.kt`. Not exercised against a live tracking addon, and the consent dialog
was not opened in the simulator.

Still open: viewer ratings, media servers (Jellyfin, Emby, Plex and Silo), the accessibility audit,
night mode, ambient mode, and the 428/403 User-Agent fallback for an addon-supplied browser agent.

## Upstream moved a sixteenth time: 1.2.0-beta.5 → 1.2.0-beta.8

Three tags, `1.2.0-beta.6` (9 December), `1.2.0-beta.7` (16 December) and `1.2.0-beta.8`
(17 December): 449 commits, 262, 332 and 28 files. Read from the tags' git trees, because the
compare API stops at 300 files and beta.7 alone has more. The indexes: four new preference keys
(`show_premieres_in_cw`, `hide_calendar`, `show_library_badge`, `mdblist_watched_threshold_percent`),
all ported; one new column pair on a shared table, `status` and `status_updated_at` on the library
rows. The weight is upstream's Trakt sync rebuilt on a snapshot engine (~3,000 lines), AutoSync and
audio sync (~4,000), RTL subtitle repair (~2,600), frame-rate probing for HLS, Dolby Vision RPU
parsing, Usenet, and the library statuses. `UpstreamSettingsManifest.swift` was regenerated at the
tag (306 keys, none retyped). The whole-tree key sweep printed those four keys and nothing else new.

A key we already named was found to carry other values: see the next-episode threshold below.

Ships whole in 1.0.78.

### Defects of ours, found by reading why they needed a change

| Upstream | Ours |
|---|---|
| **Resume MDBList, Simkl and Trakt playback on the stream's duration** (fe46fd85c, 76a74baef, 1f3291a2a) | **Same defect, much worse.** Trakt and MDBList report only a percentage; we stored it with a nominal 100-second duration, and the player started at `positionSeconds`, so a title left at 45% on another device resumed **45 seconds** in. Simkl episodes did the same, Simkl films resumed on the listed runtime. Those rows are now percent-only (`LibraryStore.swift:21`, set at `RemoteProgressService.swift:265` and the MDBList and Simkl builders): mpv starts at `start=<percent>%`, before the first frame (`MPVEngine.swift:253`); AVPlayer and AetherEngine seek once the stream knows its duration, and nothing is saved until that seek lands (`PlayerView.swift:2351`). The comment claiming the player "resumes from what this device recorded" was false for any row from another device and is corrected. |
| The same rows on the Continue Watching card (`formatContinueWatchingProgressLabel`) | **A second defect of the same rows.** The nominal duration made every Trakt or MDBList card read "Almost done". Such a row now reads "45% watched", upstream's `cw_percent_watched` (`LibraryStore.swift:61`). |
| **Don't write an episode whose Trakt number is unknown** (7ab44b738) | **Same defect.** `traktNumbers` fell back to the addon's numbers when either episode list could not be read, which marks another episode for anime. History writes now go through `traktWriteNumbers` (`EpisodeNumbering.swift:58`) and fail visibly instead (`TrackingWriter.swift:157`). Scrobbles keep the fallback, as upstream's do. |
| **Take series episodes from the next addon when the first has none** (e55557a60) | **Same defect.** The first addon to answer was final, so a series it described without episodes had none. Its page is kept and the next addon's episodes are merged in (`MetaDetailsViewModel.swift:205`, `Models.swift:504`). |
| **Derive imported font ids from file content** (123a1f77a) | **Same defect.** Our ids were random UUIDs, so a synced font choice named a file no other device had. Same UUIDv8 from SHA-256 as theirs (`SubtitleFonts.swift:27`); fonts already imported move to it and keep their old id (`:115`). |
| **Match extensionless filename hints** (ce698fc63, 8c5d303cb) | **Same defect.** A MediaFusion hint without an extension matched nothing, so the link read as expired. Their second rule, after every strict one (`DebridFileSelection.swift:98`). Their first version's lone-video fallback was reverted by them and is not ported. |
| **iTunes source tag read as Italian** (e383a9e53) | **Same defect.** Our language scan lower-cases first, so `iT` became `it`. The case-sensitive tag is removed before (`StreamFilterEngine.swift:207`). |
| **Preserve each plugin provider's logo** (fff4662fc) | **Same defect, half of it.** Streams carried no logo, and a repository section used its first scraper's logo where upstream uses none. Both now as upstream (`StreamsView.swift:417`). |
| **Ignore outro timestamps past the end of the file** (7154bd05f), read for the rule it guards | **A divergence older than the window.** Our next-episode card ignored outros entirely: upstream's `shouldShowNextEpisodeCard` fires at the outro's start when it runs to the end of the file, and at the threshold when something longer than the viewer's window follows. Ported with the guard (`PlayerSettingsStore.swift:824`). Inferred post-credits scenes are left out on series, as `PostCreditsScene` already declines them. |
| **The same next-episode keys, other values** (`next_episode_threshold_percent_v2`, `_minutes_before_end_v2`) | **The costliest kind, found by the outro rule's clamps.** Upstream reads them as floats in half steps, 97–100 (default 99) and 0–3.5 minutes (default 2), and the setting only times the card; "watched" is a fixed 90%. Ours were integers, 50–100 (default 95) and 1–15 minutes, and the same number decided "watched". **Matched exactly, at the user's choice**: half steps in upstream's ranges (`PlayerSettingsStore.swift:654`, stepper at `PlaybackSettingsContent.swift:636`), an `Int` stored by an older build read and clamped; the blob's int conversion removed (`SettingsBlob.swift:188`); "watched" is `WatchedThreshold.standard`, 90%, raised by Simkl's or MDBList's threshold when that is the progress source (`SettingsStore.swift:176`). Viewers who had moved the setting see titles count as watched at 90% from this release. |

### The rest of the window

| Upstream | Ours |
|---|---|
| **Library statuses** (4e62bf5ac, b8e04f28c, d896e6f35, b0b3b9400, ede40f195, 9eef5f865): Watching, Plan to Watch, On Hold, Completed, Dropped on the Nuvio library, synced, filtered, set from watch activity | **Ported.** Their wire values (`LibraryStatus.swift:9`) on `status` and `status_updated_at` (`NuvioSyncService.swift:252`); a row both sides hold keeps the newer stamp, as the server merges (`:201`, rule at `LibraryStatus.swift:128`). The rule moving titles with watch activity is theirs (`:84`), run 1.5 s after progress or the library changes (`RootView.swift:141`, `LibraryStore.swift:713`); a quick add files a title under what its history implies (`:665`). Filter chips for the Nuvio library (`LibraryView.swift:121`); a status picker from the poster menu (`PosterOptions.swift:86`) and by holding the detail page's library button (`MetaDetailsView.swift:464`); no Watching or On Hold for a film. Stored with the durable library identity, so a reclaim keeps them. Pinned by literals from their `SupabaseLibrarySyncContractTest` and `LibraryStatusRulesTest` in `UpstreamBeta8Tests`. Adaptations: the picker applies each press, as our Trakt list picker does, where theirs has a Save button; the status reaches the account at the next sync rather than immediately; no toast. |
| **Leave dropped and paused series of the Nuvio library out of the calendar** (748c5aca4) | **Ported** (`CalendarCore.swift:469`), for targets and premieres. |
| **"In library" badge on posters** (adacacac6, a52660b20, 86208c8e6, c45677c17, cd6051193, c7052924f), `show_library_badge` | **Ported.** A bookmark where the watched check goes, for a title in the selected library source and not watched (`ContentCards.swift:187`): the Nuvio library, Simkl without Dropped, MDBList's watchlist and own lists, Trakt's collection and watchlist (`LibraryBadge.swift:17`). On by default, switch in Layout. The detail page's library button now shows a bookmark too. Adaptation: Trakt counts the two lists our Trakt library shows, not personal lists, and the Trakt and MDBList sets are fetched at most once a minute here because nothing else keeps them. |
| **Tighter premieres and two toggles** (32ddc0a45), `show_premieres_in_cw`, `hide_calendar` | **Ported.** Seven days after airing, not sixty (`CalendarCore.swift:404`); a series counts as started under the id its episode ids carry (`:423`); a premiere already on the rail by name across id namespaces is left out (`LibraryStore.swift:1029`). The two switches (`LayoutSettingsStore.swift:123`, `:132`); Hide Calendar drops the menu entry and leaves the screen if it is open (`SidebarScaffold.swift:49`). Their "ambiguous sibling" ids are N/A: we keep no sibling-id map. |
| **Premiere card descriptions** (d9cd4d40d) | **N/A.** Our Continue Watching cards show no episode description for any card. |
| **MDBList completion threshold** (f343c42b3, da8dc1bc6, 28513839e), `mdblist_watched_threshold_percent` | **Ported.** 80–100, default 80, in MDBList's settings (`IntegrationSettingsStores.swift:414`); sent as `min_progress` on start, pause and stop (`MDBListClient.swift:756`, `PlayerView.swift:1990`), with Simkl's rule for the credits marker; the start guard at that threshold, and no stop for a playback begun past it without a session, which booked a second watch (`:1813`). A paused MDBList row is held under the threshold, never complete on its percentage. Reading the server's `action` answer is N/A: we apply no scrobble receipt locally. |
| **Don't use the show runtime as an MDBList episode's duration** (6ab83f943) | **Already true here.** MDBList rows never carried a runtime. |
| **Prefer the watched addon in Play Next** (30679a2f2, 10f645cc6, b8dee2d9c) | **Ported**, with *Prefer binge group* as their gate (`NextEpisodeSourceMatch.swift:243`, `StreamsView.swift:1115`): its streams first, tried first, the early pick held until it answers but not past the timeout, and never with an instant timeout. |
| **Subtitle toggle by holding the CC button** (b30a033ba, half) | **Ported** (`PlayerChrome.swift:1135`): off with the track remembered, back on to it, the subtitle list when there is nothing to restore. The sync panel, the other half, is declined with AutoSync. |
| **Direct-url addon trailers** (f6f315c52, 3044356ea, 1cfaf29ec, 22252cdfb, 9b5bbb0d0, 3b8e9900e) | **Ported, and the decline of in-app trailers re-read.** The decline rested on YouTube needing the YouTube app; a direct `url` in `meta.trailers` or `trailerStreams` needs none. Parsed (`StremioClient.swift:955`) and played in our player, listed first, nothing saved or reported (`MetaDetailsView.swift:942`); YouTube cards still hand off and still need the app. Adaptation: the hero's Trailer button stays YouTube-only. |
| **Focus the Next Up episode when opening Details** (df4f3317a) | **Ported** (`Router.swift:274`, `MetaDetailsView.swift:734`): from a Continue Watching card, the page opens on that episode's season with the episode focused. |
| **Episodic types `show` and `tvshow`** (0dcdffd53) | **Ported** (`LibraryStatus.swift:79`, read by `isWatchedAsOneItem`). The addon request type is unchanged. |
| **Preload next episode sources before the post-credits skip** (15b444e4d) | **N/A.** Our post-credits handling is films only, and only series have a next episode. |
| **Read Serbian Latin subtitles as windows-1250** (f89c0621c) | **N/A.** Our decoder has no language-keyed charset table to bias; Foundation's detector weighs the buffer. |
| **Guard the exclusion regex** (b7c9c8b84), **sanitise non-ASCII headers** (9a027ee3f) | **Already true / N/A.** We extract no exclusion words and compile with `try?`; the header crash is OkHttp's. |
| **Pass `imdb_id` to MDBList hero ratings** (f30c8ceab) | **Already true here** (`HomeView.swift:693`). |
| **Keep skip buttons visible with animations off** (d2d2f115f) | **Already true here.** Our auto-hide is a timer, not an animation. |
| **Pause screen: each person once in the cast row** (7fa7fbfd5) | **N/A as written; the row itself is an unrecorded gap.** Our pause overlay shows title and clock and has no cast row. Added to *Still open*. |
| **Subtitle sync panel, progressive embedded AutoSync, audio sync improvements** (b30a033ba, 823368ff8 and ~25 more) | **Declined**, with automatic subtitle sync. |
| **Trakt sync on a snapshot engine**, library snapshot on disk, episode mappings kept, stats from the snapshot (b6d0e068f and ~15 more) | **N/A.** Their in-app Trakt projection; our Trakt reads are per screen. |
| **Profile isolation** (~30 commits: watched badges, Continue Watching caches, hero backdrops, tracking source, deletes) | **N/A.** Their in-memory holders outlive a profile switch; ours are rebuilt with the profile (`NuvioApp.swift`, `.id(activeProfileId)`). |
| HLS frame-rate probing, Dolby Vision RPU metadata, redirect pinning, HTTPS 426 retry, BDAV keyframes, DTS-HD, video-only on audio DRM failure, PGS decode of the selected track, external ASS without reload, RTL bracket repair, font line height, libass bumps, TrueHD on armv7 | **N/A.** ExoPlayer, MediaCodec and their libass build. |
| Animated splash, sidebar exit and Modern row fades, hero trailer transitions, LightweightCard, Home recompositions and cold start, D-pad repeat throttles, search field fixes, Chromecast IME, focus fixes, Grid collection folders, catalog order moved to Content & Discovery, baseline profile | **N/A.** Compose layout, focus and performance, the Leanback keyboard, and a settings hub ours does not share. |
| Usenet (per-indexer modes, filters, User-Agents, categories, HUD stats, low-RAM profile), torrent engine 0.1.8 and 0.1.9 | **N/A.** Declined (*Declined since 0.8.9*). |
| Debrid "link expired" on hint miss, first version (ce698fc63 alone) | **Superseded** by 8c5d303cb, ported above. |
| Translations (Arabic, Greek, Spanish, French, Hungarian, Dutch, Polish, Serbian, Slovak, Swedish, Vietnamese, Croatian, Italian, Hebrew, German) | **Declined.** Translation work. |

Unverified on hardware: library statuses against a populated account (the payloads are pinned by
upstream's literals), the badge's Trakt and MDBList sets, and a percent-only resume on AetherEngine.
`testMenuFromAPanelClosesOnlyThePanel` failed during this pass on the tree before it as on the tree
after it (four failures in four runs before, one pass in four after), the known flake.

Still open: viewer ratings, media servers (Jellyfin, Emby, Plex and Silo), the accessibility audit,
night mode, ambient mode, the 428/403 User-Agent fallback for an addon-supplied browser agent, and
the pause screen's cast row (upstream's `PauseOverlay` cast and crew, absent here).

## Upstream moved a seventeenth time: 1.2.0-beta.8 → 1.2.0-beta.9

One tag, `1.2.0-beta.9` (20 December): 94 commits, 132 files, read through the compare API. The
indexes: no new preference key; `UpstreamSettingsManifest.swift` regenerated at the tag (306 keys,
none added, none retyped), and the whole-tree key sweep printed the same set as at beta.8. The
weight is a 2,000-line baseline profile, AutoSync and libass for external ASS (~800), RTL subtitle
repair, Details and Library performance, and translations. Two lines touch what a viewer sees here
and one is a wire change.

Ships whole in 1.0.79.

### Defects of ours, found by reading why they needed a change

| Upstream | Ours |
|---|---|
| **Hide catalogs with unsatisfied required extras** (432f9ff0, 4376416f, fe69ed16), and send the manifest `default` of a required extra, kept when the row pages | **Same defect, three of them.** Home never left a search-only catalog out, which upstream has done since before 0.8.9: it was requested, showed a skeleton, then hid on its error. A required genre was seeded with the **first option**, where upstream and Stremio send the manifest `default` and leave a catalog without one off Home. And `loadMore` sent no extras, so page two of a genre row was the addon's unfiltered catalog; See All did the same from the first page. Now upstream's four rules (`Models.swift:107`, `:117`, `:143`, `:152`), read by Home's catalog list and order (`AddonStore.swift:185`, `:487`, `:525`); the defaults go out on both pages (`HomeViewModel.swift:185`, `:211`) and travel into See All (`Router.swift:190`, `LibraryView.swift:293`). Pinned by the literals of their `CatalogDescriptorExtensionsTest` in `Upstream120Beta9Tests`. Viewers lose a Home row for a catalog that requires a genre and gives no default, as on Stremio; Discover still offers it with its genre picker. Their sync half is N/A: catalog order and enablement are excluded from the blob (`SettingsBlob.swift:108`). |
| **Stop paused playback on background** (9706bbc2, second half) | **Same defect.** Leaving the app paused in the credits reported nothing until the player closed, and a system that ended the suspended app meant no watch. Upstream's `emitBackgroundStopScrobble`: from the 80% bar, the stop goes to the trackers, not the addon (`PlayerView.swift:1832`, called at `:273`). |
| **Keep disabled repos off on refresh** (3b52ba68, one third) | **Same defect, narrower.** A repository whose scrapers the viewer had all switched off got any scraper its manifest added back enabled. Their rule (`PluginStore.swift:243`). The repository toggle was never affected. |

### The rest of the window

| Upstream | Ours |
|---|---|
| **MDBList scrobbles on the v2 endpoints, with the app name** (5192f243) | **Ported.** `/v2/scrobble/{start,pause,stop}` (`MDBListClient.swift:764`), where a pause never records a watch; `app_name` is upstream's `NuvioTV` (`:770`), `app_version` this build's. `/scrobble/clear` stays, as theirs. |
| **Count a repeated MDBList stop as a watch** (9706bbc2, first half) | **Already true in effect.** The 409 is a logged failure here; we apply no scrobble receipt locally for any answer (beta.8's verdict). |
| **Drop paused playback when marking watched** (5dc6a279) | **Already true here.** Their local snapshot kept a resume point MDBList had deleted; marking watched overwrites our local row (`LibraryStore.swift:313`) and the next refresh reads MDBList's playback afresh. |
| **Prune orphaned scrapers, refuse a duplicate Nuvio repository** (3b52ba68, the rest) | **Already true here.** Only scrapers of an installed, enabled repository run (`PluginStore.swift:105`); removal drops a repository's scrapers (`:194`); account sync only adds, through the duplicate check (`:139`). No orphan can arise. |
| **Delay the Details loading skeleton** (3273553e) | **Ported** (`MetaDetailsView.swift:48`, `:67`): 300 ms, then a fade, so a cached title opens without the loading state. |
| **Reuse watchable episodes, cache release dates, Details recompositions, episode-row entry and player return** (2ea5473e, af34229f, 91d7a61b, 8eef3afd, f9ba16e1, b4995a0f, 4d028bf4 and four more) | **N/A.** Compose recomposition and focus mechanics; the Next Up entry itself was ported at beta.8. |
| **Submit recent terms without stealing focus** (9283c08d) | **Already true here.** A recent chip searches in place (`SearchView.swift:148`). |
| **Theme focus ring on stream cards** (0584399e) | **Already true here.** Every palette's `focusRing` (`StreamsView.swift:1597`). |
| **Add-on subtitles doubled after a preference change** (31f7a9ad, first item) | **Already true here.** A preference change re-filters loaded cues and selects no track (`PlayerView.swift:246`). |
| **Watched-series badges across poster actions and profile switches** (5d3e4802) | **N/A.** Their holders; our badge reads the library synchronously and the profile rebuilds the tree. |
| **Continue Watching focus after reorder, Home row focus, Modern collection backdrop, Manage Lists focus** (55b7044c, 6e29d782, 496b966f, 2783184b) | **N/A.** Compose focus stores and hero debounce; SwiftUI focus follows identity. |
| **Jump from a list to Save** (1da569dd) | **N/A.** Our list picker applies each press and has no Save (beta.8's adaptation). |
| External libass ASS AutoSync and render mode, post-play libass, cross-cut AutoSync rejection (9742af69, 5a8a37b8, 2301bc98, b2e12b14, b8183f57, 92384065) | **Declined / N/A.** AutoSync is declined (*Declined since 0.8.9*); the rest is their libass build. |
| Arabic guillemet and tatweel repair (a4896d37) | **N/A**, with beta.8's verdict on their RTL subtitle repair. |
| RTL voice input, calendar, visuals and focused titles (fc636a19, d189a720, e924cd4c, 176f071c) | **N/A.** English and French only. |
| Launch fade, Library sort keys, storage backups, sidebar, browse grid, player image requests, baseline profile | **N/A.** Compose, DataStore and ART performance. |
| Translations (Slovak, Arabic, Italian, Spanish, Japanese, Portuguese, Dutch, Latin American Spanish) | **Declined.** Translation work. |

Unverified on hardware: a v2 scrobble against a live MDBList account, and the background stop
when tvOS ends a suspended app.

Still open: viewer ratings, media servers (Jellyfin, Emby, Plex and Silo), the accessibility audit,
night mode, ambient mode, the 428/403 User-Agent fallback for an addon-supplied browser agent, and
the pause screen's cast row (upstream's `PauseOverlay` cast and crew, absent here).

## Backlog: viewer ratings (1.0.80)

Ported from upstream `1.2.0-beta.9` (`TrackingRatings.kt`, `TraktRatings.kt`, `SimklRatings.kt`,
`MdbListUserRatings.kt`, `MdbListUserRatingDecoder.kt`, `RatingActionButton.kt`, `RatingPanel.kt`,
`RatingStars.kt`). The marker in [UPSTREAM-PARITY.md](UPSTREAM-PARITY.md) stays at `1.2.0-beta.9`.

| Upstream | Ours |
|---|---|
| **`rating_source` preference** (`TraktSettingsDataStore.kt`) | **Ported.** `TrackingSettingsStore.ratingSource` (`IntegrationSettingsStores.swift:188`), stored under `trakt_settings`/`rating_source` (removed when off, matching upstream's bytes in `SettingsBlob`), resolved against connected providers via `AppSettings.effectiveRatingSource` (`SettingsStore.swift:212`), and configured in Settings → Integrations → Sources (`IntegrationsSettingsContent.swift:320`). |
| **Trakt ratings read & write** (`TraktRatings.kt`, `TraktApi.kt`) | **Ported.** `GET /sync/ratings/{movies,shows,episodes}` and `POST /sync/ratings` + `/sync/ratings/remove` (`ViewerRatings.swift:187`, `:531`), with `not_found` and `added` validation. Adaptation: cached in `ViewerRatingsStore` (`ViewerRatings.swift:415`) rather than a durable Trakt snapshot engine; anime episode remapping is not applied. |
| **Simkl ratings read & write** (`SimklRatings.kt`) | **Ported.** Decodes `user_rating`/`user_rated_at` on `SimklSyncEntry` (`SimklSyncModels.swift:172`) and `GET /sync/all-items/`, writes `POST /sync/ratings` and `/sync/ratings/remove` with upstream's bucket rules (`movies`, `anime` on add, `shows` on anime remove) and `not_found` checks (`ViewerRatings.swift:267`). Movies and shows/anime only; episodes excluded. |
| **MDBList user ratings read & write** (`MdbListUserRatings.kt`, `MdbListUserRatingDecoder.kt`) | **Ported.** Paginated `GET /sync/ratings` (`rating_precise` preferred over `rating`, unreadable rows skipped) and `POST /sync/ratings` + `/sync/ratings/remove` using episode IDs when known and nested show/season/episode payloads otherwise (`ViewerRatings.swift:331`). |
| **Details Rate button, rating dialog & episode rating** (`RatingActionButton.kt`, `RatingPanel.kt`, `RatingStars.kt`) | **Ported.** `RatingActionButton` and `RatingDialog` (`RatingDialog.swift:15`, `:53`) on `MetaDetailsView` (`MetaDetailsView.swift:499`) and `EpisodeOptionsPolicy.Action.rateEpisode` (`EpisodeOptionsPolicy.swift:20`, `EpisodeOptions.swift:217`). Adaptation: tvOS focusable 5-star half-step bar using `.onMoveCommand` left/right (1–10) and Select to save. |

Unverified on hardware: live rating reads and writes against Trakt, Simkl and MDBList accounts.

Still open: media servers (Jellyfin, Emby, Plex and Silo), the accessibility audit, night mode,
ambient mode, the 428/403 User-Agent fallback for an addon-supplied browser agent, and the pause
screen's cast row (upstream's `PauseOverlay` cast and crew, absent here).

## Backlog: pause screen cast row (1.0.81)

Ported from upstream `1.2.0-beta.9` (`PauseOverlay.kt`, including commit `7fa7fbfd5` /
`mergePauseCast`). The marker in [UPSTREAM-PARITY.md](UPSTREAM-PARITY.md) stays at `1.2.0-beta.9`.

| Upstream | Ours |
|---|---|
| **Pause overlay logo, year, synopsis and cast row** (`PauseOverlay.kt`) | **Ported.** `PlayerPauseOverlay` (`PlayerStatusOverlay.swift:109`) renders the clearlogo (falling back to title), year and season/episode tag, episode title, 3-line synopsis, and a focusable horizontal cast row of up to 8 chips. `PlayerView.loadPauseMetadata` (`PlayerView.swift:1265`) reads cached addon metadata and enriches cast photos from TMDB when credits enrichment is enabled. |
| **Deduplicated cast & crew** (`mergePauseCast`, 7fa7fbfd5) | **Ported.** `PauseOverlayCast.merge` (`PlayerStatusOverlay.swift:79`), pinned by `PauseOverlayCastTests` (`PauseOverlayCastTests.swift`): merges by `tmdbId` or lowercased name in first-seen order, joins distinct roles with `" / "`, and keeps the first non-blank photo. |
| **In-overlay cast detail card** (`CastDetailView` in `PauseOverlay.kt`) | **Ported.** `PauseCastDetailView` (`PlayerStatusOverlay.swift:247`): selecting a cast chip opens the person's photo, name and role in place, with a Back button and Menu returning to the pause metadata view without leaving playback. |

Unverified on hardware: Siri Remote focus transitions inside `PlayerPauseOverlay` on a physical Apple TV.

Still open: media servers (Jellyfin, Emby, Plex and Silo), the accessibility audit, night mode,
ambient mode, and the 428/403 User-Agent fallback for an addon-supplied browser agent.

## Backlog: media servers — Jellyfin, Emby and Plex (1.0.82)

Ported from upstream `1.2.0-beta.9` (`ServerModels.kt`, `ServerProvider.kt`, `ServerSync.kt`,
`MediaBrowserClient.kt`, `MediaBrowserProvider.kt`, `JellyfinProvider.kt`, `EmbyProvider.kt`,
`PlexAccountClient.kt`, `PlexClient.kt`, `PlexProvider.kt`, `MediaServersSettingsScreen.kt`,
`MediaServerSettingsScreen.kt`, `PlexSignInDialog.kt`). The marker in
[UPSTREAM-PARITY.md](UPSTREAM-PARITY.md) stays at `1.2.0-beta.9`.

| Upstream | Ours |
|---|---|
| **Media server core, `srv1:` item ids, media facts & sync wire shapes** (`ServerModels.kt`, `ServerProvider.kt`, `ServerSync.kt`) | **Ported.** `MediaServerModels.swift` (`ServerItemRef`, `ServerMediaFacts`, `SyncedServer`, `MediaServerSync.merge`), `MediaServerProvider.swift`, and profile-scoped `MediaServerStore.swift` (durable JSON + Keychain token storage, pinned by `MediaServerTests.swift`). |
| **Jellyfin & Emby** (`MediaBrowserClient.kt`, `MediaBrowserProvider.kt`, `JellyfinProvider.kt`, `EmbyProvider.kt`) | **Ported.** `MediaBrowserProvider.swift`: address normalisation, username/password auth, libraries, catalog pages, search, series episodes & cast, PlaybackInfo direct streams + VTT subtitles, `/Sessions/Playing*` progress reporting, and played state writes. |
| **Plex** (`PlexAccountClient.kt`, `PlexClient.kt`, `PlexProvider.kt`, `PlexSignInDialog.kt`) | **Ported.** `PlexProvider.swift`: `plex.tv/link` PIN code sign-in, parallel server discovery with Local/Remote/Relay probing and local IP fallback for DNS rebinding, libraries, metadata/episodes, direct play + external subtitles, `/:/timeline` progress reporting, and scrobble/unscrobble. |
| **Home shelves, Search, Details, Streams matching & Player reporting** | **Ported.** Selected libraries appear on Home (`HomeView.swift:415`), Search queries enabled servers (`SearchView.swift:97`), `srv1:` details resolve directly (`MetaDetailsViewModel.swift:163`), `StreamsView` serves both native `srv1:` items and external-ID/title matches for Stremio titles (`StreamsView.swift:200`, `:1274`), and `PlayerView` reports start/progress/stop (`PlayerView.swift:1798`). |
| **Media Servers Settings UI** (`MediaServersSettingsScreen.kt`, `MediaServerSettingsScreen.kt`) | **Ported.** `MediaServersSettingsContent.swift` under Settings → Media servers (`SettingsView.swift:171`): Jellyfin/Emby sign-in sheet, Plex PIN sign-in & server picker, per-server enable/library/metadata/watch-state management. |
| **Silo provider & background Supabase RPC sync loop** (`Silo*`, `MediaServerSyncService.kt`) | **Still open.** `SyncedServer` merge/wire helpers are in place; wiring the automatic `sync_pull/push_media_servers` background loop and the Silo provider remain open. |

Unverified on hardware: live sign-in, direct playback, and progress reporting against Jellyfin,
Emby, and Plex servers on a physical Apple TV.

Still open: Silo media server provider (and automatic Nuvio-account media-server sync), the
accessibility audit, night mode, ambient mode, and the 428/403 User-Agent fallback for an
addon-supplied browser agent.

## Backlog: media server account sync (1.0.83)

Ported from upstream `1.2.0-beta.9` (`MediaServerSyncService.kt`, `SupabaseMediaServers`). The
marker in [UPSTREAM-PARITY.md](UPSTREAM-PARITY.md) stays at `1.2.0-beta.9`.

| Upstream | Ours |
|---|---|
| **`sync_pull_media_servers` & `sync_push_media_servers`** (`MediaServerSyncService.kt`, `SupabaseModels.kt:245`) | **Ported.** `NuvioSyncService.syncMediaServers` (`NuvioSyncService.swift:410`) pulls `servers_json` per profile, pushes local additions/removals first when a baseline exists (`MediaServerStore.SyncState` persisted in `media-servers-sync.json`), merges via `MediaServerSync.merge`, and cleans up Keychain tokens for servers removed on another device. Triggered on account sync (`RootView.swift:199`, `AccountSettingsContent.swift:280`) and on local server edits (`RootView.swift:188`). |

Unverified on hardware: live media-server pull/push against a signed-in Nuvio account shared with Android TV.

Still open: Silo media server provider, the accessibility audit, night mode, ambient mode, and the
428/403 User-Agent fallback for an addon-supplied browser agent.

## Backlog: Silo media server (1.0.84)

Ported from upstream `1.2.0-beta.9` (`SiloClient.kt`, `SiloModels.kt`, `SiloProvider.kt`,
`SiloPlayback.kt`, `SiloSignInDialog.kt`, `SiloSignInFlow.kt`). The marker in
[UPSTREAM-PARITY.md](UPSTREAM-PARITY.md) stays at `1.2.0-beta.9`.

| Upstream | Ours |
|---|---|
| **Silo `/api/v2` provider** (`SiloClient.kt`, `SiloProvider.kt`, `SiloPlayback.kt`) | **Ported.** `SiloProvider.swift` registered in `MediaServerStore`: server discovery, device-code (`8-digit`) and password sign-in, Silo profiles & PIN verification, libraries, catalog pages, search, series seasons/episodes & cast, `/api/v2/watch` candidates, `/api/v2/playback/start` (protocol v3 + legacy quality fallback) with sidecar subtitles, progress & stop reporting, and `/api/v2/watched` writes. |
| **Silo credential sync wire shape** (`SiloCredential`) | **Ported.** `SiloCredential` (`SiloProvider.swift:56`) encodes the exact snake_case fields (`profile_id`, `profile_token`, `sign_in_id`, `expires_at_ms`, `issued_at_ms`, `synced_at_ms`), pinned by `MediaServerTests.swift`. |
| **Silo sign-in sheet** (`SiloSignInDialog.kt`) | **Ported.** `SiloSignInSheet` in `MediaServersSettingsContent.swift:415` under Settings → Media servers. |

Unverified on hardware: live sign-in, playback, and progress reporting against a Silo v2 server on a physical Apple TV.

## Backlog: per-device audio delay, server stream formatting, VoiceOver, UA fallback, DES/3DES, and 38 languages + RTL (1.0.86)

Ported from upstream `1.2.0-beta.9` (`AudioDelayRouteDataStore.kt`,
`PlayerRuntimeControllerAudioDelayRoutes.kt`, `ServerStreams.kt`, `ServerResultValues.kt`,
`PlayerPlaybackNetworking.kt`, `PlayerRuntimeControllerMpvEvents.kt`, `TextDirectionUtils.kt`,
`ThemeSettingsScreen.kt` locales). The marker in [UPSTREAM-PARITY.md](UPSTREAM-PARITY.md) stays at
`1.2.0-beta.9`.

| Upstream | Ours |
|---|---|
| **Remember audio delay per output device (`remember_audio_delay_per_device`)** (`AudioDelayRouteDataStore.kt`, `PlayerRuntimeControllerAudioDelayRoutes.kt`) | **Ported.** `AudioOutputRoute` + `AudioDelayRouteStore` (`AudioDelayRouteStore.swift:11`, `:61`) key offsets per `AVAudioSession.currentRoute` output (HDMI/eARC vs Bluetooth/AirPlay), device-local in `PlayerSettingsStore.rememberAudioDelayPerDevice` (`PlayerSettingsStore.swift:217`), toggled in `PlaybackSettingsContent.swift:349`, and applied/persisted on playback start, route change (700 ms debounce), and stepper edits in `PlayerChrome.swift:1458`. |
| **Format media-server results with debrid templates (`debrid_format_server_results`)** (`ServerStreams.kt`, `ServerResultValues.kt`) | **Ported.** Synced toggle `DebridSettingsStore.formatServerResults` (`IntegrationSettingsStores.swift:107`, `DebridSettingsContent.swift:61`), `DebridStreamFormatter.renderServerCandidate` / `values(serverCandidate:...)` (`DebridStreamFormatter.swift:81`), wired through `MediaServerStore.streams` (`MediaServerStore.swift:283`, `:339`) and `StreamsView.swift:201`. |
| **Accessibility pass (VoiceOver)** | **Ported.** App-wide VoiceOver labels, values, `.isHeader` / `.isSelected` traits, grouped focusable cards, and live playback announcements across `SettingsView.swift`, `SettingsControls.swift`, `DiscoverView.swift`, `SidebarScaffold.swift`, `FocusableCard.swift`, `ContentCards.swift`, `StreamsView.swift`, `PlayerRailOverlay.swift`, `PlayerChrome.swift`, `SkipSegmentButton.swift`, `InPlayerPanel.swift`, `PlayerStatusOverlay.swift`, `ProfileSelectionView.swift`, and `ProfileViews.swift`. |
| **428/403 non-browser User-Agent fallback** (`PlayerPlaybackNetworking.kt`, `PlayerRuntimeControllerMpvEvents.kt:329`) | **Ported.** `PlaybackUserAgentFallback.swift` extracts `User-Agent` cleanly for mpv's `user-agent` option, parses `HTTP error (\d{3})` from mpv logs, retries once with `NuvioPlayer/1.0` on 428/403 when an addon supplied a `Mozilla/...` UA (`MPVEngine.swift:620`, `:745`), and remembers accepted non-loopback hosts in memory across engines (`MPVEngine.swift:606`, `AetherPlayerView.swift:141`, `PlayerView.swift:2607`). |
| **CryptoJS DES & TripleDES** | **Ported.** `PluginCrypto.des` and `PluginCrypto.tripleDES` (`PluginCrypto.swift:59`, `:83`) via CommonCrypto (`kCCAlgorithmDES` / `kCCAlgorithm3DES`, CBC/ECB, PKCS7/NoPadding, 2-key & 3-key 3DES) wired to `CryptoJS.DES` and `CryptoJS.TripleDES` in `PluginRuntime.swift:380`, `:775`. |
| **38 languages & RTL layout / text direction** (`ThemeSettingsScreen.kt`, `TextDirectionUtils.kt`, `res/values-*/strings.xml`) | **Ported.** All 38 languages shipped under `Resources/*.lproj/Localizable.strings` (1,581 keys each, verified by `Scripts/check-localisation-keys.sh` and `plutil -lint`), `AppLanguage` + `AppLanguagePickerSheet` (`AppLanguage.swift:11`, `SettingsView.swift:536`), `String.isContentRTL` (`TextDirection.swift:10`), root `layoutDirection`/`locale` injection (`NuvioApp.swift:117`), RTL sidebar collapse & glass rail clipping (`SidebarScaffold.swift:241`, `ShellLayout.swift:84`), directional `chevron.forward`/`chevron.backward` symbols, and LTR pinning on playback timeline, PIN keypad, and pairing codes. |

Unverified on hardware: spoken VoiceOver navigation order and physical HDMI-to-AirPods route delay
switching on an Apple TV.

Still open: night mode (blocked on rebuilding FFmpeg/`Libavfilter` with a compressor/limiter) and
ambient mode (deferred).

## Window: 1.2.0-beta.9 → 1.2.0-beta.10 (1.0.87)

Reconciled against `NuvioMedia/NuvioTV` `1.2.0-beta.10` (2026-12-24). Manifest regenerated
(`UpstreamSettingsManifest.swift`, 306 keys across 13 features — no new preference keys).

| Upstream | Ours |
|---|---|
| **Match numbered opening/ending chapters with song titles and longer end credits** (a71cf5c9c) | **Ported.** `ChapterSkipSegments` (`ChapterSkipSegments.swift:12-65`) adds `songSuffix` to `opening`/`ending` patterns and splits `.credits` with `maximumCreditsLength = 900` s (15 min), pinned by `Upstream120Beta10Tests`. |
| **Let a newer Next Up win over an older in-progress episode on Details** (eb3a0901b) | **Ported.** `NextUpAnchor.resolve` (`NextUpProjection.swift:175`) now filters resumable rows through `StaleResume.isActive` against completed entries, called with `fromFurthest: true` in `MetaDetailsViewModel.swift:139`. |
| **Add-on trailer descriptions on trailer cards** (6f3fdde9d) | **Ported.** `MetaTrailer.description` (`Models.swift:244`), mapped in `StremioMapper.trailers` (`StremioClient.swift:955`) including `streamDescriptionsByYtId` and duplicate-title suppression, rendered on `TrailerCard` (`MetaDetailsView.swift:975`). |
| **Send `NuvioTV/<version>` as the User-Agent** (05c239e4d) | **Ported.** `PluginUserAgent.repository` and `PluginUserAgent.runtime` (`PluginRuntime.swift:859`) updated to `NuvioTV/<version>`. |
| **Frame rate matching: interlaced video gets the field rate** (bfed4b4c3, a70dfb6fc) | **Ported.** `DisplayModeMatcher.displayRate(for:isInterlaced:)` (`DisplayModeMatcher.swift:38`) doubles 24.9–30.1 fps interlaced rates (25i → 50 Hz, 29.97i → 59.94 Hz), fed from mpv's `video-frame-info/interlaced` (`MPVEngine.swift:881`). |
| **Keep QR sign-in buttons visible when translations wrap** (5ac9d9446) | **Ported.** Compact vertical rhythm, `dp(188)` QR box, centered multi-line action labels, and LTR-pinned pairing code in `AuthQrSignInView.swift:96-245`. |
| **Prune providers removed from a repository manifest & keep replaced scrapers disabled** (4c0363e3a, c3ebc1733) | **Already true here.** `PluginStore.refresh` (`PluginStore.swift:181`) drops removed scrapers on refresh, and `PluginRepository.enabled` gates the repository independently. |
| **Respect exact Next Up airtimes when unaired episodes are hidden** (9093a0613) | **Already true here.** `VideoDateParser.parse` (`Models.swift:485`) preserves exact ISO-8601 timestamps and midnight UTC for date-only releases, checked directly by `NextUpProjection.hasAired` (`NextUpProjection.swift:32`) with no negative-lookup cache to expire. |
| **Show next episode card after a short credits tail** (71d9ab83c) | **Already true here.** Our `NextEpisodeThreshold.shouldShowCard` (`PlayerSettingsStore.swift:881`) never suppresses the card on a short post-credits tail because series post-credits heuristics are declined (`PostCreditsScene`). |
| **Send only missing episodes when marking a whole show watched** (a8ee766ab) | **Already true here.** `TitleWatchedMarker.markSeries` (`TitleWatchedMarker.swift:36-73`) filters already-matching episodes for tracking addons and sends a single show-level mark to Trakt/Simkl/MDBList. |
| **Keep chosen subtitle when player is rebuilt** (e0d811f73) | **Already true here.** `PlayerChrome` persists every subtitle choice in `TrackPreferenceStore` and restores it in `start()` / `restoreRememberedTracks()` (`PlayerChrome.swift:481`). |
| **Rebuild player when playback stalls with a full buffer** (de22ff830) | **Already true here.** `PlayerRecoveryPolicy` (`PlayerRecoveryPolicy.swift:19`) triggers a bounded engine rebuild after 30 s of buffering regardless of buffer fill. |
| **Honor `Retry-After` on Trakt activity checks & download only changed lists** (c7d91b39d, 401ed015f) | **N/A.** Upstream's background Trakt snapshot poller and list disk cache; our `TraktClient` fetches on demand and `TraktListPicker` opens immediately. |
| **Play add-on trailer streams in folders that follow Modern Home** (96a535725) | **N/A.** Focused-card inline trailer playback is declined on tvOS. |
| **Dolby OMX IDR priming, Amlogic VC-1 decoder, MKV frame rate to MediaCodec** (de4cdb241, caaf7ea78, 311e6e1c2) | **N/A.** Android MediaCodec / vendor OMX hardware decoders. |
| **AutoSync across debrid resumes & multi-cut ASR** (fd643df8f) | **Declined.** Automatic/audio subtitle sync is declined (*Declined since 0.8.9*). |
| **Supporters/contributors page & membership checkout** (06b9245d3) | **Declined.** Monetisation belongs to upstream. |
| **Compose focus/flicker/skeleton/splash SurfaceView fixes** (89ce086e8, 2b72db229, 0512fdd9a, 6fc8a2ff3, d93c1593d, 9334ffaab, 5bc12b39f, 41192ff9e, 071f38cdd, fdfcc3e23) | **N/A.** Compose and Android TV SurfaceView internals. |
| **Slovenian & multi-language XML updates** (f7d3cbf8b, 0681ac3f9, 776b2ad4a) | **N/A.** Maintained independently in `Resources/*.lproj/`. |

Unverified on hardware: interlaced 1080i50/1080i60 `AVDisplayManager` 50/60 Hz switching on a physical Apple TV.

Still open: night mode (blocked on rebuilding FFmpeg/`Libavfilter` with a compressor/limiter) and
ambient mode (deferred).

## Backlog: stable and beta update channels (1.0.88)

Ported from upstream `1.2.0-beta.10` (`UpdateChannel.kt`, `VersionUtils.kt`, `ReleaseSelector.kt`,
`UpdateBannerPolicy.kt`, `UpdatePreferences.kt`, `UpdateChannelSettings.kt`). Notification-only
adaptation for tvOS sideloading. The marker in [UPSTREAM-PARITY.md](UPSTREAM-PARITY.md) stays at
`1.2.0-beta.10`.

| Upstream | Ours |
|---|---|
| **`UpdateChannel`, `SemanticVersion` & `ReleaseSelector`** (`UpdateChannel.kt`, `VersionUtils.kt`, `ReleaseSelector.kt`) | **Ported.** `UpdateChannel` (`.stable` / `.beta`, defaulting to `.beta` on prerelease builds), `SemanticVersion` (SemVer 2.0.0 prerelease ordering plus 2-part compatibility), and `AppUpdateCheck.newest(inGitHubReleases:channel:)` (`AppUpdateCheck.swift:12-265`). Stable reads the canonical AltStore feed (`altstore-source.json`); Beta reads GitHub Releases (including prereleases with an `.ipa` asset) and falls back to the AltStore feed if GitHub cannot be reached, keeping unstable builds out of the shared AltStore feed. |
| **`UpdatePreferences` & `UpdateBannerPolicy`** (`UpdatePreferences.kt`, `UpdateBannerPolicy.kt`) | **Ported.** Device-local `update_channel`, `update_banner_enabled` (default on) and `ignored_release_tag` in `SettingsStore` (`SettingsStore.swift:136-153`), excluded from profile settings sync in `SettingsBlob.isExcluded` (`SettingsBlob.swift:121`), evaluated through `UpdateBannerPolicy.shouldShow` (`AppUpdateCheck.swift:138`). |
| **About settings & launch notification** (`UpdateChannelSettings.kt`, `UpdateBanner.kt`) | **Ported (notifications only).** About screen adds an Updates card with Stable/Beta picker, Automatic update banner toggle, manual Check for updates row, and a Beta badge on prerelease update cards (`SettingsView.swift:922-1091`). `RootView.checkLaunchUpdateIfNeeded` checks once at launch and shows a non-playback alert with *View details* (`router.push(.about)`), *Ignore this version*, and *Not now* (`RootView.swift:48-84`, `:200-217`). Auto-download / auto-install / dex optimisation remain N/A on tvOS. |

Unverified on hardware: live beta prerelease detection against a published GitHub prerelease tag on a physical Apple TV.

Still open: night mode (impossible on AetherEngine's passthrough path; blocked on libmpv by `Libavfilter` lacking a compressor/limiter) and ambient mode (deferred).

## Window: 1.2.0-beta.10 → 1.2.0-beta.11 (1.0.89)

Reconciled against `NuvioMedia/NuvioTV` `1.2.0-beta.11` (2026-12-29): 78 commits, 121 files, read
through the compare API. Manifest regenerated (`UpstreamSettingsManifest.swift`, 309 keys across
13 features — 3 new keys: `home_background_mode`, `detail_background_mode`, `modern_sidebar_glass`).

| Upstream | Ours |
|---|---|
| **Background modes for Home and Details** (`home_background_mode`, `detail_background_mode`, `3d198dc`, `4f06e82`, `a261daf`) | **Ported.** `BackgroundMode` (`SettingsModels.swift:474`), `LayoutSettingsStore.homeBackgroundMode` / `detailBackgroundMode` (`LayoutSettingsStore.swift:109`, `:116`), `ArtworkDominantColor` (upstream's `DOMINANT_BLEND = 0.42`, `MAX_DOMINANT_LUMINANCE = 0.06` linear clamp) and `ArtworkBackdropView` (`ArtworkBackground.swift:10`, `:191`) wired into `ModernHomeContent` (`HomeView.swift:551`), `MetaDetailsView` (`MetaDetailsView.swift:146`), and Layout Settings (`SettingsView.swift:693`, `:870`). Pinned by `Upstream120Beta11Tests`. |
| **Dark or light glass for the modern sidebar** (`modern_sidebar_glass`, `611e638`) | **Ported.** `SidebarGlass` (`SettingsModels.swift:501`), `LayoutSettingsStore.modernSidebarGlass` (`LayoutSettingsStore.swift:55`) coupled to `modern_sidebar_blur_enabled` with upstream's exact two-key read/write rule, rendered in `SidebarScaffold.panelBackground` (`SidebarScaffold.swift:453`) with solid / dark glass / light glass materials, and exposed in Layout → Sidebar (`SettingsView.swift:706`). |
| **Accept manifests whose `behaviorHints` is not an object** (`866933b`) | **Ported (same defect).** `AddonManifestDTO.rawBehaviorHints` (`StremioClient.swift:168`) now decodes through `Failable<AddonBehaviorHintsDTO>?`, returning `nil` for non-object JSON values instead of failing manifest decode. |
| **Translate the trailer type on trailer cards and in the player** (`40c50a1`) | **Ported (same defect).** `TrailerItem.localizedType` (`MetaDetailsView.swift:973`) translates `"Trailer"` case-insensitively through `detail.trailer` for card titles, subtitles, and the in-app trailer player title. |
| **Look up skip times again after a failed request** (`46532eb`) | **Ported (same defect).** `SkipIntroClient` (`IntegrationClients.swift:1594`, `:1963`, `:2184`) now caches confirmed 404 / empty results while leaving transport and 5xx failures uncached across AniSkip, Anime-Skip show lookup, and Simkl redirect/episode lookups. |
| **Stop requesting a failed next page without end** (`2356231`) | **Ported (same defect in Discover).** `DiscoverViewModel.loadMore` (`DiscoverView.swift:139`) now sets `reachedEnd = true` on page failure; `CollectionFolderViewModel.loadMore` (`CollectionFolderView.swift:70`) preserves earlier pages' availability state while `hasMore = false` already halted paging; `HomeViewModel`, `CatalogFullView`, and `CommentsViewModel` already stopped on failure. |
| **Keep Nuvio Sync selected and load its progress** (`834f81e`, `9139fb4`) | **Ported.** `RootSyncObservers` (`RootView.swift:390`) triggers `syncAccount()` immediately when switching watch progress back to Nuvio Sync (`.local`) or library back to Nuvio Library (`.local`); `PreferenceStore` stamps `settingsUpdatedAt` on write so `syncSettings` pushes the new choice rather than overwriting it, and `syncWatchProgress` merges by `updatedAt` without wiping local rows. |
| **Keep the chosen audio track when the player is rebuilt** (`7f76960`) | **Already true here.** Every audio selection is immediately saved to `TrackPreferenceStore` (`PlayerChrome.swift:569`) and restored on `start()` (`PlayerChrome.swift:494`) across engine rebuilds and fallbacks. |
| **Read back the completion bar saved with a progress row** (`c2ce0a6`) | **Already true in effect.** `WatchProgress` stores no per-row threshold snapshot; every completion check reads `AppSettings.watchedThreshold` live for the active progress source (`SettingsStore.swift:202`). |
| **Open the current episode's streams on Back from a playback error** (`b2ba479`, `67d932c`) | **Already true here.** Next episodes open their own `StreamsView` (`PlayerView.swift:2400`) rather than mutating the episode in place on top of an older stream list. |
| **Keep the next profile's plugins when a refresh crosses a profile switch** (`d2f9fc5`) | **Already true here.** Each profile mounts its own `PluginStore` instance (rebuilt on `.id(activeProfileId)` in `NuvioApp.swift:77`) backed by profile-scoped `UserDefaults`. |
| **Keep age rating and language when ratings arrive** (`aef36f3`) | **Already true here.** Hero `mdbListRatings` sits in independent view state (`HomeView.swift:639`) and never overwrites `heroEnrichments`. |
| **Open long running series with less main thread work** (`4c8afa5`) | **Already true here.** TMDB cast is already capped at 30 members (`IntegrationClients.swift:322`) and `VideoDateParser` uses cached ISO/date formatters without per-episode timezone lookups. |
| **Added stored ratings with the first details frame** (`a17aa85`) | **N/A.** Upstream's 12-hour `MdbListRatingsDiskCache`; our `MDBListClient.ratingsCache` (`MDBListClient.swift:31`) is an in-memory actor cache and Details loads ratings asynchronously beside the hero without shifting layout. |
| **Play a video file served at a playlist address** (`0412d73`, `e28c892`) | **N/A.** Upstream's ExoPlayer `HlsParameterSetInitDataSource` buffered `.m3u8` URLs into RAM; mpv and AetherEngine probe streams directly without buffering whole responses, and AVFoundation falls back to mpv on refusal. |
| **Prevented crash when selecting a recent query** (`d0f53cf`), **keep layout titles and descriptions visible on TV** (`ed7a8fb`) | **N/A.** Compose IME cursor-layout crash and Compose `LayoutSelectionScreen` fixed card height (`FirstRunView` scrolls vertically). |
| **DTS-HD MA / DTS:X passthrough in MKV** (`bc88cbf`, `7bd4f2a`), **oversized controls/subtitles after switching to 720p** (`504d81d`) | **N/A.** Android Media3 `MatroskaExtractor`/`DtsUtil` and Android `Display.Mode` DPI scaling (tvOS renders UI in a fixed 1920×1080 logical coordinate space). |
| **Align sparse subtitles to exact cue starts** (`4a719d9`) | **Declined.** Part of automatic subtitle sync (*Declined since 0.8.9*). |
| **Serialize Trakt profile loading** (`88a9b5c`), **Play Store OkHttp / flavor / JVM test / CI / Polish translations** | **N/A / Declined.** Upstream's Trakt snapshot engine, Android Gradle flavors/CI, and translation updates (Polish strings for the new layout options were carried into `Resources/pl.lproj/Localizable.strings`). |

Unverified on hardware: Cinematic and Dominant Color backdrop rendering and Light/Dark sidebar glass contrast on a physical Apple TV.

Still open: night mode (impossible on AetherEngine's passthrough path; blocked on libmpv by `Libavfilter` lacking a compressor/limiter) and ambient mode (deferred).

## Window: 1.2.0-beta.11 → 1.2.0 (stable, 1.0.90)

One tag (`1.2.0`, 2026-12-31): 2 commits, 6 files — Android CI cleanup (`3fddb1848`) and version
bump (`b1033f1ab`). Manifest regenerated at `1.2.0` (`UpstreamSettingsManifest.swift`, 309 keys
across 13 features, none new; whole-tree key sweep unchanged). As with `1.1.0`, the full-cycle
release notes were checked bullet by bullet against our tree, which uncovered one gap left behind
by the `1.0.82` Plex port: Plex Home user selection.

| Upstream | Ours |
|---|---|
| **Android CI cleanup & `versionName` bump** (`3fddb1848`, `b1033f1ab`) | **N/A.** Upstream GitHub Actions scripts and `app/build.gradle.kts`. |
| **Choose a Plex Home user (with optional PIN)** (from the `1.2.0` cycle summary, missed in `1.0.82`; `PlexAccountClient.kt`, `PlexProvider.kt:88`, `PlexSignInFlow.kt`) | **Ported.** `PlexHomeUser`, `PlexAccountClient.homeUsers`, `switchUser` (`/api/v2/home/users/{uuid}/switch` with PIN handling on HTTP 403/422), and `serverFor` (per-user server access token lookup) in `PlexProvider.swift:44-275`; multi-step user & PIN selection in `PlexSignInSheet` (`MediaServersSettingsContent.swift:207-417`), auto-skipping the picker for single unprotected accounts and auto-advancing when one reachable server is found. Pinned by `MediaServerTests.testPlexHomeUsersParsingAndSwitchWireShape`. |

Every other bullet in the `1.2.0` cycle summary was re-verified against our tree: Calendar Agenda/Month, Continue Watching premieres & card actions, Nuvio library statuses, Trakt/Simkl/MDBList ratings, Simkl rewatches, In-Library bookmark badge, Stremio tracking add-ons, Jellyfin/Emby/Plex/Silo + account sync, auto-play fallback, Blu-ray BDAV/BDMV + disc titles, chapter titles, interlaced frame-rate matching, ClearKey, custom subtitle fonts, CC hold toggle, zipped subtitles, Cinematic & Dominant Color backgrounds, Modern sidebar dark/light glass, season posters + cross-season edge jump (`MetaDetailsView.swift:827`), actor filmography Movies/Series filter (`CastDetailView.swift:299`), stream formatting templates on media servers, plugin startup refresh, and 38 languages + RTL are ported; Built-in Usenet, memory-only torrent cache, AutoSync/audio sync, inline YouTube hero trailers, Trakt disk snapshots, and Android MediaCodec/720p/DPI fixes remain declined or N/A.

Unverified on hardware: live Plex Home user switch and PIN prompt against a multi-user Plex Home account on a physical Apple TV.

Still open: night mode (impossible on AetherEngine's passthrough path; blocked on libmpv by `Libavfilter` lacking a compressor/limiter) and ambient mode (deferred).
