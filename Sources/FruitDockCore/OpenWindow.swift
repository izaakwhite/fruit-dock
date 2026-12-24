/// One of an application's windows, as its dock menu lists it.
public struct OpenWindow: Hashable, Sendable {
    public var title: String
    /// Where it was in the application's window list: a hint for finding it
    /// again, as in `MinimizedWindow`.
    public var index: Int
    public var isMain: Bool
    public var isMinimized: Bool

    public init(title: String, index: Int, isMain: Bool = false, isMinimized: Bool = false) {
        self.title = title
        self.index = index
        self.isMain = isMain
        self.isMinimized = isMinimized
    }
}
