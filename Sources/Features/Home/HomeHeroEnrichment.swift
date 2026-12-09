import Foundation

/// TMDB enrichment of the Home hero: port of upstream's focus pipeline at 1.2.0-beta.5
/// (`HomeViewModelPresentationPipeline.kt`, `onItemFocusPipeline` and `updateCatalogItemWithTmdb`).
///
/// Adaptations, each because of how our Home is built:
/// - only the title on the hero is enriched. Upstream also patches the catalogue rows for the
///   non-Modern layouts, but those rows draw the hero's fields nowhere else here: our expanded
///   cards carry no description, and our Grid layout has no hero.
/// - a title is found on TMDB by its IMDb id, as the detail page finds it; upstream also resolves
///   `tmdb:` ids.
/// - the runtime is written with `RuntimeFormat`, as the detail page writes TMDB's, where upstream
///   keeps the number of minutes.
enum HomeHeroEnrichment {
    /// Upstream waits this long on a focus before fetching (`EXTERNAL_META_PREFETCH_FOCUS_DEBOUNCE_MS`).
    static let focusDebounce: Duration = .milliseconds(220)

    /// Upstream's `tmdbEnabledForCurrentLayout` and `shouldUseEnrichedHeroItems`.
    static func isEnabled(
        tmdbUsable: Bool, modernHomeEnabled: Bool, layout: HomeLayout,
        useArtwork: Bool, useBasicInfo: Bool, useDetails: Bool
    ) -> Bool {
        tmdbUsable && (layout != .modern || modernHomeEnabled) && (useArtwork || useBasicInfo || useDetails)
    }

    /// Upstream's `mergeItem`: each group fills only what TMDB has, the localised title only on
    /// Modern, and never the poster.
    static func merge(
        _ item: MetaPreview,
        with enrichment: TMDBClient.Enrichment,
        layout: HomeLayout,
        useArtwork: Bool, useBasicInfo: Bool, useDetails: Bool
    ) -> MetaPreview {
        var merged = item
        if useBasicInfo {
            if layout == .modern { merged.name = enrichment.localizedTitle ?? merged.name }
            merged.description = enrichment.overview ?? merged.description
            if !enrichment.genres.isEmpty { merged.genres = enrichment.genres }
        }
        if useArtwork {
            merged.background = enrichment.backdrop ?? merged.background
            merged.logo = enrichment.logo ?? merged.logo
        }
        if useDetails {
            merged.runtime = enrichment.runtimeMinutes.flatMap { RuntimeFormat.minutes($0) } ?? merged.runtime
            merged.ageRating = enrichment.certification ?? merged.ageRating
            merged.status = enrichment.status ?? merged.status
        }
        return merged
    }
}

extension HomeViewModel {
    /// What the enrichment of the current hero title depends on; `nil` when it is off.
    func heroEnrichmentKey(settings: AppSettings) -> String? {
        let tmdb = settings.tmdb
        let layout = settings.layout.selectedLayout
        guard let item = baseHeroItem, HomeHeroEnrichment.isEnabled(
            tmdbUsable: tmdb.isUsable, modernHomeEnabled: tmdb.modernHomeEnabled, layout: layout,
            useArtwork: tmdb.useArtwork, useBasicInfo: tmdb.useBasicInfo, useDetails: tmdb.useDetails
        ) else { return nil }
        return [item.rowKey, layout.rawValue, tmdb.language, "\(tmdb.useArtwork)",
                "\(tmdb.useBasicInfo)", "\(tmdb.useDetails)"].joined(separator: "|")
    }

    func enrichHero(settings: AppSettings) async {
        let key = heroEnrichmentKey(settings: settings)
        activeHeroEnrichmentKey = key
        guard let key, heroEnrichments[key] == nil, let item = baseHeroItem else { return }
        try? await Task.sleep(for: HomeHeroEnrichment.focusDebounce)
        guard !Task.isCancelled,
              let imdbId = item.imdbId?.nilIfBlank ?? MDBListClient.imdbIdIfCinemeta(item.id) else { return }
        let tmdb = settings.tmdb
        let layout = settings.layout.selectedLayout
        let options = TMDBClient.TMDBOptions(
            useArtwork: tmdb.useArtwork, useBasicInfo: tmdb.useBasicInfo, useCredits: false,
            useDetails: tmdb.useDetails, useTrailers: false, useNetworks: false,
            useProductions: false, useReleaseDates: tmdb.useDetails, useMoreLikeThis: false
        )
        guard let enrichment = await TMDBClient.shared.enrich(
            imdbId: imdbId, type: item.type, apiKey: tmdb.apiKey, language: tmdb.language, options: options
        ), !Task.isCancelled else { return }
        heroEnrichments[key] = HomeHeroEnrichment.merge(
            item, with: enrichment, layout: layout,
            useArtwork: tmdb.useArtwork, useBasicInfo: tmdb.useBasicInfo, useDetails: tmdb.useDetails
        )
    }
}
