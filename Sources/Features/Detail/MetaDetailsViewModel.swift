import SwiftUI
import Observation

/// Port of `MetaDetailsViewModel` — resolves the meta across every addon that claims the id,
/// then keeps season/episode selection for the episodes section.
@Observable
@MainActor
final class MetaDetailsViewModel {
    private(set) var meta: Meta?
    private(set) var isLoading = true
    private(set) var error: String?
    private(set) var moreLikeThis: [MetaPreview] = []
    /// The other films in this one's franchise, when TMDB places it in one.
    private(set) var collection: (name: String, items: [MetaPreview])?
    private(set) var ratings: MDBListRatings?
    private(set) var enrichment: TMDBClient.Enrichment?

    var selectedSeason: Int = 1

    /// Seasons already filled in from TMDB, so switching back and forth does not refetch.
    private var episodeEnrichedSeasons: Set<Int> = []
    /// TMDB's seasons and episode counts, asked once per page.
    private var tmdbSeasonCounts: [Int: Int]?
    /// Every TMDB season, fetched once, only when the addon numbers seasons differently.
    private var allSeasonDetails: [TMDBClient.EpisodeDetail]?
    /// TMDB's poster per season, when `tmdb_use_season_posters` is on.
    private(set) var tmdbSeasonPosters: [Int: String] = [:]

    private let client: StremioClient

    init(client: StremioClient = .shared) {
        self.client = client
    }

    var seasons: [Int] { meta?.seasons ?? [] }

    /// Port of `resolveSeasonPosters` and the `SeasonPosterTabsStyle` built from it
    /// (`EpisodesSection.kt` / `MetaDetailsScreen.kt`, 1.2.0-beta.4). A season's poster is TMDB's
    /// when that source is on, else the first of its videos' `seasonPoster`, else
    /// `app_extras.seasonPosters`. Nil — text tabs — unless at least one season has one; a season
    /// without one shows the series poster, and a placeholder when there is none either.
    nonisolated static func seasonPosterTabs(seasons: [Int], meta: Meta, tmdb: [Int: String]) -> [Int: String?]? {
        var found: [Int: String] = [:]
        for season in seasons {
            let poster = tmdb[season]?.nilIfBlank
                ?? meta.videos.first { $0.season == season && $0.seasonPoster?.nilIfBlank != nil }?.seasonPoster
                ?? meta.seasonPosters?[season]?.nilIfBlank
            if let poster { found[season] = poster }
        }
        guard !found.isEmpty else { return nil }
        return Dictionary(uniqueKeysWithValues: seasons.map { ($0, found[$0] ?? meta.poster) })
    }

    /// Which season the picker should open on, given the episode the viewer is up to.
    ///
    /// Pure and static so the rule is testable without a store: the season of the episode *Play*
    /// would resume, when the series actually lists that season, and otherwise the first one —
    /// which is what the screen did unconditionally, and why a viewer deep into season four was
    /// handed S1E1 every time they opened it.
    nonisolated static func openingSeason(resuming video: Video?, in seasons: [Int]) -> Int? {
        guard let season = video?.season, seasons.contains(season) else { return seasons.first }
        return season
    }

    var episodes: [Video] {
        meta?.episodes(inSeason: selectedSeason) ?? []
    }

    /// The episode that follows `video` in release order, across season boundaries.
    func episodeAfter(_ video: Video) -> Video? {
        guard let meta else { return nil }
        let ordered = meta.watchableEpisodes().sorted {
            ($0.season ?? 0, $0.episode ?? 0) < ($1.season ?? 0, $1.episode ?? 0)
        }
        guard let index = ordered.firstIndex(where: { $0.id == video.id }),
              ordered.indices.contains(index + 1) else { return nil }
        return ordered[index + 1]
    }

    /// The episode a Play button should resume, mirroring `nextUp` on Android: first
    /// unwatched aired episode, else the first episode.
    /// Which episode the Play button resumes on.
    ///
    /// `fromFurthest` is the `next_up_from_furthest_episode` preference: on, Next Up follows
    /// the deepest episode the viewer has touched (so a rewatch of an early episode does not
    /// drag the series backwards); off, it is simply the first unwatched one in order.
    func nextUpEpisode(
        library: LibraryStore,
        threshold: Double,
        fromFurthest: Bool = true,
        includeUnaired: Bool = false
    ) -> Video? {
        guard let meta, meta.type == .series else { return nil }
        let watchable = meta.watchableEpisodes(includeUnaired: includeUnaired)
            .sorted { ($0.season ?? 0, $0.episode ?? 0) < ($1.season ?? 0, $1.episode ?? 0) }
        guard !watchable.isEmpty else { return nil }

        func isWatched(_ video: Video) -> Bool {
            library.isWatched(videoId: video.id, threshold: threshold)
        }

        // Upstream's run override (`RewatchRunEpisodeSelection`, 1.2.0-beta.4): with a Simkl rewatch
        // run open, Play offers the run's next step rather than the canonical position, which Simkl
        // never moves. The step's own resume point is kept, since the button resumes the episode.
        if let run = library.rewatchRuns.first(where: { $0.matches(meta.id) || $0.matches(meta.imdbId) }) {
            let numbers: (Video) -> (season: Int, episode: Int)? = { video in
                guard let season = video.season, let episode = video.episode else { return nil }
                return (season, episode)
            }
            let step = SimklRewatchRuns.episode(after: (run.seasonNumber, run.episodeNumber), in: watchable, numbers: numbers)
            let latest = watchable
                .compactMap { video in library.progress(forVideoId: video.id).map { (video, $0) } }
                .filter { $0.1.isFinished(threshold: threshold) }
                .max { $0.1.updatedAt < $1.1.updatedAt }
            let action = SimklRewatchRuns.playAction(
                run: run,
                expectedNext: step.flatMap(numbers),
                latestMark: latest.flatMap { numbers($0.0) },
                latestMarkedAt: latest?.1.updatedAt ?? .distantPast
            )
            switch action {
            case .keep:
                if let step { return step }
            case .advance:
                if let mark = latest.flatMap({ numbers($0.0) }),
                   let after = SimklRewatchRuns.episode(after: mark, in: watchable, numbers: numbers) {
                    return after
                }
            case .reject:
                break
            }
        }

        if fromFurthest {
            // Anchor on the last episode with any recorded progress — unless something is still
            // in progress and at least as recent, which outranks it. See `NextUpAnchor`.
            let entries = watchable.compactMap { library.progress(forVideoId: $0.id) }
            let furthest = watchable.last { library.progress(forVideoId: $0.id) != nil }
            let anchor = NextUpAnchor.resolve(
                furthest: furthest.flatMap { library.progress(forVideoId: $0.id) },
                entries: entries,
                threshold: threshold,
                fromFurthest: true
            )
            if let anchor, let index = watchable.firstIndex(where: { $0.id == anchor.videoId }) {
                if !isWatched(watchable[index]) { return watchable[index] }
                let next = watchable.index(after: index)
                return next < watchable.count ? watchable[next] : watchable[index]
            }
        }
        return watchable.first { !isWatched($0) } ?? watchable.first
    }

    func load(
        request: DetailRequest,
        addonStore: AddonStore,
        settings: AppSettings,
        mediaServers: MediaServerStore? = nil
    ) async {
        isLoading = true
        error = nil
        defer { isLoading = false }

        // Personal media server items (`srv1:<connectionId>:<itemId>`).
        if ServerItemRef.isServerId(request.itemId), let mediaServers {
            do {
                let details = try await mediaServers.details(for: request.itemId)
                meta = details.meta
                selectedSeason = details.meta.seasons.first ?? 1
                return
            } catch {
                self.error = error.localizedDescription
                return
            }
        }

        // Rows sourced from TMDB (recommendations, cast credits, network browse) carry a
        // `tmdb:<id>` id, which no Stremio addon can answer. Trade it for the IMDb id first.
        var request = request
        if let tmdbId = request.tmdbId {
            guard let imdbId = await TMDBClient.shared.imdbId(
                tmdbId: tmdbId,
                type: ContentType.from(request.itemType),
                apiKey: settings.tmdb.apiKey
            ) else {
                error = settings.tmdb.apiKey.isEmpty
                    ? L10n.text("detail.needs_tmdb", fallback: "This title came from TMDB — add a TMDB API key in Metadata settings to open it.")
                    : "TMDB has no IMDb id for this title, so no addon can describe it."
                return
            }
            request.itemId = imdbId
            request.addonBaseUrl = nil
        }

        // Prefer the addon the item came from, then any other addon advertising `meta`
        // for this id — this is what makes third-party catalogs resolve through Cinemeta.
        //
        // `prefer_external_meta_addon_detail` inverts that: a dedicated metadata addon is
        // asked first, and the catalog's own addon becomes the fallback. Viewers use this when
        // their catalog addon returns thinner metadata than Cinemeta does.
        let sourceAddon = request.addonBaseUrl.flatMap { addonStore.addon(withBaseUrl: $0) }
        let others = addonStore.addonsProviding(
            resource: "meta", type: request.itemType, id: request.itemId
        ).filter { $0.baseUrl != sourceAddon?.baseUrl }

        var candidates: [Addon] = []
        if settings.layout.preferExternalMetaAddonDetail {
            candidates = others
            if let sourceAddon { candidates.append(sourceAddon) }
        } else {
            if let sourceAddon { candidates.append(sourceAddon) }
            candidates.append(contentsOf: others)
        }

        guard !candidates.isEmpty else {
            error = L10n.text("detail.no_addon", fallback: "No installed addon can describe this title.")
            return
        }

        // A series whose addon answers with no episodes keeps that addon's page and takes the
        // episodes of the next addon that has some (upstream e55557a60). Before, the first answer
        // was final and such a series showed no episodes at all.
        let isSeries = request.itemType.lowercased() == "series"
        var withoutEpisodes: Meta?
        for addon in candidates {
            guard let fetched = try? await client.fetchMeta(
                addon: addon, type: request.itemType, id: request.itemId
            ) else { continue }
            if isSeries, !fetched.hasNumberedEpisodes {
                if withoutEpisodes == nil { withoutEpisodes = fetched }
                continue
            }
            await present(withoutEpisodes.map { $0.withEpisodes(from: fetched) } ?? fetched, addonStore: addonStore, settings: settings)
            return
        }
        if let withoutEpisodes {
            await present(withoutEpisodes, addonStore: addonStore, settings: settings)
            return
        }
        error = L10n.text("detail.load_failed", fallback: "Could not load details for this title.")
    }

    private func present(_ resolved: Meta, addonStore: AddonStore, settings: AppSettings) async {
        meta = resolved
        selectedSeason = resolved.seasons.first ?? 1
        // Enrichment runs after the meta is on screen so the hero never waits on it.
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                await self.loadMoreLikeThis(
                    addonStore: addonStore, meta: resolved, settings: settings
                )
            }
            group.addTask { @MainActor in await self.enrich(meta: resolved, settings: settings) }
            group.addTask { @MainActor in await self.loadRatings(meta: resolved, settings: settings) }
        }
    }

    /// Fills gaps in the addon's metadata from TMDB, per the Metadata settings.
    private func enrich(meta: Meta, settings: AppSettings) async {
        guard settings.tmdb.isUsable, let imdbId = meta.imdbId ?? idIfImdb(meta.id) else { return }
        let result = await TMDBClient.shared.enrich(
            imdbId: imdbId,
            type: meta.type,
            apiKey: settings.tmdb.apiKey,
            language: settings.tmdb.language,
            options: settings.tmdbOptions
        )
        guard let result else { return }
        enrichment = result

        // Only fill in what the addon left blank — the addon stays the source of truth.
        var merged = meta
        if settings.tmdb.useArtwork {
            merged.background = result.backdrop ?? merged.background
            merged.logo = result.logo ?? merged.logo
            merged.poster = merged.poster ?? result.poster
        }
        if settings.tmdb.useBasicInfo {
            merged.description = merged.description ?? result.overview
            merged.imdbRating = merged.imdbRating ?? result.rating
            if merged.genres.isEmpty { merged.genres = result.genres }
        }
        if settings.tmdb.useDetails, merged.runtime == nil, let minutes = result.runtimeMinutes {
            merged.runtime = RuntimeFormat.minutes(minutes)
        }
        if settings.tmdb.useCredits, !result.cast.isEmpty {
            // TMDB cast carries photos, which addon cast lists almost never do.
            merged.castMembers = result.cast
        }
        if settings.tmdb.useNetworks { merged.networks = result.networks }
        if settings.tmdb.useProductions { merged.productionCompanies = result.productionCompanies }
        if settings.tmdb.useReleaseDates { merged.ageRating = merged.ageRating ?? result.certification }
        if settings.tmdb.useTrailers, merged.trailerYtIds.isEmpty {
            merged.trailerYtIds = result.trailerYouTubeIds
        }
        self.meta = merged

        // TMDB recommendations fill the row when it is the chosen source, and otherwise only
        // when the chosen source came back with nothing.
        if settings.tmdb.useMoreLikeThis, moreLikeThis.isEmpty {
            moreLikeThis = result.recommendations
        }

        await loadCollection(result.collection, meta: merged, settings: settings)

        if settings.tmdb.useSeasonPosters, merged.type == .series, let tmdbId = result.tmdbId {
            tmdbSeasonPosters = await TMDBClient.shared.seasonPosters(
                tmdbId: tmdbId, apiKey: settings.tmdb.apiKey, language: settings.tmdb.language
            )
        }

        await enrichEpisodes(season: selectedSeason, settings: settings)
    }

    /// Fills episode names, overviews and stills from TMDB — the reader for `tmdb_use_episodes`,
    /// which had a switch in Integrations and no effect anywhere.
    ///
    /// Only blanks are filled. An addon that already returned a title and a still keeps both:
    /// it knows which cut of the episode it is serving and TMDB does not.
    func enrichEpisodes(season: Int, settings: AppSettings) async {
        guard settings.tmdb.useEpisodes, settings.tmdb.isUsable,
              let tmdbId = enrichment?.tmdbId,
              let current = meta, current.type == .series,
              !episodeEnrichedSeasons.contains(season)
        else { return }
        episodeEnrichedSeasons.insert(season)

        // When the addon numbers seasons differently from TMDB, TMDB's season N is not the
        // addon's season N: every season is fetched once and episodes are paired by
        // `EpisodeAlignment` instead of by number.
        if tmdbSeasonCounts == nil {
            tmdbSeasonCounts = await TMDBClient.shared.seasonCounts(tmdbId: tmdbId, apiKey: settings.tmdb.apiKey)
        }
        let addonSeasons = Set(current.videos.compactMap(\.season).filter { $0 > 0 })
        if let counts = tmdbSeasonCounts, !counts.isEmpty, Set(counts.keys) != addonSeasons {
            if allSeasonDetails == nil {
                var all: [TMDBClient.EpisodeDetail] = []
                for tmdbSeason in counts.keys.sorted() {
                    all += await TMDBClient.shared.seasonEpisodes(
                        tmdbId: tmdbId, season: tmdbSeason,
                        apiKey: settings.tmdb.apiKey, language: settings.tmdb.language
                    )
                }
                allSeasonDetails = all
            }
            guard let all = allSeasonDetails, !all.isEmpty, var updated = meta else { return }
            let pairs = EpisodeAlignment.pairs(
                addon: updated.videos.compactMap { video in
                    guard let season = video.season, let episode = video.episode else { return nil }
                    return .init(number: .init(season: season, episode: episode), airDate: video.released)
                },
                external: all.map { .init(number: .init(season: $0.season, episode: $0.episode), airDate: $0.airDate) }
            )
            updated.videos = Self.merging(all, into: updated.videos, season: season, pairs: pairs)
            meta = updated
            return
        }

        let details = await TMDBClient.shared.seasonEpisodes(
            tmdbId: tmdbId,
            season: season,
            apiKey: settings.tmdb.apiKey,
            language: settings.tmdb.language
        )
        guard !details.isEmpty, var updated = meta else { return }
        updated.videos = Self.merging(details, into: updated.videos, season: season)
        meta = updated
    }

    /// Pure so the merge rule — fill blanks, never overwrite — is testable on its own.
    ///
    /// - Parameter pairs: addon episode → TMDB episode from `EpisodeAlignment`, when the two
    ///   number seasons differently. `nil` matches the addon's season and episode numbers.
    nonisolated static func merging(
        _ details: [TMDBClient.EpisodeDetail],
        into videos: [Video],
        season: Int,
        pairs: [EpisodeAlignment.Number: EpisodeAlignment.Number]? = nil
    ) -> [Video] {
        let byNumber = Dictionary(
            details.map { (EpisodeAlignment.Number(season: $0.season, episode: $0.episode), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return videos.map { video in
            guard video.season == season,
                  let number = video.episode
            else { return video }
            let own = EpisodeAlignment.Number(season: season, episode: number)
            let target = pairs.map { $0[own] } ?? own
            guard let target, let detail = byNumber[target] else { return video }
            var merged = video
            if merged.name?.nilIfBlank == nil, merged.title?.nilIfBlank == nil { merged.name = detail.name }
            if merged.overview?.nilIfBlank == nil, merged.description?.nilIfBlank == nil {
                merged.overview = detail.overview
            }
            if merged.thumbnail?.nilIfBlank == nil { merged.thumbnail = detail.still }
            if merged.released?.nilIfBlank == nil { merged.released = detail.airDate }
            if merged.runtime?.nilIfBlank == nil, let minutes = detail.runtimeMinutes {
                merged.runtime = RuntimeFormat.minutes(minutes)
            }
            if merged.tmdbRating == nil { merged.tmdbRating = detail.rating }
            return merged
        }
    }

    /// A connected MDBList account now serves the ratings row too, so a viewer who signed in no
    /// longer has to go and fetch an API key as well. The key still wins where there is one — see
    /// `MDBListClient.ratings`.
    private func loadRatings(meta: Meta, settings: AppSettings) async {
        ratings = await MDBListClient.ratingsForViewer(
            imdbId: meta.imdbId, id: meta.id, type: meta.type, settings: settings
        )
    }

    /// Cinemeta ids are IMDb ids; other addons prefix their own namespace.
    private func idIfImdb(_ id: String) -> String? {
        id.hasPrefix("tt") ? id.split(separator: ":").first.map(String.init) : nil
    }

    /// Port of `MoreLikeThisSection`, now honouring `more_like_this_source`.
    ///
    /// The preference had a picker in Tracking settings and no reader: every viewer got the
    /// addon-catalog behaviour whichever one they chose. TMDB, Trakt and Simkl all fall back to
    /// the catalog rather than leaving the row empty, because an empty row reads as "nothing is
    /// like this" rather than "that account is not connected".
    private func loadMoreLikeThis(addonStore: AddonStore, meta: Meta, settings: AppSettings) async {
        switch settings.tracking.moreLikeThisSource {
        case .tmdb:
            // Filled from the TMDB enrichment that runs alongside this one, so there is nothing
            // to fetch twice — unless TMDB is not configured, in which case fall through.
            guard !settings.tmdb.isUsable else { return }
            await loadMoreLikeThisFromCatalog(addonStore: addonStore, meta: meta)
        case .trakt:
            let clientId = settings.tracking.traktClientId
            if !clientId.isEmpty, let imdbId = meta.imdbId ?? idIfImdb(meta.id) {
                let items = await TraktClient.shared.related(
                    imdbId: imdbId, type: meta.type, clientId: clientId
                )
                if !items.isEmpty {
                    moreLikeThis = items.filter { $0.id != meta.id }
                    return
                }
            }
            await loadMoreLikeThisFromCatalog(addonStore: addonStore, meta: meta)
        case .simkl:
            let clientId = settings.tracking.simklClientId
            if !clientId.isEmpty, let imdbId = meta.imdbId ?? idIfImdb(meta.id) {
                let items = await SimklClient.shared.related(
                    imdbId: imdbId,
                    clientId: clientId,
                    animePreference: settings.tracking.simklAnimeIdPreference
                )
                if !items.isEmpty {
                    moreLikeThis = items.filter { $0.id != meta.id }
                    return
                }
            }
            await loadMoreLikeThisFromCatalog(addonStore: addonStore, meta: meta)
        case .addonCatalog:
            await loadMoreLikeThisFromCatalog(addonStore: addonStore, meta: meta)
        }
    }

    /// The franchise row. The two rules that shape it are in `FranchiseCollectionRow`.
    private func loadCollection(
        _ reference: TMDBClient.Collection?,
        meta: Meta,
        settings: AppSettings
    ) async {
        // `tmdb_use_collections`, as upstream's `loadCollectionAsync` checks it.
        guard meta.type == .movie, let reference, settings.tmdb.isUsable,
              settings.tmdb.useCollections else {
            collection = nil
            return
        }
        let parts = await TMDBClient.shared.collectionItems(
            kind: .collection,
            tmdbId: reference.id,
            type: .movie,
            sortBy: "",
            page: 1,
            apiKey: settings.tmdb.apiKey,
            language: settings.tmdb.language
        )
        let others = FranchiseCollectionRow.others(in: parts, excluding: meta)
        collection = FranchiseCollectionRow.isWorthShowing(others) ? (reference.name, others) : nil
    }

    /// Genre-matched items from the first catalog that supports a genre filter for this type.
    private func loadMoreLikeThisFromCatalog(addonStore: AddonStore, meta: Meta) async {
        guard let genre = meta.genres.first else { return }
        let candidates = addonStore.allCatalogs.filter {
            $0.catalog.apiType == meta.apiType && !$0.catalog.genreOptions.isEmpty
        }
        guard let entry = candidates.first(where: { $0.catalog.genreOptions.contains(genre) })
            ?? candidates.first else { return }

        let items = try? await client.fetchCatalog(
            addon: entry.addon,
            type: entry.catalog.apiType,
            catalogId: entry.catalog.id,
            extraArgs: [("genre", genre)]
        )
        moreLikeThis = (items ?? []).filter { $0.id != meta.id }
    }
}

/// Upstream's `formatRuntimeMinutes` (1.2.0-beta.5, aeddda7f): a runtime in the viewer's language
/// and its own unit abbreviations — "1h 20m", "1 h 20 min" — rather than a hard-coded Latin "min".
/// Nil for zero or less, so the label is dropped rather than read "0m".
enum RuntimeFormat {
    static func minutes(_ total: Int, locale: Locale = .current) -> String? {
        guard total > 0 else { return nil }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = [.hour, .minute]
        formatter.zeroFormattingBehavior = .dropAll
        var calendar = Calendar.current
        calendar.locale = locale
        formatter.calendar = calendar
        return formatter.string(from: TimeInterval(total * 60))
    }
}
