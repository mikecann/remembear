import Foundation

/// Keeps summary passes from piling up behind each other.
///
/// The summarizer is kicked every minute and on wake. During a catch-up
/// after an outage a pass takes minutes (1 Dec 2026: 12 windows in about
/// 2.5 min), and every kick used to queue another full pass, so about 40
/// were waiting by the end and a Forget the Last Hour waited behind them
/// all. Now a kick while a pass runs only asks for one more pass once it
/// ends: a catch-up still runs passes back to back, and nothing else queues.
public struct PassGate: Sendable {
    private var running = false
    private var again = false

    public init() {}

    /// A kick. True: start a pass now. False: one is running, and another
    /// starts as soon as it ends.
    public mutating func kick() -> Bool {
        if running {
            again = true
            return false
        }
        running = true
        return true
    }

    /// A pass ended. True: start the next one now, as it was kicked meanwhile.
    public mutating func passEnded() -> Bool {
        if again {
            again = false
            return true
        }
        running = false
        return false
    }
}
