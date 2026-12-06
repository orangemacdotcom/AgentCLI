import AppKit
import SwiftTerm
import UniformTypeIdentifiers

/// A terminal that accepts files and images dragged onto it, like Terminal.app does.
///
/// Dropped items are pasted into the session as shell-escaped paths, through the same
/// path as ⌘V (bracketed paste). Claude Code turns a pasted image path into an image
/// attachment, and any other path into text Claude can read.
///
/// - Files and folders from Finder are pasted as their paths.
/// - Files promised by another app (for example Mail attachments or Photos) are
///   saved to a temporary folder first.
/// - Image data without a file (for example from a browser or a screenshot thumbnail)
///   is saved as a PNG in that folder first.
final class DroppableTerminalView: LocalProcessTerminalView {
    /// Where promised files and image data are written. macOS clears it eventually.
    static let dropFolder: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("AgentCLI-Drops", isDirectory: true)

    private let promiseQueue: OperationQueue = {
        let q = OperationQueue()
        q.qualityOfService = .userInitiated
        return q
    }()

    override init(frame: CGRect, font: NSFont?, options: TerminalOptions) {
        super.init(frame: frame, font: font, options: options)
        registerForDraggedTypes([.fileURL, .png, .tiff] + NSFilePromiseReceiver.readableDraggedTypes.map {
            NSPasteboard.PasteboardType($0)
        })
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: NSDraggingDestination

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        canAccept(sender.draggingPasteboard) ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        canAccept(sender.draggingPasteboard) ? .copy : []
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        canAccept(sender.draggingPasteboard)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard

        // 1. Real files and folders (Finder, Desktop, most apps).
        if let urls = pb.readObjects(forClasses: [NSURL.self],
                                     options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            paste(urls)
            return true
        }

        // 2. Files another app will write on request (Mail, Photos, some browsers).
        if let promises = pb.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver],
           !promises.isEmpty, let folder = Self.makeDropFolder() {
            receive(promises, into: folder)
            return true
        }

        // 3. Image data with no file behind it.
        if let image = NSImage(pasteboard: pb), let url = Self.savePNG(image) {
            paste([url])
            return true
        }
        return false
    }

    // MARK: Helpers

    private func canAccept(_ pb: NSPasteboard) -> Bool {
        if pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) { return true }
        if pb.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil) { return true }
        return NSImage.canInit(with: pb)
    }

    private func receive(_ promises: [NSFilePromiseReceiver], into folder: URL) {
        let group = DispatchGroup()
        let lock = NSLock()
        var received: [(Int, URL)] = []
        for (index, promise) in promises.enumerated() {
            group.enter()
            promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: promiseQueue) { url, error in
                if error == nil { lock.lock(); received.append((index, url)); lock.unlock() }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            let urls = received.sorted { $0.0 < $1.0 }.map(\.1)
            if !urls.isEmpty { self?.paste(urls) }
        }
    }

    /// Pastes the paths, escaped the way Terminal.app escapes dropped files, followed by
    /// a space so you can keep typing.
    private func paste(_ urls: [URL]) {
        let text = urls.map { Self.shellEscaped($0.path) }.joined(separator: " ") + " "
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(self)
        pasteText(text)
    }

    static func shellEscaped(_ path: String) -> String {
        let special = Set(" \t\n!\"#$&'()*,;<=>?[\\]^`{|}~")
        var out = ""
        // Control characters (a newline or tab in a file name, for example) are dropped: pasted
        // into the terminal, a newline would act like pressing Return.
        let printable = String(String.UnicodeScalarView(path.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        }))
        for ch in printable {
            if special.contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }

    private static func makeDropFolder() -> URL? {
        do {
            try FileManager.default.createDirectory(at: dropFolder, withIntermediateDirectories: true)
            return dropFolder
        } catch { return nil }
    }

    private static func savePNG(_ image: NSImage) -> URL? {
        guard let folder = makeDropFolder(),
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current,
                                               formatOptions: [.withFullDate, .withTime, .withColonSeparatorInTime])
            .replacingOccurrences(of: ":", with: ".")
        let url = folder.appendingPathComponent("dropped-image-\(stamp)-\(UUID().uuidString.prefix(4)).png")
        do { try png.write(to: url, options: .atomic); return url } catch { return nil }
    }
}
