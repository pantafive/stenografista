import Foundation

enum UnreadableFile {
    static func setAside(_ path: String) {
        let files = FileManager.default
        let file = URL(fileURLWithPath: path)
        let stem = file.deletingPathExtension().path + ".unreadable"
        var kept = "\(stem).\(file.pathExtension)"
        var number = 1
        while files.fileExists(atPath: kept) {
            if files.contentsEqual(atPath: path, andPath: kept) { return }
            number += 1
            kept = "\(stem)-\(number).\(file.pathExtension)"
        }
        do {
            let nextSaveWouldBeUnreadableToo = !files.isReadableFile(atPath: path)
            let staysInPlaceUntilTheNextSave = !nextSaveWouldBeUnreadableToo && (try? files.linkItem(atPath: path, toPath: kept)) != nil
            if !staysInPlaceUntilTheNextSave { try files.moveItem(atPath: path, toPath: kept) }
            Log.info("Could not read \(file.lastPathComponent), kept it as \(URL(fileURLWithPath: kept).lastPathComponent)", tag: "Storage")
        } catch {
            Log.info("Could not keep the unreadable \(file.lastPathComponent): \(error)", tag: "Storage")
        }
    }
}
