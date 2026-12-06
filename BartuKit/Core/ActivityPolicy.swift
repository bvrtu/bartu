import Foundation

/// How an activity behaves in arbitration, beyond its priority. Every
/// activity has one; `ActivityPolicy.standard(for:)` gives the defaults, and
/// modules override only what differs.
struct ActivityPolicy: Equatable, Sendable {
    /// Can something else take the island while this one is shown?
    enum Interruptibility: Equatable, Sendable {
        /// Any higher priority takes over (the default).
        case byHigherPriority
        /// Only activities at or above this level take over; others wait
        /// (e.g. an approval request shouldn't be covered by music).
        case onlyAtOrAbove(ActivityPriority)
    }

    /// What happens when a higher priority covers it.
    enum RestorationPolicy: Equatable, Sendable {
        /// Comes back when the cover ends (music → notification → music).
        case restore
        /// Ends when covered (a track-change peek isn't worth restoring).
        case discardWhenCovered
    }

    /// While the user interacts with it, which arrivals may take over.
    enum InteractionLock: Equatable, Sendable {
        /// Interaction doesn't protect it.
        case none
        /// While locked, only activities at or above this level take over;
        /// the rest wait until the lock is released.
        case deferBelow(ActivityPriority)
    }

    /// Submitting the same id again.
    enum CoalescingPolicy: Equatable, Sendable {
        /// Replace content and count as new for the tie-break (a fresh event).
        case refresh
        /// Replace content but keep its place among equals (progress ticks,
        /// the idle glance updating under the pointer).
        case keepPosition
    }

    /// How it goes away.
    enum DismissalPolicy: Equatable, Sendable {
        /// Its TTL (submit `duration`) or its source ending it.
        case automatic
        /// Never times out, whatever duration was submitted: only the user
        /// or its source ends it.
        case userOrSource
    }

    var priority: ActivityPriority
    var interruptibility: Interruptibility = .byHigherPriority
    var restoration: RestorationPolicy = .restore
    var interactionLock: InteractionLock = .none
    var coalescing: CoalescingPolicy = .refresh
    var dismissal: DismissalPolicy = .automatic

    /// Defaults per priority, matching the product's behavior.
    static func standard(for priority: ActivityPriority) -> ActivityPolicy {
        var policy = ActivityPolicy(priority: priority)
        switch priority {
        case .passiveMedia:
            // Scrubbing / the expanded player: notifications wait; urgent
            // things (privacy, approvals) still come through.
            policy.interactionLock = .deferBelow(.urgent)
        case .trackChange:
            policy.restoration = .discardWhenCovered
        case .notification:
            // Hovering / expanding a notification: a newer one waits.
            policy.interactionLock = .deferBelow(.urgent)
        case .urgent:
            // Dashboards and user-invoked results: covered only by privacy.
            policy.interruptibility = .onlyAtOrAbove(.criticalPrivacy)
            policy.interactionLock = .deferBelow(.criticalPrivacy)
        case .ambient:
            policy.coalescing = .keepPosition
        default:
            break
        }
        return policy
    }

    /// Whether an arrival at `arrival` priority may take the island from an
    /// activity with this policy (equal priority: the newer one wins, as
    /// before), given whether the user is interacting with it.
    func allowsTakeover(by arrival: ActivityPriority, interacting: Bool) -> Bool {
        if interacting, case .deferBelow(let threshold) = interactionLock, arrival < threshold { return false }
        switch interruptibility {
        case .byHigherPriority: return arrival >= priority
        case .onlyAtOrAbove(let threshold): return arrival >= threshold
        }
    }
}
