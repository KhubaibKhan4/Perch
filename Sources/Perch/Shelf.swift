import AppKit
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// Files parked in the notch. Perch keeps references to the files; it never copies or moves them.
final class Shelf: ObservableObject {
    static let shared = Shelf()

    struct Item: Codable, Identifiable, Equatable {
        var id = UUID()
        var path: String
        var added = Date()
        var url: URL { URL(fileURLWithPath: path) }
        var name: String { FileManager.default.displayName(atPath: path) }
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var thumbnails: [UUID: NSImage] = [:]

    private let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Perch", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("shelf.json")
    }()

    init() {
        if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode([Item].self, from: data) {
            items = saved.filter { FileManager.default.fileExists(atPath: $0.path) }
        }
    }

    /// For renders only: shows these files without saving them.
    func setPreview(_ urls: [URL]) { items = urls.map { Item(path: $0.path) } }

    func add(_ urls: [URL]) {
        let existing = Set(items.map(\.path))
        let new = urls.filter { $0.isFileURL && !existing.contains($0.path) }.map { Item(path: $0.path) }
        guard !new.isEmpty else { return }
        withAnimation(Theme.spring) { items.append(contentsOf: new) }
        save()
    }

    func remove(_ id: UUID) {
        withAnimation(Theme.spring) { items.removeAll { $0.id == id } }
        thumbnails[id] = nil
        save()
    }

    func clear() {
        withAnimation(Theme.spring) { items.removeAll() }
        thumbnails.removeAll()
        save()
    }

    func thumbnail(for item: Item) -> NSImage {
        if let t = thumbnails[item.id] { return t }
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 112, height: 112),
                                                   scale: NSScreen.main?.backingScaleFactor ?? 2,
                                                   representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
            guard let image = rep?.nsImage else { return }
            DispatchQueue.main.async { self?.thumbnails[item.id] = image }
        }
        return NSWorkspace.shared.icon(forFile: item.path)
    }

    // MARK: Sharing

    func airDrop(_ items: [Item]) {
        guard let service = NSSharingService(named: .sendViaAirDrop) else { return }
        let urls = items.map(\.url)
        if service.canPerform(withItems: urls) { service.perform(withItems: urls) }
    }

    func reveal(_ items: [Item]) {
        NSWorkspace.shared.activateFileViewerSelecting(items.map(\.url))
    }

    func open(_ item: Item) { NSWorkspace.shared.open(item.url) }

    /// Reads dropped file URLs from drag-and-drop providers.
    static func load(_ providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { lock.lock(); urls.append(url); lock.unlock() }
                group.leave()
            }
        }
        group.notify(queue: .main) { completion(urls) }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: fileURL, options: .atomic) }
    }
}
