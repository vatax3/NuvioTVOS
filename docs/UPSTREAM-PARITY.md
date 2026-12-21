# Upstream parity

Nuvio for Apple TV is a port of [NuvioMedia/NuvioTV](https://github.com/NuvioMedia/NuvioTV), the
Android TV app. This file records how far the port has been reconciled against it.

**Reconciled through: `1.2.0-beta.9` (2026-12-20).**

> The per-release tables below stop at `0.8.9-beta`. Everything after it is reconciled in
> [PARITY-AUDIT.md](PARITY-AUDIT.md), window by window — 0.8.12-beta, 1.0.0 and 1.1.0-beta.2 each
> have a section there with the same three verdicts, as do 1.1.0-beta.5, 1.1.0-beta.7,
> 1.1.0-beta.8, 1.1.0-beta.9, 1.1.0-beta.11, 1.1.0-beta.12, 1.1.0-beta.13, 1.1.0, 1.2.0-beta.1, 1.2.0-beta.3, 1.2.0-beta.4, 1.2.0-beta.5, 1.2.0-beta.8 and 1.2.0-beta.9. The tables were not backfilled because two
> documents answering one question is how a status goes stale, which this project has now had
> happen three times. **This file owns the marker and the pre-0.8.9 history; the audit owns
> everything since.**

That sentence is the whole point of this file, and it is deliberately not "we have the same
features as 0.8.7". A shared version number would claim an equality that cannot exist: roughly a
third of every upstream release is ExoPlayer, Compose or Android TV platform work with no tvOS
counterpart. What is claimed here is narrower and checkable — **every upstream release up to and
including 1.2.0-beta.9 has been read, and each change in it was ported, judged not applicable, or
declined for a stated reason.**

The two version lines are therefore independent. Ours is `1.0.x`; theirs is `1.1.x-beta`. They
ship roughly twice a week from about ten contributors, so a lockstep number would be wrong within
a week of being set, and would force empty releases to keep it true.

## How to bring this forward

1. `gh release list --repo NuvioMedia/NuvioTV` and read every release published after the tag
   named above.
2. **Read from a detached worktree at the tag**, not from the local snapshot. The snapshot sits at
   whatever was last checked out, and reading a newer tag against it shows every intervening change
   as a deletion — which is how one pass in September reported a release window backwards.
3. Put each changelog line into one of the three verdicts: ported, not applicable, or declined.
   Before 0.8.9 those are the tables below; since then they are a section in
   [PARITY-AUDIT.md](PARITY-AUDIT.md).
4. Port what belongs in the first, then move the marker at the top of this file.

A line that is genuinely hard to classify usually belongs in **declined** with the doubt written
down, not in **ported** with an optimistic guess.

See also [FEATURE-AUDIT.md](FEATURE-AUDIT.md), which asks the complementary question: not "have
we kept up with their releases" but "does what we already shipped actually work".

## Ported

| Upstream | Release | Here |
|---|---|---|
| Universal subtitle charset detector | 0.8.5 | [`SubtitleLoader.decodeSubtitleText`](../Sources/Data/SubtitleEngine.swift). Our fallback chain could not have worked: Windows-1252 accepts nearly every byte, so it never failed and everything behind it was unreachable — Cyrillic and Greek tracks became confident mojibake. Now Foundation's detector, with UTF-8 kept in front of it. |
| Simultaneously active unpositioned cues no longer overlap | 0.8.5 | [`SubtitleTrackController.showing`](../Sources/Features/Player/SubtitleOverlay.swift). Ours had the worse form of the same bug: it returned one cue, so the second speaker's line was dropped rather than drawn badly. |
| “Strip SDH subtitles” setting | 0.8.5 | [`SubtitleSDHFilter`](../Sources/Data/SubtitleSDHFilter.swift) for the sidecar tracks Nuvio draws itself, plus mpv's native `sub-filter-sdh` for muxed ones — the same split upstream uses. |
| Refreshed and retain source results in selection | 0.8.5 | [`StreamsViewModel.load(retainingResults:)`](../Sources/Features/Streams/StreamsView.swift). Refreshing blanked the list, which threw away the comparison the refresh was asked for. The chosen addon tab now also survives a refresh. |
| Keep playback running across Bluetooth route changes | 0.8.7 | [`PlaybackAudioSession.observeRouteChanges`](../Sources/Features/Player/PlaybackWakeLock.swift). The session is retaken and playback resumes, attributed by a short window so a deliberate pause is never overridden. |
| Persist library type filter | 0.8.7 | [`LayoutSettingsStore.libraryFilter`](../Sources/Data/LayoutSettingsStore.swift), and the same for the debrid cloud list. |
| Simkl library read and playback lifecycle | pre-0.8.4 | [`SimklClient`](../Sources/Data/IntegrationClients.swift), [`RemoteProgressService`](../Sources/Data/RemoteProgressService.swift) and [`SimklLibraryView`](../Sources/Features/Library/SimklLibraryView.swift): PIN login, all five library states, remote resume points, and start/pause/stop scrobbling. IMDb, TMDB, TVDB and anime-oriented ids are preserved instead of silently excluding non-IMDb shows. Remote list/history mutations and Android's full anime-id reconciliation remain open in the full audit. |
| Incremental catalog discovery and search memory | pre-0.8.4 | [`SearchView`](../Sources/Features/Search/SearchView.swift) and [`DiscoverView`](../Sources/Features/Search/DiscoverView.swift): persisted recent queries, stale-request cancellation, de-duplication, and Stremio `skip` pagination when the focused row reaches the tail. |
| Subtitle mojibake repair | 0.8.8 | [`SubtitleMojibake`](../Sources/Data/SubtitleMojibake.swift). Upstream tabulates the sequences they were sent; this inverts the double encoding, so the Cyrillic, Greek and Japanese cases their table does not carry come out right too. Foundation refuses the five bytes Windows-1252 leaves undefined, in both directions, so the mapping is written out — `E3 81 93` is Japanese `こ`, and a strict encoder declines exactly the text that most needs repairing. |
| Per-episode rating from addon metadata | 0.8.9 | [`Video.addonRating`](../Sources/Domain/Models.swift), preferred over the TMDB score. Their other source — an IMDb service — sits behind a build-time base URL that ships blank, so this is the only episode rating obtainable from public source. |
| Configurable rating visibility | 0.8.7 | [`HomeRatingsVisibility`/`DetailRatingsVisibility`](../Sources/Domain/SettingsModels.swift), including hide-until-watched. **Previously withdrawn in error**: the 1.0.15 audit read a tree older than the tag it named and concluded the keys did not exist. |
| Option to hide Continue Watching | 0.8.7 | [`LayoutSettingsStore.continueWatchingEnabled`](../Sources/Data/LayoutSettingsStore.swift), gated at the rail's source so it also leaves the focus order. |
| Confirm addon deletion, rename an addon | 0.8.8 | Renaming is [`AddonStore.rename`](../Sources/Data/AddonStore.swift), stored on the record so it survives a manifest refetch. The delete confirmation is declined: our remove is a single icon in a settings row, not a swipe. |
| Next Up must not offer unaired or unavailable episodes | 0.8.6 | [`NextUpProjection.hasAired`](../Sources/Data/NextUpProjection.swift). An addon lists a whole season the day the first episode airs, so without the date check every currently-airing series points at an episode that will not play. |
| Never drop a caught-up series when a new episode airs | 0.8.6 | [`CaughtUpSeries`](../Sources/Data/NextUpProjection.swift), ported with its history: upstream removed such a series from the rail the day a new episode aired — the exact moment it becomes interesting again. The badge is what changes, not the row. |
| Bounded player startup/stall recovery | pre-0.8.4 | [`PlayerRecoveryPolicy`](../Sources/Features/Player/PlayerRecoveryPolicy.swift) remounts a failed mpv session or falls back from AVFoundation to mpv without leaving the player, preserving the live playhead. [`MPVEngine`](../Sources/Features/Player/MPVEngine.swift) now reports success only after a decoded video reconfiguration rather than immediately after `loadfile`. |

Found on the way, in no upstream changelog: the byte order mark was never stripped from a
subtitle file, so it became a real `U+FEFF` in front of the first cue number and **the first cue
of every BOM-marked track failed to parse**. Windows editors write one by default.

| Collections: folders of live sources | pre-0.8.4 | The whole feature, ported to upstream's model — [`CollectionModel.swift`](../Sources/Data/CollectionModel.swift), [`CollectionSourceResolver.swift`](../Sources/Data/CollectionSourceResolver.swift), the folder screen and the editor. The shared `collections_json` shape is matched field for field, which also ends the two apps overwriting each other's collections on one account. **Not rendered on tvOS**: `focusGifUrl` and `heroVideoUrl` — a video layer per tile — though both survive a round trip untouched. |
| Home row ordering with collections as first-class rows | pre-0.8.4 | [`HomeRowOrder`](../Sources/Data/HomeRowOrder.swift), a port of `rebuildCatalogOrder` and `normalizeCollectionBoundaries`. Collections appear in Catalog order alongside catalogues and can be placed anywhere between them; `pinToTop` puts one ahead of every catalogue, which is what its label had been promising. |
| First-run setup: experience mode, layout, essential add-ons | pre-0.8.4 | [`FirstRunView`](../Sources/Features/Onboarding/FirstRunView.swift). Upstream's three screens as one screen with three steps, so Back returns to the previous step rather than leaving a half-configured app. |
| Watch progress and library sourced from a tracking account | pre-0.8.4 | [`TrackingSources`](../Sources/Data/TrackingSources.swift) and [`RemoteProgressService`](../Sources/Data/RemoteProgressService.swift), including upstream's *effective source* rule: a preference pointing at an account nobody signed into falls back to this device rather than rendering an empty screen. |
| Next episode from the same release (`bingeGroup`) | pre-0.8.4 | [`StreamFilterEngine.bingeGroupMatch`](../Sources/Data/StreamFilterEngine.swift). Same encode, same audio, same subtitle timing, without reopening the source list. |
| TMDB episode metadata, forced-subtitle selection, instant playback preparation, subtitle picker grouping, default aspect, external-player subtitle hand-off | pre-0.8.4 | Settings that existed here from the start and were read by nothing. See [FEATURE-AUDIT.md](FEATURE-AUDIT.md) §1. |
| Skip-card visibility rules | pre-0.8.4 | [`SkipSegmentVisibility`](../Sources/Features/Player/SkipSegmentVisibility.swift), a port of `SkipIntroVisibilityRules.kt` and the state machine around it: a ten-second auto-hide whose countdown stops while the transport is up, no focus taken from a control row in use, and nothing drawn over an open track panel. Ours had none of it — the card appeared with the interval, took the remote unconditionally, and stayed for the whole opening. **One deliberate divergence**, recorded in the file: upstream keeps the card drawn beside the control row, which their scaffold reserves room for; ours is a floating overlay over a transport that owns its own layout, so it lands across the title. It stands down instead. |
| One overscan margin, not two | pre-0.8.4 | Android draws edge to edge and keeps a single 48dp margin of its own. Here tvOS insets the scene by 80pt *and* every screen added `tvSafeHorizontal` inside that, both for the same reason — a television that crops the picture — so the first poster landed 285pt into a 1920pt screen against Android's 96. The shell and `NuvioScreenBackground` now own the horizontal safe area and the app's token is the only margin. |
| Full-bleed backdrops behind a floating menu | pre-0.8.4 | `\.shellLeadingInset` and [`bleedingLeading`](../Sources/DesignSystem/ShellLayout.swift). Android's shell is a `ModalNavigationDrawer` over full-bleed content; ours lays each destination out *beside* the menu column, which is load-bearing for the leftward move into it and cannot become an overlay without losing that. Only the artwork is given back, by painting rather than by moving, so Home and the detail screen reach the edge of the panel while every focusable frame stays where the focus engine last saw it. |
| Collection folders drive the Modern hero | pre-0.8.4 | `CollectionFolder.heroPreview(in:)`, upstream's `buildCollectionFolderItem`. Moving onto a collection rail left the hero captioning whichever title the cursor had been on last, because a folder is not a media item and nothing reported the move. |

## Not applicable

Android platform internals with nothing to port. Listed so the next pass does not re-examine them.

| Upstream | Release | Why |
|---|---|---|
| ExoPlayer AAR update, tunneled playback, `striphdr10plussei` sync exclusion | 0.8.5 | We decode through AVFoundation and libmpv. |
| DataStore crashes, foreground startup sync decoupling | 0.8.5 | Different persistence and lifecycle entirely. |
| Eliminated infinite launcherx waking loops | 0.8.5 | Android launcher integration. |
| Fingerprint caching for recommendations & preview channels | 0.8.5 | tvOS has Top Shelf, which works nothing like preview channels. |
| Coil memory cache and decoder parallelism for TV | 0.8.6 | Different image pipeline. |
| Disable rgb565 for profile backgrounds | 0.8.7 | No such pixel format in our renderer. |
| Hide update banner during playback | 0.8.5 | We have no in-app updater. |

## Already true here

Behaviour upstream added that this port already had, usually because it was built from the
reference apps rather than from the Android source alone.

| Upstream | Release | Here |
|---|---|---|
| Exit player on back press when skip intro button is hidden | 0.8.5 | [`PlayerExitPolicy`](../Sources/Features/Player/PlayerExitPolicy.swift) never let the skip card absorb Menu. |
| Direct player pause/exit synchronisation | 0.8.5 | Same ordered chain, plus [`PlayerRemotePolicy`](../Sources/Features/Player/PlayerRemotePolicy.swift). |
| Re-focus first stream when new results arrive above | 0.8.5 | Cannot occur here: results are assigned once when the load completes, never streamed in above the focused row. |

## Declined

Not ported, on purpose.

| Upstream | Release | Why |
|---|---|---|
| V1 for supporter perks | 0.8.7 | A product and monetisation decision that belongs to the upstream project, not to a port of it. |
| Support for discovery endpoint | 0.8.5 | Depends on their backend contract. Porting it from a changelog line alone would mean guessing at the protocol, and a wrong guess here fails silently. Revisit with the endpoint documented. |
| Configurable rating visibility | 0.8.7 | Deferred, not refused — a preference with no bug behind it. |
| Hero trailers and focused-poster trailers | pre-0.8.4 | Cannot exist on this platform. Stremio trailers are YouTube ids; tvOS has no WKWebView and AVPlayer cannot resolve a YouTube watch page, which is why the trailer button hands off to the YouTube app — a hand-off whose URL had to be a full watch link rather than `youtube://<id>`, or the app opens on its own home screen. The settings were removed rather than left inert; the `trailer` sync namespace is still round-tripped. |
| Playback issue reports | pre-0.8.4 | The report uploads to Nuvio's own backend, whose contract belongs to the Android project. Same reasoning as the discovery endpoint above. |
| Keep poster art when episode thumbnails are off | 0.8.5 | Same. |
| Redesign episode options overlay | 0.8.7 | Our in-player panels were designed against the iOS and macOS apps and already diverge deliberately. |
| Localization updates | 0.8.5, 0.8.7 | Our strings are our own; `Resources/*.lproj` is not generated from theirs. |

**Watch parties were on this list and are not any more.** Ported in 1.0.48 and made to work in
1.0.49: a Phoenix channel over `URLSessionWebSocketTask` rather than an SDK, upstream's sync
arithmetic ported exactly, and one query parameter — `nuvio_realtime=1` — without which the
backend's edge answers `410 Gone` and nothing connects at all. That parameter is the single most
load-bearing line in the feature and reads like nothing in upstream's source.

1.0.50 then reconciled the rest of it against their implementation end to end. The lesson from
both passes is the same one from two directions, and it belongs with the procedure rather than
with this feature: **a port that talks to somebody else's client is finished when the bytes
match, not when the logic does.** Three broadcast payload shapes and one missing channel event
were enough to make a correct implementation inert, and no test we had could see it.

## Declined since 0.8.9

The same verdict, for the three windows the audit covers. Each is argued at length in
[PARITY-AUDIT.md](PARITY-AUDIT.md); this is the list.

| Upstream | Window | Why |
|---|---|---|
| **TorrServer, and its replacement by their own torrent engine** | 1.0.0, 1.1.0-beta.2 | Not a choice about engines. Upstream ships a native binary and starts it with `ProcessBuilder`; tvOS allows neither a subprocess nor downloaded executable code, so the design cannot be carried across whichever engine is inside it. Debrid is declared a requirement in the README. |
| **The parallel chunked downloader** | 0.8.12-beta, extended since | 1,352 lines whose only product is throughput, shipped **off by default** upstream with a speed tester to justify enabling it. mpv's cache cannot close the gap — a cache smooths variability, it does not raise a per-connection ceiling — so the shape here would be a local proxy. Gated on measuring a real ceiling on hardware, which has not been done. |
| **Post-credits detection extended to series outros** | 1.0.0 | Ported for films and declined for series. Their series route cannot return an explicit `post_credits` mark, so on series the change is a five-second-tail heuristic alone — and almost every episode has more than five seconds of black, a studio card or a next-episode preview after its ending. It would relabel most endings as leading to a scene that is not there. |
| **MDBList's snapshot-and-journal delta engine** | 1.1.0-beta.2 | Most of the thirty-five files: a durable snapshot kept current by an activities watermark, journal replay and a 409 full-resync. It serves their cached-snapshot design; our tracker screens fetch when they appear, so there is no snapshot for a journal to be applied against. Everything a viewer can see *is* ported. |
| **A three-colour custom theme with an on-screen colour picker** | 1.0.0 | The palette is ported; the picker is not. Choosing a hue with a D-pad is slow and imprecise, and is the reason such controls go untouched. The hex goes to a phone through `LocalConfigServer` instead, and the other two colours are derived — which is the relationship the seven presets already have. |
| **A transparent letterbox for true black HDR bars** | 1.1.0-beta.5 | Carried as *unverified* since 1.0.0 and now settled: upstream's own implementation excludes the mpv engine. It works by letting an ExoPlayer SurfaceView punch through the window background; ours is an mpv Metal layer over a window tvOS paints, so there is nothing to punch through to. |
| **Automatic subtitle sync** | 1.1.0-beta.5, settled at beta.7 | ~7,800 lines, and the blocking question is now **answered by upstream's own code rather than still open**. It aligns an addon subtitle against the *embedded* track's timeline, and our doubt was whether mpv could hand out a muxed track's cues as text. Upstream shipped auto-sync on their mpv engine in 1.1.0-beta.7 and their comment states it plainly: *"mpv exposes no embedded subtitle timing while it plays, so only the container's own subtitle index can serve as the reference."* They pass `allowLiveReference = false` and demux the remote container themselves with their ExoPlayer extractors. So the cost here is our own MKV/MP4 subtitle-index demuxer over range requests, not an mpv property we had missed. The retiming half (`AutoSyncSubtitleTextRetimer`) is small and would transfer; the reference half is the 7,800 lines. |
| **Media servers (Jellyfin / Emby)** | 1.1.0-beta.7 | Open, not declined. ~2,700 lines, experimental upstream, and nothing on tvOS blocks it — it is HTTP. It is a whole second source type beside the Stremio addons: catalogues, library, streams and watch state. Deferred as a lot of its own. |
| **Ambient mode** | 1.1.0-beta.6 | A poster slideshow while the app is idle. Open with a real doubt attached: tvOS hands the screen to the system screensaver after the viewer's own delay, so an in-app slideshow competes with Aerial rather than replacing it. |
| **Stable and beta update channels** | 1.0.0 | Blocked rather than refused: our updater reads the sideloading feed, and the feed has one channel. Needs a second feed or a flag in the existing one before the setting could mean anything. |
| **RTL layout and text direction** (~20 commits) | 1.1.0-beta.2 | N/A while the app ships English and French. Becomes real the day a right-to-left table is added. |
| **Their localisation updates** | every window | Same as above: our strings are our own. The gap that remains is *languages* — two against thirty-six — which is translation work, not engineering. |
| **Supporter perks** | 0.8.7 | Monetisation belongs to the upstream project. |
| **Night mode (audio compression)** | 1.1.0-beta.10 | Not a judgement on the feature: our libmpv's libavfilter ships thirteen audio filters and no compressor or limiter. Needs a rebuilt FFmpeg. |
| **Preferred plugin provider first on next episode** | 1.1.0-beta.10 | A latency gain for their in-player plugin-only prefetch; our next episode goes through the full streams screen. |
| **Persisting the subtitle delay per video and the speed per title** | 1.1.0-beta.12 | Part of their track memory, which is ported; these two are not. A delay corrects one release against one subtitle file, so it is deliberately not kept here. Their entries ride the shared settings blob untouched, so the Android app keeps them. |
| **Using the audio clock when mpv's video time drops to 0** | 1.2.0-beta.1 | An `h264_mediacodec` artefact on HLS packets without a PTS. Our mpv decodes with VideoToolbox or FFmpeg and nothing shows the symptom here; port it the day a report does. |
| **Retrying a 403 over HTTP/2 for streams with proxy headers** | 1.2.0-beta.3 | Only mpv needs it: AVPlayer and AetherEngine negotiate HTTP/2 themselves, and mpv's FFmpeg HTTP client is 1.1 only, so it would take a local proxy. Port it the day a report names an mpv 403. |
| **Audio-based subtitle sync** | 1.2.0-beta.3 | The fallback to automatic subtitle sync: ~9,000 lines, an ONNX runtime, a 74 MB speech model and a PCM tap on each of our three engines. Declined with the sync it falls back from. |
| **Built-in Usenet** | 1.2.0-beta.4 | Not a judgement on the feature, and not its GPL-3.0 licence, which ours shares. Upstream starts a Go engine as a child process; tvOS allows no subprocess, Go has no official tvOS target, and the engine's NZB cache needs durable storage tvOS does not give. Over 10,000 lines with the indexer and provider screens. An addon's `nzbUrl` stream is recognised and left unplayable rather than opened as something else. |
| **Laskco's libass fork** | 1.2.0-beta.4 | It replaces the libass inside ExoPlayer's ASS renderer for armeabi-v7a televisions. Ours is mpvkit's; revisit if heavy typesetting stutters on an Apple TV HD. |
| **Retrying playback with a non-browser User-Agent on 428/403** | 1.2.0-beta.5 | Upstream's mpv sends a Chrome agent by default and the retry exists for servers that refuse it; ours sends libmpv's own, so only an addon-supplied browser agent could trigger it, which would need mpv's HTTP status read from its log. Port it the day a report names it. |
| **Per-episode IMDb scores on the ratings tab** | backlog, 1.0.76 | Their backend's private contract: `SeriesGraphApi` reads `api/shows/{tmdbId}/season-ratings` from a base URL kept as a build secret (`IMDB_RATINGS_API_BASE_URL`). Our episode ratings come from TMDB and the addon's metadata. |
| **Subtitle sync panel** | 1.2.0-beta.7 | The panel shows and steers AutoSync's match for a subtitle; with AutoSync declined it has nothing to show. The long-press subtitle toggle that shipped beside it is ported. |
| **Their accessibility pass** | 1.1.0-beta.9 | Not refused: deferred to an audit of its own. Ours has about sixteen VoiceOver labels and no announcements, so their fixes (duplicate descriptions, merged overlays) answer problems one step past where we are. |
