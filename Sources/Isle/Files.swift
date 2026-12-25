import SwiftUI
import QuickLookThumbnailing
import AppKit
import Observation
import UniformTypeIdentifiers

/// Kernel-driven folder watcher: reports names that appear, idle otherwise.
@MainActor
final class FolderWatcher {
    private var source: DispatchSourceFileSystemObject?
    private var known: Set<String> = []

    init(_ url: URL, onNew: @escaping @MainActor (URL) -> Void) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        known = Self.names(url)
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        s.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = Self.names(url)
                for n in now.subtracting(self.known) { onNew(url.appendingPathComponent(n)) }
                self.known = now
            }
        }
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
    }

    private static func names(_ url: URL) -> Set<String> {
        let all = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return Set(all.filter { !$0.hasPrefix(".") && !["crdownload", "download", "part", "tmp"].contains(($0 as NSString).pathExtension) })
    }
}

@MainActor @Observable
final class Shelf {
    var items: [URL] = (UserDefaults.standard.stringArray(forKey: "shelf") ?? []).map { URL(fileURLWithPath: $0) } {
        didSet { UserDefaults.standard.set(items.map(\.path), forKey: "shelf") }
    }
    var downloads: [URL] = []
    var problem: String?
    @ObservationIgnored private var watchers: [FolderWatcher] = []
    private var folder: URL { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }

    func start() {
        items.removeAll { !FileManager.default.fileExists(atPath: $0.path) }
        watchers = [
            FolderWatcher(folder) { url in
                Services.shared.island.flash(Activity(icon: "arrow.down.circle.fill", title: url.lastPathComponent, detail: "Added to Downloads", tint: .blue, tab: .files))
            },
            FolderWatcher(URL(fileURLWithPath: "/Applications")) { url in
                guard url.pathExtension == "app" else { return }
                Services.shared.island.flash(Activity(icon: "checkmark.seal.fill", title: url.deletingPathExtension().lastPathComponent, detail: "App installed", tint: .green, tab: .dev))
            },
        ]
    }

    func refreshDownloads() {
        var urls: [URL] = []
        do {
            urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.addedToDirectoryDateKey], options: .skipsHiddenFiles)
            problem = nil
        } catch {
            problem = error.localizedDescription
            NSLog("Isle downloads: %@", "\(error)")
        }
        func added(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate ?? .distantPast }
        downloads = urls.map { ($0, added($0)) }.sorted { $0.1 > $1.1 }.prefix(8).map(\.0)
    }

    func accept(_ providers: [NSItemProvider]) {
        for p in providers {
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in
                    let shelf = Services.shared.shelf
                    if !shelf.items.contains(url) { shelf.items.insert(url, at: 0) }
                }
            }
        }
    }

    func airdrop() { NSSharingService(named: .sendViaAirDrop)?.perform(withItems: items) }
}

struct FileChip: View {
    let url: URL
    var removable = false
    @State private var preview: NSImage?

    var body: some View {
        VStack(spacing: 4) {
            Group {
                if let preview {
                    Image(nsImage: preview).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .shadow(color: .black.opacity(0.4), radius: 3, y: 2)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().aspectRatio(contentMode: .fit)
                }
            }
            .frame(width: 66, height: 38)
            Text(url.lastPathComponent).font(.system(size: 9, weight: .medium)).lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 5)
        .frame(width: 80, height: 62)
        .modifier(Card(radius: 10))
        .contentShape(Rectangle())
        .onTapGesture { NSWorkspace.shared.open(url) }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url.path, forType: .string) }
            if removable { Button("Remove from Shelf") { Services.shared.shelf.items.removeAll { $0 == url } } }
        }
        .help(url.lastPathComponent)
        .task(id: url) {
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 66, height: 38), scale: 2, representationTypes: .thumbnail)
            preview = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
        }
    }
}

struct FilesTab: View {
    var dropping: Bool
    private var shelf: Shelf { Services.shared.shelf }
    private let tint = Tab.files.accent

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Heading(title: "Shelf", icon: "tray.full.fill", tint: tint, count: shelf.items.count)
                Spacer()
                if !shelf.items.isEmpty {
                    Button("AirDrop") { shelf.airdrop() }.buttonStyle(PillButtonStyle(tint: tint))
                    Button("Clear") { shelf.items = [] }.buttonStyle(PillButtonStyle())
                }
            }
            ScrollView(.horizontal) {
                HStack { ForEach(shelf.items, id: \.self) { FileChip(url: $0, removable: true) } }.padding(.horizontal, 5)
            }
            .frame(maxWidth: .infinity).frame(height: 70)
            .overlay {
                if shelf.items.isEmpty {
                    Label(dropping ? "Let go to keep it here" : "Drop files here to keep them handy", systemImage: "arrow.down.doc.fill")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(dropping ? 1 : 0.65))
                        .allowsHitTesting(false)
                }
            }
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tint.opacity(dropping ? 0.35 : 0.12)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(dropping ? .white : tint.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])).allowsHitTesting(false))
            Heading(title: "Recent downloads", icon: "arrow.down.circle.fill", tint: tint)
            if let problem = shelf.problem {
                Text("\(problem) Allow Isle under Privacy & Security → Files and Folders.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2).frame(height: 62)
            } else {
                ScrollView(.horizontal) { HStack(spacing: 6) { ForEach(shelf.downloads, id: \.self) { FileChip(url: $0) } } }.frame(height: 62)
            }
        }
        .scrollIndicators(.never)
        .onAppear { shelf.refreshDownloads() }
    }
}
