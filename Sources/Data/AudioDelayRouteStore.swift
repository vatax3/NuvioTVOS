import AVFoundation
import Foundation
import Observation

/// Identifies the active tvOS audio output route so per-device audio delay stays separate
/// across HDMI / eARC receivers, AirPlay speakers, and Bluetooth headphones (AirPods).
///
/// Port of upstream's `AudioOutputRouteDetector` / `AudioOutputRoute` adapted to
/// `AVAudioSession.currentRoute`.
struct AudioOutputRoute: Equatable, Hashable, Sendable {
    let key: String
    let displayName: String
    let isBluetooth: Bool

    static let fallback = AudioOutputRoute(key: "default", displayName: "Default", isBluetooth: false)

    /// Pure constructor for deterministic key formatting and unit tests.
    static func from(
        portType: String,
        uid: String?,
        portName: String?,
        isBluetooth: Bool
    ) -> AudioOutputRoute {
        let normalizedType = portType
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "_")
        let cleanUid = uid?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanName = portName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let identifier: String
        if !cleanUid.isEmpty {
            identifier = cleanUid.lowercased()
        } else if !cleanName.isEmpty {
            identifier = cleanName.lowercased()
        } else {
            identifier = "default"
        }

        let key = normalizedType.isEmpty ? identifier : "\(normalizedType):\(identifier)"
        let label = !cleanName.isEmpty ? cleanName : (normalizedType.isEmpty ? "Default" : normalizedType.uppercased())
        return AudioOutputRoute(key: key, displayName: label, isBluetooth: isBluetooth)
    }

    static func current() -> AudioOutputRoute {
        guard let output = AVAudioSession.sharedInstance().currentRoute.outputs.first else {
            return .fallback
        }
        let bluetoothTypes: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE]
        return from(
            portType: output.portType.rawValue,
            uid: output.uid,
            portName: output.portName,
            isBluetooth: bluetoothTypes.contains(output.portType)
        )
    }
}

/// Per-profile, device-local storage of audio delay offsets keyed by output route.
///
/// Port of upstream's `AudioDelayRouteDataStore.kt` (`audio_delay_route_preference`, key
/// `delay_ms|<routeKey>`, removing the entry when the offset returns to 0 ms). Kept local to
/// the Apple TV rather than synced across devices because HDMI/Bluetooth latency belongs to
/// the hardware attached to this television.
@Observable
@MainActor
final class AudioDelayRouteStore: PreferenceStore {
    init(defaults: UserDefaults = .standard) {
        super.init(namespace: "audio_delay_route_preference", defaults: defaults)
    }

    private func storageKey(for routeKey: String) -> String {
        "delay_ms|\(routeKey)"
    }

    func delayMs(for routeKey: String) -> Int? {
        let key = storageKey(for: routeKey)
        guard storedValue(key) != nil else { return nil }
        return int(key, default: 0)
    }

    func delaySeconds(for routeKey: String) -> Double {
        Double(delayMs(for: routeKey) ?? 0) / 1000.0
    }

    func saveDelayMs(_ delayMs: Int?, for routeKey: String) {
        let key = storageKey(for: routeKey)
        if let delayMs, delayMs != 0 {
            setInt(key, delayMs)
        } else {
            remove(key)
        }
    }

    func saveDelaySeconds(_ seconds: Double, for routeKey: String) {
        let ms = Int((seconds * 1000.0).rounded())
        saveDelayMs(ms, for: routeKey)
    }
}
