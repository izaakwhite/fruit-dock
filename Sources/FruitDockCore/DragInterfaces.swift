/// Moves files about on the user's behalf.
///
/// Implementations must never replace an existing file, and must only trash
/// recoverably.
@MainActor
public protocol FileOperating: AnyObject {
    func location(of path: String) -> FileLocation

    /// Puts `files` in `folder`, renaming any whose name is taken there.
    /// `completion` runs whether or not everything succeeded.
    func transfer(
        _ files: [String], into folder: String, copying: Bool, completion: @escaping () -> Void)

    func trash(_ files: [String], completion: @escaping () -> Void)
}

/// What a dock surface asks of the coordinator during a drag.
///
/// Apart from `DockActionHandling` because only the code tracking drags needs
/// it.
@MainActor
public protocol DockDragHandling: AnyObject {
    /// Holds changes to every dock until the matching `endDrag()`, so that no
    /// tile moves or vanishes under the pointer. Calls must balance.
    func beginDrag()
    func endDrag()

    /// Pins an application at a position among the pinned ones.
    func pin(_ application: ApplicationInfo, at index: Int)
    func unpin(_ application: ApplicationInfo)

    /// What dropping `files` on `element` would do, or nil if it is refused.
    func action(
        for files: [String], on element: DockElement, permitted: FileDropPermissions
    ) -> FileDropAction?
    func perform(_ action: FileDropAction, with files: [String], on displayID: DisplayID?)
}
