import Foundation

/// ClearKey DRM keys handed out by addons, and how mpv is told them.
///
/// Port of upstream's `toStreamClearKeys` and `clearKeyLavfOptions` (1.2.0-beta.5, 89520996,
/// c32f495e). `behaviorHints.clearKeys` comes as a `{kid: key}` object, a `[{kid, k}]` array or a
/// `kid:key,kid:key` string; each side is hex (UUID dashes allowed) or base64/base64url, and must
/// be 16 bytes. Invalid pairs are dropped; nil when none is left.
///
/// Only mpv plays these: FFmpeg's CENC decryption reads the keys from a demuxer option. AetherEngine
/// exposes neither demuxer options nor decryption, so `PlayerEngineRouting` sends a ClearKey stream
/// to mpv, and external players are not offered it — the same exclusions upstream makes.
enum ClearKeys {
    static func normalise(_ value: AnyJSONValue?) -> String? {
        let pairs: [(String?, String?)]
        switch value {
        case .string(let text):
            pairs = text.split(whereSeparator: { $0 == "," || $0 == ";" }).map { pair in
                let parts = pair.split(separator: ":", maxSplits: 1).map(String.init)
                return (parts.first, parts.count > 1 ? parts[1] : nil)
            }
        case .object(let object):
            pairs = object.sorted { $0.key < $1.key }.map { ($0.key, $0.value.stringValue) }
        case .array(let items):
            pairs = items.compactMap { item in
                guard case .object(let entry) = item else { return nil }
                return (entry["kid"]?.stringValue, entry["k"]?.stringValue)
            }
        default:
            return nil
        }
        var seen = Set<String>()
        let normalised = pairs.compactMap { kid, key -> String? in
            guard let kid = hex(kid), let key = hex(key) else { return nil }
            let pair = "\(kid):\(key)"
            return seen.insert(pair).inserted ? pair : nil
        }
        return normalised.isEmpty ? nil : normalised.joined(separator: ",")
    }

    /// One key or key id as 32 lower-case hex digits, from hex or base64(url).
    static func hex(_ value: String?) -> String? {
        let text = value?.trimmingCharacters(in: .whitespaces) ?? ""
        let compact = text.replacingOccurrences(of: "-", with: "")
        if compact.count == 32, compact.allSatisfy(\.isHexDigit) { return compact.lowercased() }
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let bytes = Data(base64Encoded: base64), bytes.count == 16 else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// mpv's `demuxer-lavf-o` value: the DASH demuxer (`cenc_decryption_keys`) and the MP4 one
    /// (`decryption_keys`) each read their own option. `%n%` quoting keeps FFmpeg's own `=` and
    /// `:` separators inside one mpv key-value entry.
    static func lavfOptions(_ clearKeys: String) -> String {
        let keys = clearKeys.split(separator: ",")
            .map { $0.replacingOccurrences(of: ":", with: "=") }
            .joined(separator: ":")
        let count = keys.utf8.count
        return "cenc_decryption_keys=%\(count)%\(keys),decryption_keys=%\(count)%\(keys)"
    }
}

private extension AnyJSONValue {
    var stringValue: String? {
        if case .string(let text) = self { return text }
        return nil
    }
}
