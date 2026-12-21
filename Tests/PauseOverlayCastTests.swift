import XCTest
@testable import Nuvio

/// Port of upstream's `PauseCastMergeTest.kt` (7fa7fbfd5).
final class PauseOverlayCastTests: XCTestCase {

    func testDirectorWhoAlsoActsGetsOneEntryWithBothRoles() {
        let merged = PauseOverlayCast.merge([
            MetaCastMember(name: "Olivia Wilde", character: "Director", photo: nil, tmdbId: 59174),
            MetaCastMember(name: "Seth Rogen", character: "Joe", photo: nil, tmdbId: 19274),
            MetaCastMember(name: "Olivia Wilde", character: "Angela", photo: "wilde.jpg", tmdbId: 59174)
        ])

        XCTAssertEqual(merged.map(\.name), ["Olivia Wilde", "Seth Rogen"])
        XCTAssertEqual(merged[0].character, "Director / Angela")
        XCTAssertEqual(merged[0].photo, "wilde.jpg")
    }

    func testPeopleWithoutTmdbIdAreMatchedByName() {
        let merged = PauseOverlayCast.merge([
            MetaCastMember(name: "Jane Doe", character: "Director", photo: nil, tmdbId: nil),
            MetaCastMember(name: " jane doe ", character: "Writer", photo: nil, tmdbId: nil)
        ])

        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].character, "Director / Writer")
    }

    func testDuplicateRolesAreNotRepeated() {
        let merged = PauseOverlayCast.merge([
            MetaCastMember(name: "Alex", character: "Writer / Director", photo: "a.jpg", tmdbId: 1),
            MetaCastMember(name: "Alex", character: "director", photo: "b.jpg", tmdbId: 1)
        ])

        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].character, "Writer / Director")
        XCTAssertEqual(merged[0].photo, "a.jpg")
    }

    func testBlankRolesStayNil() {
        let merged = PauseOverlayCast.merge([
            MetaCastMember(name: "Alex", character: nil, photo: nil, tmdbId: 1),
            MetaCastMember(name: "Alex", character: "  ", photo: nil, tmdbId: 1)
        ])

        XCTAssertEqual(merged.count, 1)
        XCTAssertNil(merged[0].character)
    }
}
