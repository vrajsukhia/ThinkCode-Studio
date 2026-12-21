import AppKit
import Foundation

final class BookmarkService {
    static let shared = BookmarkService()

    private let recentProjectsKey = "ThinkCodeStudio.recentProjects.v1"
    private let activeProjectPathKey = "ThinkCodeStudio.activeProjectPath.v1"
    private var activeScopedURL: URL?

    private init() {}

    deinit {
        stopAccessingActiveProject()
    }

    @MainActor
    func pickProjectFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Open Project Folder"
        panel.message = "Grant ThinkCode Studio permission to read and write files in this project folder."
        panel.prompt = "Grant Access"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.showsHiddenFiles = false

        guard panel.runModal() == .OK, let url = panel.url else {
            return nil
        }
        return url
    }

    func createBookmarkData(for url: URL) -> Data? {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        if let data = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            return data
        }

        return try? url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    func resolveBookmark(_ data: Data) -> (url: URL, isStale: Bool)? {
        var isStale = false
        if let url = try? URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope, .withoutUI],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) {
            return (url, isStale)
        }

        isStale = false
        if let url = try? URL(
            resolvingBookmarkData: data,
            options: [.withoutUI],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) {
            return (url, isStale)
        }

        return nil
    }

    @discardableResult
    func beginAccessing(_ url: URL) -> Bool {
        if activeScopedURL?.standardizedFileURL == url.standardizedFileURL {
            return true
        }
        stopAccessingActiveProject()
        let started = url.startAccessingSecurityScopedResource()
        activeScopedURL = url
        UserDefaults.standard.set(url.standardizedFileURL.path, forKey: activeProjectPathKey)
        return started || FileManager.default.isReadableFile(atPath: url.path)
    }

    func stopAccessingActiveProject() {
        if let activeScopedURL {
            activeScopedURL.stopAccessingSecurityScopedResource()
            self.activeScopedURL = nil
        }
    }

    func saveProject(_ url: URL, autoAllowReads: Bool = false) {
        var list = loadRecentProjects()
        let normalizedPath = url.standardizedFileURL.path
        let bookmark = createBookmarkData(for: url) ?? Data()

        if let idx = list.firstIndex(where: { $0.path == normalizedPath }) {
            list[idx] = RecentProject(
                name: url.lastPathComponent,
                path: normalizedPath,
                bookmarkData: bookmark.isEmpty ? list[idx].bookmarkData : bookmark,
                lastOpened: Date(),
                autoAllowReads: autoAllowReads
            )
        } else {
            list.insert(
                RecentProject(
                    name: url.lastPathComponent,
                    path: normalizedPath,
                    bookmarkData: bookmark,
                    lastOpened: Date(),
                    autoAllowReads: autoAllowReads
                ),
                at: 0
            )
        }

        list.sort { $0.lastOpened > $1.lastOpened }
        if list.count > 12 {
            list = Array(list.prefix(12))
        }

        if let encoded = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(encoded, forKey: recentProjectsKey)
        }
        UserDefaults.standard.set(normalizedPath, forKey: activeProjectPathKey)
    }

    func updateAutoAllowReads(_ allow: Bool, for url: URL) {
        var list = loadRecentProjects()
        let normalizedPath = url.standardizedFileURL.path
        if let idx = list.firstIndex(where: { $0.path == normalizedPath }) {
            list[idx].autoAllowReads = allow
            if let encoded = try? JSONEncoder().encode(list) {
                UserDefaults.standard.set(encoded, forKey: recentProjectsKey)
            }
        }
    }

    func loadRecentProjects() -> [RecentProject] {
        guard let data = UserDefaults.standard.data(forKey: recentProjectsKey),
              let list = try? JSONDecoder().decode([RecentProject].self, from: data) else {
            return []
        }
        return list
    }

    func restoreLastProject() -> (url: URL, autoAllowReads: Bool)? {
        let recents = loadRecentProjects()
        let targetPath = UserDefaults.standard.string(forKey: activeProjectPathKey)

        let candidate = recents.first(where: { $0.path == targetPath }) ?? recents.first
        guard let project = candidate else { return nil }

        if !project.bookmarkData.isEmpty, let resolved = resolveBookmark(project.bookmarkData) {
            guard FileManager.default.fileExists(atPath: resolved.url.path) else { return nil }
            if resolved.isStale {
                saveProject(resolved.url, autoAllowReads: project.autoAllowReads)
            }
            _ = beginAccessing(resolved.url)
            return (resolved.url, project.autoAllowReads)
        }

        let fallbackURL = URL(fileURLWithPath: project.path, isDirectory: true)
        guard FileManager.default.fileExists(atPath: fallbackURL.path) else { return nil }
        _ = beginAccessing(fallbackURL)
        return (fallbackURL, project.autoAllowReads)
    }
}
