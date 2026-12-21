import XCTest
@testable import Nuvio

/// What the 1.2.0-beta.9 parity pass ported, pinned against the literals of upstream's own tests
/// where they wrote one (`CatalogDescriptorExtensionsTest`).
final class Upstream120Beta9Tests: XCTestCase {

    // MARK: Required extras on Home (432f9ff0, 4376416f, fe69ed16)

    private func descriptor(
        extra: [CatalogExtra] = [],
        extraRequired: [String] = [],
        showInHome: Bool = false,
        hasExplicitShowInHome: Bool = false
    ) -> CatalogDescriptor {
        CatalogDescriptor(
            type: .movie, rawType: "movie", id: "top", name: "Top", extra: extra,
            showInHome: showInHome, hasExplicitShowInHome: hasExplicitShowInHome,
            extraRequired: extraRequired
        )
    }

    private func defaults(_ catalog: CatalogDescriptor) -> [String: String] {
        Dictionary(catalog.requiredExtraDefaults, uniquingKeysWith: { first, _ in first })
    }

    func testRequiredExtraDefaultsFillOnlyRequiredNonSearchNonSkipExtras() {
        let catalog = descriptor(extra: [
            CatalogExtra(name: " Genre ", isRequired: true, defaultValue: "action"),
            CatalogExtra(name: "year", isRequired: true, defaultValue: " "),
            CatalogExtra(name: "language", defaultValue: "en"),
            CatalogExtra(name: "search", isRequired: true, defaultValue: "x"),
            CatalogExtra(name: "skip", isRequired: true, defaultValue: "20")
        ])
        XCTAssertEqual(defaults(catalog), ["Genre": "action"])
        XCTAssertTrue(descriptor().requiredExtraDefaults.isEmpty)
    }

    func testRequiredExtraDefaultsReadShortFormRequiredExtras() {
        let mixed = descriptor(
            extra: [CatalogExtra(name: "Genre", defaultValue: "Drama"), CatalogExtra(name: "year", defaultValue: "2025")],
            extraRequired: [" genre "]
        )
        XCTAssertEqual(defaults(mixed), ["Genre": "Drama"])
        XCTAssertTrue(mixed.isHomeRequestEligible)

        let preferRequired = descriptor(extra: [
            CatalogExtra(name: "genre", defaultValue: "Drama"),
            CatalogExtra(name: "genre", isRequired: true, defaultValue: "Action")
        ])
        XCTAssertEqual(defaults(preferRequired), ["genre": "Action"])
        XCTAssertTrue(descriptor(
            extra: [CatalogExtra(name: "skip", defaultValue: "0")], extraRequired: ["skip"]
        ).requiredExtraDefaults.isEmpty)
    }

    func testEveryRequiredExtraNeedsADefaultHomeCanSend() {
        let partial = descriptor(extra: [
            CatalogExtra(name: "genre", isRequired: true, defaultValue: "Action"),
            CatalogExtra(name: "year", isRequired: true)
        ])
        XCTAssertTrue(partial.hasRequiredExtraWithoutDefault)
        XCTAssertFalse(partial.isHomeRequestEligible)

        let requiredSkip = descriptor(extra: [CatalogExtra(name: "skip", isRequired: true, defaultValue: "0")])
        XCTAssertTrue(requiredSkip.hasRequiredExtraWithoutDefault)
        XCTAssertFalse(requiredSkip.isHomeRequestEligible)
    }

    func testMatchingIgnoresCaseAndWhitespace() {
        let catalog = descriptor(extra: [CatalogExtra(name: "filterid", defaultValue: "popular")], extraRequired: ["FILTERID"])
        XCTAssertEqual(defaults(catalog), ["filterid": "popular"])
        XCTAssertTrue(catalog.isHomeRequestEligible)

        let trimmed = descriptor(
            extra: [CatalogExtra(name: " Genre ", isRequired: true, defaultValue: "action")],
            extraRequired: ["  GENRE  "]
        )
        XCTAssertFalse(trimmed.hasRequiredExtraWithoutDefault)
        XCTAssertFalse(descriptor(extraRequired: [" "]).hasRequiredExtraWithoutDefault)
        XCTAssertTrue(descriptor(extraRequired: ["genre"]).hasRequiredExtraWithoutDefault)
    }

    func testEligibilityHonoursAnExplicitShowInHome() {
        let required = CatalogExtra(name: "genre", isRequired: true)
        XCTAssertFalse(descriptor(extra: [required]).isHomeRequestEligible)
        XCTAssertTrue(descriptor(extra: [required], showInHome: true, hasExplicitShowInHome: true).isHomeRequestEligible)
        XCTAssertTrue(descriptor(hasExplicitShowInHome: true).isHomeRequestEligible)
        XCTAssertFalse(descriptor(extra: [required], hasExplicitShowInHome: true).isHomeRequestEligible)
    }

    func testSearchOnlyReadsShortFormAndNeverShowsOnHome() {
        XCTAssertTrue(descriptor(extraRequired: ["search"]).isSearchOnly)
        XCTAssertTrue(descriptor(extraRequired: [" Search "]).isSearchOnly)
        XCTAssertFalse(descriptor(extraRequired: ["search"], showInHome: true, hasExplicitShowInHome: true).shouldShowOnHome)
    }

    func testShouldShowOnHome() {
        let requiredGenre = CatalogExtra(name: "genre", isRequired: true, options: ["Action", "Drama"])
        // Before this pass Home seeded the first option; Stremio and upstream leave it off.
        XCTAssertFalse(descriptor(extra: [requiredGenre]).shouldShowOnHome)
        XCTAssertTrue(descriptor(extra: [requiredGenre], showInHome: true, hasExplicitShowInHome: true).shouldShowOnHome)
        XCTAssertFalse(descriptor(showInHome: false, hasExplicitShowInHome: true).shouldShowOnHome)
        XCTAssertTrue(descriptor().shouldShowOnHome)
    }

    func testManifestParsingFeedsTheRule() throws {
        let json = #"{"type":"movie","id":"g","name":"G","extra":[{"name":"genre","isRequired":true,"options":["A","B"],"default":"B"}]}"#
        let dto = try JSONDecoder().decode(CatalogDescriptorDTO.self, from: Data(json.utf8))
        let catalog = try XCTUnwrap(StremioMapper.catalog(from: dto))
        XCTAssertTrue(catalog.shouldShowOnHome)
        XCTAssertEqual(defaults(catalog), ["genre": "B"])
    }

    func testSeeAllCarriesTheDefaults() {
        let request = CatalogRequest(
            addonBaseUrl: "https://a", catalogId: "g", type: "movie", title: "G", extras: ["genre": "B"]
        )
        XCTAssertEqual(request.extraArgs.map { "\($0.0)=\($0.1)" }, ["genre=B"])
        var chosen = request
        chosen.genre = "A"
        XCTAssertEqual(chosen.extraArgs.map { "\($0.0)=\($0.1)" }, ["genre=A"])
        XCTAssertNotEqual(request.id, CatalogRequest(addonBaseUrl: "https://a", catalogId: "g", type: "movie", title: "G").id)
    }

    // MARK: MDBList v2 scrobble (5192f243)

    func testMDBListScrobblesUseV2AndNameTheApp() {
        XCTAssertEqual(MDBListClient.scrobblePath(.start, minProgress: 80), "/v2/scrobble/start?min_progress=80")
        XCTAssertEqual(MDBListClient.scrobblePath(.stop, minProgress: nil), "/v2/scrobble/stop")
        XCTAssertEqual(MDBListClient.scrobbleAppName, "NuvioTV")
        XCTAssertFalse(MDBListClient.scrobbleAppVersion.isEmpty)
    }
}
