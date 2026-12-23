import Foundation

/// Turns a stream into the values a template can name, and renders the pair.
///
/// The field names are Android's, exactly, because the whole point of a template language here
/// is that a format written on the phone or the other TV app pastes in and produces the same
/// rows. A field renamed for tidiness would break that silently.
enum DebridStreamFormatter {
    struct Rendered: Equatable {
        var name: String
        var description: String

        var isEmpty: Bool {
            name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    static func render(
        stream: Stream,
        attributes: ParsedStreamAttributes?,
        service: DebridProvider?,
        isCached: Bool?,
        templates: DebridStreamTemplates
    ) -> Rendered {
        let values = values(
            stream: stream, attributes: attributes, service: service, isCached: isCached
        )
        return Rendered(
            name: DebridStreamTemplate.render(templates.name, values: values),
            description: DebridStreamTemplate.render(templates.description, values: values)
        )
    }

    /// Everything a template may reference. Absent fields resolve to `.absent`, which every
    /// operator treats as false or empty, so a template naming a field this stream lacks
    /// silently contributes nothing rather than printing a placeholder.
    static func values(
        stream: Stream,
        attributes: ParsedStreamAttributes?,
        service: DebridProvider?,
        isCached: Bool?
    ) -> [String: DebridTemplateValue] {
        let parsed = attributes ?? StreamAttributeParser.parse(stream)
        let title = stream.title?.nilIfBlank ?? stream.name?.nilIfBlank

        var values: [String: DebridTemplateValue] = [
            "stream.title": DebridTemplateValue(title),
            "stream.resolution": DebridTemplateValue(parsed.resolution.labelUnlessUnknown),
            "stream.quality": DebridTemplateValue(parsed.quality.labelUnlessUnknown),
            "stream.encode": DebridTemplateValue(parsed.encode.labelUnlessUnknown),
            "stream.visualTags": DebridTemplateValue(parsed.visualTags.compactMap(\.labelUnlessUnknown)),
            "stream.audioTags": DebridTemplateValue(parsed.audioTags.compactMap(\.labelUnlessUnknown)),
            "stream.audioChannels": DebridTemplateValue(parsed.audioChannels.compactMap(\.labelUnlessUnknown)),
            "stream.languages": DebridTemplateValue(parsed.languages.compactMap(\.labelUnlessUnknown)),
            "stream.releaseGroup": DebridTemplateValue(parsed.releaseGroup?.nilIfBlank),
            "stream.filename": DebridTemplateValue(
                stream.behaviorHints?.filename?.nilIfBlank ?? stream.description?.nilIfBlank
            ),
            "stream.type": .text(stream.isTorrent ? "torrent" : "http"),
            "addon.name": .text(stream.addonName)
        ]

        if let size = parsed.sizeBytes ?? stream.behaviorHints?.videoSize, size > 0 {
            values["stream.size"] = .bytes(size)
        }
        if let year = year(in: title) {
            values["stream.year"] = .number(Double(year))
        }
        if let service {
            values["service.name"] = .text(service.displayName)
            values["service.shortName"] = .text(service.shortName)
        }
        if let isCached {
            values["service.cached"] = .flag(isCached)
        }
        return values
    }

    /// Formats a personal media server result (Jellyfin, Emby, Plex, Silo) with the stream
    /// templates when `debrid_format_server_results` is on. Port of upstream's `ServerResultValues`.
    static func renderServerCandidate(
        _ candidate: ServerCandidate,
        service: String,
        server: String,
        source: String,
        templates: DebridStreamTemplates
    ) -> Rendered {
        let values = values(
            serverCandidate: candidate,
            service: service,
            server: server,
            source: source
        )
        return Rendered(
            name: DebridStreamTemplate.render(templates.name, values: values),
            description: DebridStreamTemplate.render(templates.description, values: values)
        )
    }

    static func values(
        serverCandidate candidate: ServerCandidate,
        service: String,
        server: String,
        source: String
    ) -> [String: DebridTemplateValue] {
        let releaseName = candidate.filename?.nilIfBlank ?? candidate.title
        let labels = candidate.media.labels.joined(separator: " ")
        let synthetic = Stream(
            name: releaseName,
            title: releaseName,
            description: labels.isEmpty ? candidate.description : labels,
            url: nil,
            ytId: nil,
            infoHash: nil,
            fileIdx: nil,
            externalUrl: nil,
            behaviorHints: StreamBehaviorHints(
                notWebReady: nil,
                bingeGroup: nil,
                countryWhitelist: nil,
                proxyHeaders: nil,
                videoSize: candidate.sizeBytes,
                filename: candidate.filename
            ),
            addonName: source,
            addonLogo: nil
        )
        let parsed = StreamAttributeParser.parse(synthetic)
        var values: [String: DebridTemplateValue] = [
            "stream.title": DebridTemplateValue(releaseName),
            "stream.resolution": DebridTemplateValue(
                candidate.media.resolution.map { "\($0)p" } ?? parsed.resolution.labelUnlessUnknown
            ),
            "stream.quality": DebridTemplateValue(parsed.quality.labelUnlessUnknown),
            "stream.encode": DebridTemplateValue(
                candidate.media.videoCodec?.nilIfBlank ?? parsed.encode.labelUnlessUnknown
            ),
            "stream.visualTags": DebridTemplateValue(parsed.visualTags.compactMap(\.labelUnlessUnknown)),
            "stream.audioTags": DebridTemplateValue(parsed.audioTags.compactMap(\.labelUnlessUnknown)),
            "stream.audioChannels": DebridTemplateValue(parsed.audioChannels.compactMap(\.labelUnlessUnknown)),
            "stream.languages": DebridTemplateValue(parsed.languages.compactMap(\.labelUnlessUnknown)),
            "stream.releaseGroup": DebridTemplateValue(parsed.releaseGroup?.nilIfBlank),
            "stream.filename": DebridTemplateValue(candidate.filename?.nilIfBlank),
            "stream.type": .text("server"),
            "service.cached": .flag(true),
            "service.shortName": .text(service),
            "service.name": .text(server),
            "addon.name": .text(source)
        ]

        if let size = candidate.sizeBytes, size > 0 {
            values["stream.size"] = .bytes(size)
        }
        if let kbps = candidate.media.bitrateKbps, kbps > 0 {
            let mbps = Double(kbps) / 1000.0
            let formatted = mbps < 10
                ? String(format: "%.1f Mbps", locale: Locale(identifier: "en_US_POSIX"), mbps)
                : String(format: "%.0f Mbps", locale: Locale(identifier: "en_US_POSIX"), mbps)
            values["stream.bitrate"] = .text(formatted)
        }
        if let year = year(in: releaseName) {
            values["stream.year"] = .number(Double(year))
        }
        return values
    }

    /// A four-digit year in the release title, which is where addons put it — the metadata that
    /// would carry it properly is on the title, not the stream.
    private static func year(in title: String?) -> Int? {
        guard let title else { return nil }
        var digits = ""
        for character in title {
            if character.isNumber {
                digits.append(character)
                if digits.count == 4 {
                    if let value = Int(digits), (1900...2100).contains(value) { return value }
                    digits.removeFirst()
                }
            } else {
                digits = ""
            }
        }
        return nil
    }
}

/// The two templates, stored together because they are edited together.
struct DebridStreamTemplates: Codable, Hashable, Sendable {
    var name: String
    var description: String

    static let `default` = DebridStreamTemplates(
        name: DebridStreamTemplate.defaultName,
        description: DebridStreamTemplate.defaultDescription
    )

    /// A blank field means "use the shipped one" rather than "print nothing": an editor that
    /// can empty a row must not be able to empty every stream row on the television.
    var resolved: DebridStreamTemplates {
        DebridStreamTemplates(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? DebridStreamTemplate.defaultName : name,
            description: description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? DebridStreamTemplate.defaultDescription : description
        )
    }
}
