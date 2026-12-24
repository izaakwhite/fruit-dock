extension DockCoordinator: DockDragHandling {
    public func pin(_ application: ApplicationInfo, at index: Int) {
        changeConfiguration { $0.pin(application, at: index) }
    }

    public func unpin(_ application: ApplicationInfo) {
        changeConfiguration { $0.unpin(application.bundleIdentifier) }
    }

    public func action(
        for files: [String], on element: DockElement, permitted: FileDropPermissions
    ) -> FileDropAction? {
        switch element {
        case .app(let entry):
            guard !files.isEmpty, applicationProvider.canOpen(files, with: entry.application)
            else { return nil }
            return .open(entry.application)

        case .folder(let folder):
            return FileDropRules.action(
                for: files.map(fileOperations.location(of:)),
                into: fileOperations.location(of: folder.path),
                permitted: permitted)

        case .trash:
            return FileDropRules.trashAction(
                for: files.map(fileOperations.location(of:)), permitted: permitted)

        case .minimizedWindow, .widget, .separator:
            return nil
        }
    }

    public func perform(_ action: FileDropAction, with files: [String], on displayID: DisplayID?) {
        // The Trash tile shows whether it is full, and nothing else announces
        // that it changed.
        let refresh: () -> Void = { [weak self] in self?.refreshContents() }

        switch action {
        case .open(let application):
            applicationProvider.open(files, with: application, on: displayID)
        case .move(let folder):
            fileOperations.transfer(files, into: folder, copying: false, completion: refresh)
        case .copy(let folder):
            fileOperations.transfer(files, into: folder, copying: true, completion: refresh)
        case .trash:
            fileOperations.trash(files, completion: refresh)
        }
    }
}
