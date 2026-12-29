import SwiftUI
import Observation

/// Port of `DiscoverScreen` / `SearchDiscoverSection`: browse every catalog an addon exposes,
/// filtered by type and genre, rather than only the ones flagged for the home screen.
@Observable
@MainActor
final class DiscoverViewModel {
    var selectedType: ContentType = .movie
    var selectedGenre: String?
    /// Applied to the grid so "hide unreleased" reaches Discover too, not only Home.
    var presentation: CatalogPresentation = .default {
        didSet { items = presentation.filter(rawItems) }
    }
    private(set) var rawItems: [MetaPreview] = []
    private(set) var items: [MetaPreview] = []
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var reachedEnd = false
    /// Where the next page starts: the requested skip plus what that page returned, duplicates
    /// included. Counting the unique items kept undercounted the addon's own offset whenever a
    /// page overlapped the last, so the overlap was fetched again (upstream 7fae6331).
    private var nextSkip = 0
    private(set) var error: String?
    private(set) var selection: (addon: Addon, catalog: CatalogDescriptor)?

    private let client: StremioClient
    private var loadTask: Task<Void, Never>?
    private var pageTask: Task<Void, Never>?

    init(client: StremioClient = .shared) {
        self.client = client
    }

    func availableTypes(_ addonStore: AddonStore) -> [ContentType] {
        var seen: [ContentType] = []
        for entry in addonStore.allCatalogs where !seen.contains(entry.catalog.type) {
            seen.append(entry.catalog.type)
        }
        return seen.isEmpty ? [.movie, .series] : seen
    }

    func catalogs(_ addonStore: AddonStore) -> [(addon: Addon, catalog: CatalogDescriptor)] {
        addonStore.allCatalogs.filter { $0.catalog.type == selectedType }
    }

    func select(_ entry: (addon: Addon, catalog: CatalogDescriptor), addonStore: AddonStore) {
        selection = entry
        selectedGenre = nil
        load()
    }

    func ensureSelection(_ addonStore: AddonStore) {
        let available = catalogs(addonStore)
        let stillValid = selection.map { current in
            available.contains { $0.addon.baseUrl == current.addon.baseUrl && $0.catalog.id == current.catalog.id }
        } ?? false
        guard !stillValid, let first = available.first else { return }
        selection = first
        selectedGenre = nil
        load()
    }

    func load() {
        guard let selection else { return }
        loadTask?.cancel()
        pageTask?.cancel()
        isLoadingMore = false
        loadTask = Task {
            isLoading = true
            reachedEnd = false
            defer { isLoading = false }
            var extras: [(String, String)] = []
            if let genre = selectedGenre { extras.append(("genre", genre)) }
            else if selection.catalog.requiresGenre, let first = selection.catalog.genreOptions.first {
                extras.append(("genre", first))
            }
            do {
                let result = try await client.fetchCatalog(
                    addon: selection.addon,
                    type: selection.catalog.apiType,
                    catalogId: selection.catalog.id,
                    extraArgs: extras
                )
                guard !Task.isCancelled else { return }
                rawItems = result
                nextSkip = result.count
                items = presentation.filter(result)
                error = result.isEmpty ? "This catalog returned no items." : nil
            } catch {
                guard !Task.isCancelled else { return }
                rawItems = []
                items = []
                self.error = error.localizedDescription
            }
        }
    }

    func loadMore() {
        guard !isLoading, !isLoadingMore, !reachedEnd, let selection else { return }
        let selectionKey = "\(selection.addon.baseUrl)#\(selection.catalog.descriptorKey)#\(selectedGenre ?? "")"
        isLoadingMore = true
        let requestedSkip = nextSkip
        pageTask = Task {
            defer {
                if !Task.isCancelled { isLoadingMore = false }
            }
            var extras: [(String, String)] = []
            if let genre = selectedGenre { extras.append(("genre", genre)) }
            else if selection.catalog.requiresGenre, let first = selection.catalog.genreOptions.first {
                extras.append(("genre", first))
            }
            do {
                let page = try await client.fetchCatalog(
                    addon: selection.addon,
                    type: selection.catalog.apiType,
                    catalogId: selection.catalog.id,
                    skip: requestedSkip,
                    extraArgs: extras
                )
                let currentKey = self.selection.map {
                    "\($0.addon.baseUrl)#\($0.catalog.descriptorKey)#\(self.selectedGenre ?? "")"
                }
                guard !Task.isCancelled, currentKey == selectionKey else { return }
                let existing = Set(rawItems.map(\.rowKey))
                let additions = page.filter { !existing.contains($0.rowKey) }
                nextSkip = requestedSkip + page.count
                if additions.isEmpty {
                    reachedEnd = true
                } else {
                    rawItems.append(contentsOf: additions)
                    items = presentation.filter(rawItems)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                // Upstream 1.2.0-beta.11 (2356231): stop automatic next-page requests after a
                // page failure instead of looping forever while focus stays near the tail.
                reachedEnd = true
            }
        }
    }
}

/// The standalone Discover destination — the browser plus its own screen title.
struct DiscoverView: View {
    @Environment(\.nuvioColors) private var colors

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: NuvioTheme.spacing.xl) {
                Text(L10n.text("navigation.discover"))
                    .nuvioText(NuvioTextStyles.display)
                    .foregroundStyle(colors.textPrimary)
                    .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)

                DiscoverBrowser()
            }
            .padding(.top, NuvioTheme.layout.tvSafeVertical)
            .padding(.bottom, NuvioTheme.spacing.rail.tailPadding)
        }
        .scrollClipDisabled()
        .background(colors.background)
    }
}

/// Chips plus grid, without the screen chrome — Search embeds this when the viewer moved
/// Discover into the Search tab.
struct DiscoverBrowser: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(\.posterMetrics) private var metrics
    @Environment(AddonStore.self) private var addons
    @Environment(AppSettings.self) private var settings
    @Environment(Router.self) private var router

    @State private var model = DiscoverViewModel()
    /// Off where another screen embeds the browser and owns its own top.
    var handlesBack = true
    @FocusState private var focusedType: ContentType?

    private var columns: [GridItem] { metrics.gridColumns() }

    var body: some View {
        // Discover has no key of its own upstream. It draws the same addon catalogs as
        // Home, and a viewer who saw rated posters on one and not the other would read
        // that as a bug rather than a setting, so it follows Home.
        posterScopedContent.customPosterScreen(.home, settings: settings)
    }

    @ViewBuilder private var posterScopedContent: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.xl) {
            typeChips
            catalogChips
            genreChips
            grid
        }
        .backReturnsToTop($focusedType, landing: handlesBack ? model.selectedType : nil)
        .onAppear { model.ensureSelection(addons) }
        .onChange(of: model.selectedType) { _, _ in model.ensureSelection(addons) }
        .onChange(of: settings.catalogPresentation, initial: true) { _, presentation in
            model.presentation = presentation
        }
    }

    private var typeChips: some View {
        ChipRow(title: "Type") {
            ForEach(model.availableTypes(addons), id: \.self) { type in
                NuvioChip(
                    label: type.displayName,
                    isSelected: model.selectedType == type,
                    action: { model.selectedType = type }
                )
                .focused($focusedType, equals: type)
            }
        }
    }

    private var catalogChips: some View {
        ChipRow(title: "Catalog") {
            ForEach(model.catalogs(addons), id: \.catalog.descriptorKey) { entry in
                NuvioChip(
                    label: "\(entry.catalog.name) · \(entry.addon.displayName)",
                    isSelected: model.selection?.catalog.descriptorKey == entry.catalog.descriptorKey
                        && model.selection?.addon.baseUrl == entry.addon.baseUrl,
                    action: { model.select(entry, addonStore: addons) }
                )
            }
        }
    }

    @ViewBuilder
    private var genreChips: some View {
        let genres = model.selection?.catalog.genreOptions ?? []
        if !genres.isEmpty {
            ChipRow(title: "Genre") {
                NuvioChip(
                    label: "All",
                    isSelected: model.selectedGenre == nil,
                    action: {
                        model.selectedGenre = nil
                        model.load()
                    }
                )
                ForEach(genres, id: \.self) { genre in
                    NuvioChip(
                        label: genre,
                        isSelected: model.selectedGenre == genre,
                        action: {
                            model.selectedGenre = genre
                            model.load()
                        }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var grid: some View {
        if model.isLoading && model.items.isEmpty {
            PosterSkeletonRow(showsTitle: false)
        } else if model.items.isEmpty {
            EmptyStateView(
                systemImage: "square.grid.2x2",
                title: L10n.text("cast.empty", fallback: "Nothing here"),
                message: model.error ?? L10n.text("discover.pick_catalog", fallback: "Pick a catalog to browse.")
            )
            .frame(height: dp(300))
        } else {
            LazyVGrid(columns: columns, alignment: .leading, spacing: NuvioTheme.spacing.xl) {
                ForEach(Array(model.items.enumerated()), id: \.element.rowKey) { index, item in
                    ContentCard(
                        item: item,
                        allowsBackdropExpand: false,
                        onFocus: { _ in
                            if index >= model.items.count - 14 { model.loadMore() }
                        },
                        action: { router.openDetail(item) }
                    )
                }
            }
            .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)

            if model.isLoadingMore {
                ProgressView()
                    .tint(colors.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

// MARK: - Chips

struct ChipRow<Content: View>: View {
    @Environment(\.nuvioColors) private var colors
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.sm) {
            Text(title.uppercased())
                .nuvioText(NuvioTextStyles.badge)
                .foregroundStyle(colors.textTertiary)
                .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: NuvioTheme.spacing.sm) {
                    content
                }
                .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)
                .padding(.vertical, NuvioTheme.spacing.xs)
            }
            .clippedHorizontalScroller()
        }
        .focusSection()
    }
}

struct NuvioChip: View {
    let label: String
    var isSelected: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .nuvioText(NuvioTextStyles.tab)
                .lineLimit(1)
                .padding(.horizontal, NuvioTheme.spacing.lg)
                .frame(height: NuvioTheme.components.chipHeight * 1.4)
        }
        .buttonStyle(NuvioPillButtonStyle(emphasis: .secondary, selected: isSelected))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
