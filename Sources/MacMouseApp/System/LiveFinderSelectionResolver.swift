import AppKit
import ApplicationServices

enum LiveFinderSelectionResolver {
    static func queryLiveFinderContextAsync() async -> FinderSelection {
        await Task.detached(priority: .userInitiated) {
            queryLiveFinderContextSync()
        }.value
    }

    static func isFinderAutomationAuthorizedWithoutPrompting() -> Bool {
        let bundleID = "com.apple.finder"
        var targetDesc = AEAddressDesc()
        let createStatus = bundleID.withCString { cStr in
            AECreateDesc(DescType(typeApplicationBundleID), cStr, strlen(cStr), &targetDesc)
        }
        guard createStatus == noErr else { return false }
        defer { AEDisposeDesc(&targetDesc) }
        let perm = AEDeterminePermissionToAutomateTarget(
            &targetDesc,
            AEEventClass(typeWildCard),
            AEEventID(typeWildCard),
            false
        )
        return perm == noErr
    }

    private static func queryLiveFinderContextSync() -> FinderSelection {
        let empty = FinderSelection(currentDirectory: nil, selectedFiles: [])
        guard isFinderAutomationAuthorizedWithoutPrompting() else {
            return empty
        }

        // AppleEvent lists preserve newlines in Finder filenames.
        let scriptSource = """
        tell application "Finder"
            set selPaths to {}
            try
                set selItems to selection as alias list
                repeat with itemAlias in selItems
                    set end of selPaths to (POSIX path of itemAlias)
                end repeat
            end try
            set dirPath to ""
            try
                if (count of Finder windows) > 0 then
                    set targetDir to (target of front Finder window) as alias
                    set dirPath to (POSIX path of targetDir)
                end if
            end try
            return {dirPath, selPaths}
        end tell
        """

        guard let script = NSAppleScript(source: scriptSource) else {
            return empty
        }
        var errInfo: NSDictionary?
        let result = script.executeAndReturnError(&errInfo)
        guard errInfo == nil, result.numberOfItems >= 2 else {
            return empty
        }

        let fm = FileManager.default
        var currentDir: URL? = nil
        if let rawDir = result.atIndex(1)?.stringValue, !rawDir.isEmpty, rawDir.hasPrefix("/") {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: rawDir, isDirectory: &isDir), isDir.boolValue {
                currentDir = URL(fileURLWithPath: rawDir, isDirectory: true).standardizedFileURL
            }
        }

        var files: [URL] = []
        if let listDesc = result.atIndex(2), listDesc.numberOfItems > 0 {
            for idx in 1...listDesc.numberOfItems {
                if let path = listDesc.atIndex(idx)?.stringValue,
                   path.hasPrefix("/"),
                   fm.fileExists(atPath: path) {
                    files.append(URL(fileURLWithPath: path).standardizedFileURL)
                }
            }
        }

        return FinderSelection(currentDirectory: currentDir, selectedFiles: files)
    }
}
