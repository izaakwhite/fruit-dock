import Testing
@testable import FruitDockCore

@Suite("Minimised window cache")
struct MinimizedWindowCacheTests {
    let report = MinimizedWindow(title: "Report", index: 0)
    let notes = MinimizedWindow(title: "Notes", index: 1)

    /// A cache that has finished one scan of process 1.
    func scanned(_ windows: [MinimizedWindow]) -> MinimizedWindowCache {
        var cache = MinimizedWindowCache()
        cache.request([1])
        _ = cache.nextBatch()
        _ = cache.complete([1: windows])
        return cache
    }

    @Test("A finished scan reports whether anything changed")
    func completeReportsChange() {
        var cache = scanned([report])
        #expect(cache.windows(for: 1) == [report])

        // An unchanged answer must not re-render the dock on every app switch.
        cache.request([1])
        _ = cache.nextBatch()
        let changed = cache.complete([1: [report]])
        #expect(!changed)
    }

    @Test("Requests made during a scan collapse into one follow-up")
    func oneScanAtATime() {
        var cache = MinimizedWindowCache()
        cache.request([1])
        #expect(cache.nextBatch() == [1])

        cache.request([2])
        cache.request([3, 2])
        #expect(cache.nextBatch() == nil)

        _ = cache.complete([:])
        #expect(cache.nextBatch() == [2, 3])
    }

    @Test("An app that does not answer keeps its tiles")
    func silenceIsNotEmptiness() {
        var cache = scanned([report])
        cache.request([1])
        _ = cache.nextBatch()

        let changed = cache.complete([:])
        #expect(!changed)
        #expect(cache.windows(for: 1) == [report])
    }

    @Test("A restored window's tile does not come back while it animates")
    func settlingIgnoresStaleAnswers() {
        var cache = scanned([report, notes])
        cache.request([1])
        _ = cache.nextBatch()

        // Restored while a scan is running, so that scan's answer is stale.
        cache.beginSettling(1, restoredIndex: 0)
        #expect(cache.windows(for: 1) == [notes])
        let changed = cache.complete([1: [report, notes]])
        #expect(!changed)
        #expect(cache.windows(for: 1) == [notes])

        cache.request([1])
        #expect(cache.nextBatch() == nil)

        // Checked once it has landed, whether or not anything else asks.
        cache.endSettling(1)
        #expect(cache.nextBatch() == [1])
    }

    @Test("A terminated app is forgotten even if its scan is still running")
    func forgetDropsInFlightAnswers() {
        var cache = scanned([report])
        cache.request([1])
        _ = cache.nextBatch()
        cache.forget(1)

        _ = cache.complete([1: [report]])
        #expect(cache.windows(for: 1).isEmpty)
    }
}

@Suite("Trash state")
struct TrashStateTests {
    @Test("Only what Finder would show counts as contents")
    func countsVisibleEntries() {
        #expect(!TrashState.isFull(linkCount: 2, hasFinderMetadata: false))
        #expect(!TrashState.isFull(linkCount: 3, hasFinderMetadata: true))
        #expect(TrashState.isFull(linkCount: 3, hasFinderMetadata: false))
        #expect(TrashState.isFull(linkCount: 5, hasFinderMetadata: true))
    }

    @Test("An unreadable Trash is drawn empty")
    func unreadable() {
        #expect(!TrashState.isFull(linkCount: nil, hasFinderMetadata: false))
    }

    @Test("Dark mode alone does not darken the Trash")
    func trashFollowsIconStyle() {
        #expect(!TrashState.usesDarkArtwork(iconStyle: nil, isDarkMode: true))
        #expect(TrashState.usesDarkArtwork(iconStyle: "RegularDark", isDarkMode: false))
        #expect(TrashState.usesDarkArtwork(iconStyle: "RegularAutomatic", isDarkMode: true))
        #expect(!TrashState.usesDarkArtwork(iconStyle: "RegularAutomatic", isDarkMode: false))
    }
}
