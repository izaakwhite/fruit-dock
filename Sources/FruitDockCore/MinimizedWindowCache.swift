/// One of an application's minimised windows, as last seen.
public struct MinimizedWindow: Hashable, Sendable {
    public var title: String

    /// Position in the application's window list when it was read. A hint for
    /// finding the window again, never proof of identity: the list is reordered
    /// as windows come forward. See `WindowPlacementRules.windowToRestore`.
    public var index: Int

    /// Where it will return to, in Accessibility coordinates. Tells two windows
    /// with the same title apart; nil when the application did not say.
    public var frame: ScreenRect?

    public init(title: String, index: Int, frame: ScreenRect? = nil) {
        self.title = title
        self.index = index
        self.frame = frame
    }
}

/// Remembers which windows are minimised, and which processes need asking again.
///
/// Asking is synchronous IPC into another process, so it happens off the main
/// thread and the dock draws from this instead. What is left to decide is the
/// bookkeeping — what to scan next, and which answers are already out of date
/// by the time they arrive — and that is a decision, so it lives here.
public struct MinimizedWindowCache: Sendable {
    private var windows: [Int32: [MinimizedWindow]] = [:]
    private var pending: Set<Int32> = []
    private var inFlight: Set<Int32> = []
    private var settling: Set<Int32> = []
    private var isScanning = false

    public init() {}

    public func windows(for pid: Int32) -> [MinimizedWindow] { windows[pid] ?? [] }

    public mutating func request(_ pids: some Sequence<Int32>) {
        pending.formUnion(pids)
    }

    /// The processes to scan now, or nil when there is nothing to do or a scan
    /// is already running. One at a time, so a burst of app switches collapses
    /// into a single follow-up scan rather than a queue of them.
    public mutating func nextBatch() -> Set<Int32>? {
        let batch = pending.subtracting(settling)
        guard !isScanning, !batch.isEmpty else { return nil }

        pending.subtract(batch)
        inFlight = batch
        isScanning = true
        return batch
    }

    /// Records a finished scan. Returns whether anything visible changed.
    ///
    /// A process missing from `results` did not answer, which is not the same
    /// as having no minimised windows, so what was known about it is kept.
    public mutating func complete(_ results: [Int32: [MinimizedWindow]]) -> Bool {
        isScanning = false
        var changed = false
        for (pid, found) in results where inFlight.contains(pid) {
            if windows(for: pid) != found { changed = true }
            windows[pid] = found.isEmpty ? nil : found
        }
        inFlight = []
        return changed
    }

    /// Notes that a window is on its way back to the screen.
    ///
    /// It still reads as minimised while it animates, so answers about its
    /// process are ignored until `endSettling` — otherwise the tile that was
    /// just clicked would reappear.
    public mutating func beginSettling(_ pid: Int32, restoredIndex: Int) {
        windows[pid]?.removeAll { $0.index == restoredIndex }
        settling.insert(pid)
        inFlight.remove(pid)
    }

    public mutating func endSettling(_ pid: Int32) {
        guard settling.remove(pid) != nil else { return }
        pending.insert(pid)
    }

    /// Drops a terminated process. Pids are reused, so nothing may linger.
    public mutating func forget(_ pid: Int32) {
        windows[pid] = nil
        pending.remove(pid)
        inFlight.remove(pid)
        settling.remove(pid)
    }
}
