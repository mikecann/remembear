import Foundation

/// What Forget the Last Hour clears: from an hour before the click up to the
/// click. It can run after the pass that's under way, and what's recorded
/// after the click is kept.
public struct ForgetCut: Equatable, Sendable {
    public let since: Date
    public let until: Date

    public init(last interval: TimeInterval, now: Date = Date()) {
        since = now.addingTimeInterval(-interval)
        until = now
    }

    /// An event or summary window with any part inside the cut.
    public func overlaps(_ window: TimeWindow) -> Bool { window.end > since && window.start < until }

    /// A capture taken inside the cut. One still being embedded when Forget
    /// ran is dropped rather than written back to search.
    public func covers(_ date: Date) -> Bool { date >= since && date <= until }
}
