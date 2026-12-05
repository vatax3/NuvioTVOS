import Compression
import CryptoKit
import Foundation

/// Addon subtitles served as ZIP archives, read as their subtitle.
///
/// Port of upstream's `SubtitleDownloadBody` (1.2.0-beta.5, d10939d8 and e3df2ce0). Some addons
/// serve a ZIP under a subtitle URL and MIME type, so the body is recognised by its signature,
/// not its name. One subtitle in it is that subtitle. With several, entries named after an
/// episode (`S01E02`, `1x02`, `E02`) make it a season pack: only the playing episode's count, and
/// none is no subtitle rather than another episode's. Otherwise the largest wins — forced-only
/// files are small — and equal sizes keep the first, so every caller picks the same file.
///
/// No dependency: the central directory is read here and DEFLATE is Apple's Compression.
enum SubtitleArchive {
    enum Failure: Error, Equatable {
        /// RAR or 7z: recognised, not readable.
        case unsupportedFormat
        /// A ZIP with no subtitle, or none for the playing episode.
        case noSubtitle
        case tooLarge
        case corrupt
    }

    /// The episode being played, to pick its subtitle from a pack. `season` is nil when unknown.
    struct Episode: Equatable {
        var season: Int?
        var episode: Int
    }

    static let maxArchiveBytes = 8 * 1024 * 1024
    static let maxEntries = 256
    private static let textExtensions: Set<String> = ["srt", "vtt", "webvtt", "ass", "ssa", "ttml", "dfxp"]

    static func isZip(_ data: Data) -> Bool {
        data.starts(with: [0x50, 0x4B, 0x03, 0x04]) || data.starts(with: [0x50, 0x4B, 0x05, 0x06])
    }

    static func isUnsupportedArchive(_ data: Data) -> Bool {
        data.starts(with: [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07]) || data.starts(with: [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C])
    }

    /// The subtitle inside `archive`, with its file name for the extension.
    static func extract(_ archive: Data, episode: Episode?) throws -> (name: String, data: Data) {
        guard archive.count <= maxArchiveBytes else { throw Failure.tooLarge }
        let bytes = [UInt8](archive)
        let entries = try centralDirectory(bytes)
        guard entries.count <= maxEntries else { throw Failure.tooLarge }

        var largest: (name: String, data: Data)?
        var largestForEpisode: (name: String, data: Data)?
        var subtitles = 0
        var episodeNamed = 0
        var expanded = 0
        for entry in entries {
            guard let name = subtitleFileName(entry.name) else { continue }
            expanded += entry.uncompressedSize
            guard expanded <= maxArchiveBytes else { throw Failure.tooLarge }
            let data = try contents(of: entry, in: bytes)
            subtitles += 1
            if data.count > (largest?.data.count ?? -1) { largest = (name, data) }
            guard let episode, let tag = EpisodeTag.parse(name) else { continue }
            episodeNamed += 1
            if tag.matches(episode), data.count > (largestForEpisode?.data.count ?? -1) {
                largestForEpisode = (name, data)
            }
        }
        if subtitles > 1, episodeNamed > 0 {
            guard let largestForEpisode else { throw Failure.noSubtitle }
            return largestForEpisode
        }
        guard let largest else { throw Failure.noSubtitle }
        return largest
    }

    /// The entry's file name when it is a subtitle; nil for folders, other files and macOS metadata.
    static func subtitleFileName(_ path: String) -> String? {
        let path = path.replacingOccurrences(of: "\\", with: "/")
        guard !path.hasSuffix("/") else { return nil }
        let components = path.split(separator: "/").map(String.init)
        guard let file = components.last, !file.hasPrefix("._"), !components.contains("__MACOSX") else { return nil }
        let ext = (file as NSString).pathExtension.lowercased()
        return textExtensions.contains(ext) ? file : nil
    }

    // MARK: Episode tags

    /// The season and episodes a file name is tagged with: `S01E02`, `S01E02E03`, `1x02`, `E02`.
    struct EpisodeTag: Equatable {
        var season: Int?
        var episodes: Set<Int>

        func matches(_ playing: Episode) -> Bool {
            episodes.contains(playing.episode) && (season == nil || playing.season == nil || season == playing.season)
        }

        static func parse(_ name: String) -> EpisodeTag? {
            if let m = firstMatch(#"(?i)(?<![a-z0-9])s(\d{1,2})[ ._-]*e(\d{1,3})(?:[ ._-]*e(\d{1,3}))?(?![0-9])"#, in: name) {
                let episodes = [m[1], m[2]].compactMap { $0.flatMap(Int.init) }
                return EpisodeTag(season: m[0].flatMap(Int.init), episodes: Set(episodes))
            }
            if let m = firstMatch(#"(?i)(?<![a-z0-9])(\d{1,2})x(\d{2,3})(?![0-9])"#, in: name),
               let episode = m[1].flatMap(Int.init) {
                return EpisodeTag(season: m[0].flatMap(Int.init), episodes: [episode])
            }
            if let m = firstMatch(#"(?i)(?<![a-z0-9])(?:episode|ep|e)[ ._-]?(\d{1,3})(?![0-9])"#, in: name),
               let episode = m[0].flatMap(Int.init) {
                return EpisodeTag(season: nil, episodes: [episode])
            }
            return nil
        }

        private static func firstMatch(_ pattern: String, in text: String) -> [String?]? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            return (1..<match.numberOfRanges).map { index in
                Range(match.range(at: index), in: text).map { String(text[$0]) }
            }
        }
    }

    // MARK: ZIP reading

    private struct Entry {
        var name: String
        var method: Int
        var compressedSize: Int
        var uncompressedSize: Int
        var localHeaderOffset: Int
    }

    private static func u16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
    private static func u32(_ b: [UInt8], _ i: Int) -> Int {
        Int(b[i]) | Int(b[i + 1]) << 8 | Int(b[i + 2]) << 16 | Int(b[i + 3]) << 24
    }

    private static func centralDirectory(_ b: [UInt8]) throws -> [Entry] {
        // The end record sits in the last 22 bytes plus a comment of up to 64 KiB.
        guard b.count >= 22 else { throw Failure.corrupt }
        var end = -1
        var i = b.count - 22
        let floor = max(0, b.count - 22 - 0xFFFF)
        while i >= floor {
            if b[i] == 0x50, b[i + 1] == 0x4B, b[i + 2] == 0x05, b[i + 3] == 0x06 { end = i; break }
            i -= 1
        }
        guard end >= 0 else { throw Failure.corrupt }
        let count = u16(b, end + 10)
        var offset = u32(b, end + 16)
        var entries: [Entry] = []
        for _ in 0..<count {
            guard offset + 46 <= b.count, u32(b, offset) == 0x0201_4B50 else { throw Failure.corrupt }
            let nameLength = u16(b, offset + 28)
            let extraLength = u16(b, offset + 30)
            let commentLength = u16(b, offset + 32)
            guard offset + 46 + nameLength <= b.count else { throw Failure.corrupt }
            // Legacy names may be in a local code page; only ASCII extensions and tags matter.
            let name = String(decoding: b[(offset + 46)..<(offset + 46 + nameLength)], as: UTF8.self)
            entries.append(Entry(
                name: name,
                method: u16(b, offset + 10),
                compressedSize: u32(b, offset + 20),
                uncompressedSize: u32(b, offset + 24),
                localHeaderOffset: u32(b, offset + 42)
            ))
            offset += 46 + nameLength + extraLength + commentLength
            guard entries.count <= maxEntries else { throw Failure.tooLarge }
        }
        return entries
    }

    private static func contents(of entry: Entry, in b: [UInt8]) throws -> Data {
        let header = entry.localHeaderOffset
        guard header + 30 <= b.count, u32(b, header) == 0x0403_4B50 else { throw Failure.corrupt }
        let start = header + 30 + u16(b, header + 26) + u16(b, header + 28)
        let end = start + entry.compressedSize
        guard start <= end, end <= b.count else { throw Failure.corrupt }
        let compressed = Array(b[start..<end])
        switch entry.method {
        case 0:
            return Data(compressed)
        case 8:
            guard entry.uncompressedSize <= maxArchiveBytes else { throw Failure.tooLarge }
            guard entry.uncompressedSize > 0 else { return Data() }
            var output = [UInt8](repeating: 0, count: entry.uncompressedSize)
            // COMPRESSION_ZLIB is raw DEFLATE (RFC 1951), which is what ZIP stores.
            let written = compression_decode_buffer(
                &output, output.count, compressed, compressed.count, nil, COMPRESSION_ZLIB
            )
            guard written == entry.uncompressedSize else { throw Failure.corrupt }
            return Data(output)
        default:
            throw Failure.unsupportedFormat
        }
    }
}

/// Hands an engine something it can load for each addon subtitle: the URL itself, or — when the
/// addon served a ZIP — the extracted subtitle written to a local file.
///
/// The engines fetch subtitle URLs themselves, so the archive has to be opened before they see
/// it. Only the first bytes decide; a plain subtitle keeps its URL and is fetched as before.
actor SubtitleArchiveResolver {
    static let shared = SubtitleArchiveResolver()

    private var resolved: [String: String] = [:]

    func loadableURL(for subtitle: Subtitle, episode: SubtitleArchive.Episode?) async -> String? {
        let key = "\(subtitle.url)#\(episode?.season ?? -1):\(episode?.episode ?? -1)"
        if let cached = resolved[key] { return cached }
        guard let url = URL(string: subtitle.url), url.scheme?.hasPrefix("http") == true else { return subtitle.url }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return subtitle.url }
        let result: String?
        if SubtitleArchive.isUnsupportedArchive(data) {
            result = nil
        } else if SubtitleArchive.isZip(data) {
            result = (try? SubtitleArchive.extract(data, episode: episode)).flatMap { write($0, key: key) }
        } else {
            result = subtitle.url
        }
        resolved[key] = result
        return result
    }

    private func write(_ file: (name: String, data: Data), key: String) -> String? {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SubtitleArchives", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let digest = SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let ext = (file.name as NSString).pathExtension.lowercased()
        let target = directory.appendingPathComponent("\(digest).\(ext.isEmpty ? "srt" : ext)")
        guard (try? file.data.write(to: target, options: .atomic)) != nil else { return nil }
        return target.absoluteString
    }
}
