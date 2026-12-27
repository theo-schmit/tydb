import Observation

/// Review mode's decisions (the site's review-actions.tsx). A decision shows at once and is sent behind it; one meme's
/// changes go one after the other, so keep, undo, delete tapped in a hurry end as the last tap says.
@MainActor @Observable
final class ReviewStore {
    static let shared = ReviewStore()
    enum Decision { case kept, deleted }

    /// What the reader decided.
    private(set) var decisions: [String: Decision] = [:]
    /// Memes left in the queue, as the server last said.
    private(set) var count: Int?
    /// What the server has, and what it gave to undo that.
    @ObservationIgnored private var saved: [String: (decision: Decision, receipt: ReviewReceipt)] = [:]
    @ObservationIgnored private var sending: Set<String> = []

    func counted(_ n: Int) { if sending.isEmpty { count = n } }

    /// Review mode opens afresh: what was decided last time has left the queue, or has been flagged again since.
    func begin() {
        decisions = decisions.filter { sending.contains($0.key) }
        saved = saved.filter { sending.contains($0.key) }
    }

    func decide(_ id: String, _ decision: Decision?, source: any FeedSource, failed: @escaping () -> Void) {
        decisions[id] = decision
        guard sending.insert(id).inserted else { return }      // the one under way goes on to this
        Task {
            defer { sending.remove(id) }
            while decisions[id] != saved[id]?.decision {
                do {
                    if let was = saved[id] {
                        count = try await source.review(id, was.decision == .kept ? .unkeep : .undelete, undoing: was.receipt).count
                        saved[id] = nil
                    } else if let want = decisions[id] {
                        let receipt = try await source.review(id, want == .kept ? .keep : .delete, undoing: nil)
                        count = receipt.count
                        saved[id] = (want, receipt)
                    }
                } catch {
                    decisions[id] = saved[id]?.decision     // it did not happen, so it must not look as if it had
                    return failed()
                }
            }
        }
    }
}
