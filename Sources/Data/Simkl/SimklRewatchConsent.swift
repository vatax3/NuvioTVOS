import Foundation
import Observation

/// What the viewer said about recording a rewatch, asked before the playback it is about —
/// upstream's `SimklRewatchConsentRepository` (1.2.0-beta.4).
///
/// Ask mode writes from it at the end of a playback, so an answer outlives the question: a yes for a
/// series covers its episodes until the account runs a session for it, and a no keeps the series
/// quiet for the rest of the app run. Nothing reaches the disk, and the next run asks against what
/// the account holds then. One per profile (`ProfileScopedRoot`), which is how another profile
/// inherits neither a yes nor a no; sign-out clears it.
@Observable
@MainActor
final class SimklRewatchConsent {
    struct Question: Equatable, Identifiable {
        var seriesKey: String
        var title: String
        var id: String { seriesKey }
    }

    private(set) var question: Question?
    /// True once the prompt drew the current question: the wait tells a question the viewer can see
    /// from one that never reached the screen.
    private(set) var questionShown = false

    @ObservationIgnored private var granted: Set<String> = []
    @ObservationIgnored private var declined: Set<String> = []
    @ObservationIgnored private var dismissed: Set<String> = []
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []

    /// The series an answer is about, whatever episode is playing: the run it opens covers the ones
    /// that follow.
    nonisolated static func seriesKey(contentType: String, contentId: String) -> String {
        "\(contentType.lowercased())|\(contentId.trimmingCharacters(in: .whitespaces).lowercased())"
    }

    func markShown() { questionShown = true }

    /// `ask`: raised unless the series was already answered or is the open question.
    func ask(_ question: Question) {
        let key = question.seriesKey
        guard !granted.contains(key), !declined.contains(key), !dismissed.contains(key),
              self.question?.seriesKey != key
        else { return }
        questionShown = false
        self.question = question
    }

    /// `askAndAwait`: the stream screen holds the launch until the question is answered. The timeout
    /// only covers a question that never reached the screen, so a broken prompt cannot block
    /// playback; an unanswered visible one keeps it waiting.
    func askAndAwait(_ question: Question, timeout: Duration = .seconds(10)) async {
        ask(question)
        guard self.question?.seriesKey == question.seriesKey else { return }
        let key = question.seriesKey
        Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard let self, self.question?.seriesKey == key, !self.questionShown else { return }
            self.dismissed.insert(key)
            self.close()
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Yes: the series may be written into a run until the account has one.
    func grant() {
        guard let question else { return }
        granted.insert(question.seriesKey)
        close()
    }

    /// No: the series stays out of the account for the rest of the app run.
    func decline() {
        guard let question else { return }
        declined.insert(question.seriesKey)
        close()
    }

    /// Menu: remembered for the playback that raised it, so a pause and its resume do not ask again.
    func dismiss() {
        guard let question else { return }
        dismissed.insert(question.seriesKey)
        close()
    }

    func clearDismissal(_ seriesKey: String) { dismissed.remove(seriesKey) }

    func isGranted(_ seriesKey: String) -> Bool { granted.contains(seriesKey) }

    /// The account runs the series now: the yes has done its job, and the next run asks again.
    func releaseGrant(_ seriesKey: String) { granted.remove(seriesKey) }

    func clear() {
        granted = []
        declined = []
        dismissed = []
        close()
    }

    private func close() {
        question = nil
        questionShown = false
        let pending = waiters
        waiters = []
        pending.forEach { $0.resume() }
    }
}
