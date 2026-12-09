import Foundation
import Observation

/// The question asked before a tracking addon is installed: upstream's
/// `TrackingAddonConsentController` (1.2.0-beta.5, 868e6a4f0).
///
/// One per install screen rather than one for the app. Upstream hosts a global one for its deep
/// links and its QR page; there are neither here, and a dialog hosted at the root would sit behind
/// the first-run walk-through, which is itself a full-screen cover.
@Observable
@MainActor
final class TrackingAddonConsent {
    struct Pending: Identifiable, Equatable {
        var installUrl: String
        var addon: Addon
        var id: String { installUrl }
    }

    /// What `install(url:consent:)` answers when the viewer cancels: nothing was installed, and
    /// nothing needs saying.
    struct Declined: Error {}

    private(set) var pending: Pending?
    @ObservationIgnored private var decision: CheckedContinuation<Bool, Never>?

    /// Raises the question and waits for the answer. A second request answers the first with no,
    /// as upstream's does.
    func request(installUrl: String, addon: Addon) async -> Bool {
        decision?.resume(returning: false)
        decision = nil
        pending = Pending(installUrl: installUrl, addon: addon)
        return await withCheckedContinuation { decision = $0 }
    }

    func install() { answer(true) }

    func dismiss() { answer(false) }

    private func answer(_ install: Bool) {
        pending = nil
        decision?.resume(returning: install)
        decision = nil
    }
}
