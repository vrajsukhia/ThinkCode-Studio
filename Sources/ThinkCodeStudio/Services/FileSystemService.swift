import Foundation

enum FileSystemError: LocalizedError {
    case unreadable(String)
    case fileTooLarge(String)
    case invalidPath(String)
    case binaryFile(String)
    case outsideProject(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let msg): return "Cannot read file: \(msg)"
        case .fileTooLarge(let msg): return "File too large to load directly: \(msg)"
        case .invalidPath(let msg): return "Invalid path: \(msg)"
        case .binaryFile(let msg): return "Binary file cannot be edited as text: \(msg)"
        case .outsideProject(let msg): return "Path is outside the active project folder: \(msg)"
        }
    }
}

enum FileSystemService {
    static let defaultIgnoredNames: Set<String> = [
        ".git",
        "node_modules",
        ".DS_Store",
        ".build",
        "DerivedData",
        "__pycache__",
        ".swiftpm"
    ]

    static let maxEditableFileBytes = 5 * 1024 * 1024 // 5 MB

    static func loadTree(
        at rootURL: URL,
        showHidden: Bool = false,
        maxDepth: Int = 8,
        currentDepth: Int = 0
    ) -> [FileNode] {
        guard currentDepth < maxDepth else { return [] }
        let fm = FileManager.default
        let resourceKeys: [URLResourceKey] = [.isDirectoryKey, .isHiddenKey, .isSymbolicLinkKey]

        guard let contents = try? fm.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: resourceKeys,
            options: []
        ) else {
            return []
        }

        var nodes: [FileNode] = []
        nodes.reserveCapacity(contents.count)

        for itemURL in contents {
            let name = itemURL.lastPathComponent
            if !showHidden && defaultIgnoredNames.contains(name) {
                continue
            }
            let values = try? itemURL.resourceValues(forKeys: Set(resourceKeys))
            let isHidden = (values?.isHidden ?? false) || name.hasPrefix(".")
            if !showHidden && isHidden && name != ".env.example" && name != ".gitignore" {
                continue
            }
            if !showHidden && name == ".DS_Store" {
                continue
            }

            let isDirectory = values?.isDirectory ?? false
            let isSymlink = values?.isSymbolicLink ?? false

            let children: [FileNode]?
            if isDirectory && !isSymlink {
                children = loadTree(
                    at: itemURL,
                    showHidden: showHidden,
                    maxDepth: maxDepth,
                    currentDepth: currentDepth + 1
                )
            } else {
                children = nil
            }

            nodes.append(
                FileNode(
                    url: itemURL,
                    name: name,
                    isDirectory: isDirectory,
                    children: children,
                    isHidden: isHidden
                )
            )
        }

        return nodes.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    static func flattenFiles(from nodes: [FileNode]) -> [FileNode] {
        var result: [FileNode] = []
        for node in nodes {
            if node.isDirectory {
                if let children = node.children {
                    result.append(contentsOf: flattenFiles(from: children))
                }
            } else {
                result.append(node)
            }
        }
        return result
    }

    static func resolveProjectURL(relativePath: String, rootURL: URL) throws -> URL {
        let cleaned = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw FileSystemError.invalidPath("Empty path")
        }

        let candidate: URL
        if cleaned.hasPrefix("/") {
            candidate = URL(fileURLWithPath: cleaned).standardizedFileURL
        } else {
            candidate = rootURL.appendingPathComponent(cleaned).standardizedFileURL
        }

        let rootPath = rootURL.standardizedFileURL.path
        let candidatePath = candidate.path
        guard candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/") else {
            throw FileSystemError.outsideProject(cleaned)
        }
        return candidate
    }

    static func readTextFile(at url: URL) throws -> String {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? Int) ?? 0
        if size > maxEditableFileBytes {
            throw FileSystemError.fileTooLarge("\(url.lastPathComponent) (\(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)))")
        }

        let data = try Data(contentsOf: url)
        if data.prefix(2048).contains(0) {
            throw FileSystemError.binaryFile(url.lastPathComponent)
        }
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        if let text = String(data: data, encoding: .utf16) {
            return text
        }
        if let text = String(data: data, encoding: .isoLatin1) {
            return text
        }
        throw FileSystemError.unreadable(url.lastPathComponent)
    }

    static func writeTextFile(_ content: String, to url: URL) throws {
        let parent = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    static func createFile(named name: String, in directory: URL, initialContent: String = "") throws -> URL {
        let target = directory.appendingPathComponent(name)
        try writeTextFile(initialContent, to: target)
        return target
    }

    static func createFolder(named name: String, in directory: URL) throws -> URL {
        let target = directory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        return target
    }

    static func renameItem(at url: URL, to newName: String) throws -> URL {
        let destination = url.deletingLastPathComponent().appendingPathComponent(newName)
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }

    static func deleteItem(at url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    static func projectSummary(rootURL: URL, maxEntries: Int = 120) -> String {
        let tree = loadTree(at: rootURL, showHidden: false, maxDepth: 4)
        var lines: [String] = []

        func walk(_ nodes: [FileNode], indent: String) {
            for node in nodes {
                if lines.count >= maxEntries { return }
                let marker = node.isDirectory ? "/" : ""
                lines.append("\(indent)\(node.name)\(marker)")
                if let children = node.children {
                    walk(children, indent: indent + "  ")
                }
            }
        }

        walk(tree, indent: "")
        if lines.count >= maxEntries {
            lines.append("… (truncated)")
        }
        return lines.joined(separator: "\n")
    }
}
