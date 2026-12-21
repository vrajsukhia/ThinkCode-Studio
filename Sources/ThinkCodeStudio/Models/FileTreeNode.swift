import Foundation

struct FileNode: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let name: String
    let isDirectory: Bool
    var children: [FileNode]?
    let isHidden: Bool

    var fileExtension: String {
        url.pathExtension.lowercased()
    }

    var systemIcon: String {
        if isDirectory {
            return "folder.fill"
        }
        switch fileExtension {
        case "swift": return "swift"
        case "py": return "terminal"
        case "js", "jsx", "mjs", "cjs", "ts", "tsx": return "curlybraces"
        case "json", "yaml", "yml", "toml", "plist": return "doc.badge.gearshape"
        case "md", "markdown", "txt", "rst": return "doc.richtext"
        case "html", "htm", "xml", "svg": return "chevron.left.forwardslash.chevron.right"
        case "css", "scss", "sass": return "paintbrush"
        case "sh", "zsh", "bash": return "apple.terminal"
        case "rs", "go", "c", "cpp", "h", "hpp", "m", "mm", "java", "kt": return "chevron.left.forwardslash.chevron.right"
        case "png", "jpg", "jpeg", "gif", "webp", "icns", "ico": return "photo"
        case "pdf": return "doc.fill"
        default: return "doc.text"
        }
    }

    func relativePath(from root: URL?) -> String {
        guard let root else { return name }
        let rootPath = root.standardizedFileURL.path
        let nodePath = url.standardizedFileURL.path
        if nodePath.hasPrefix(rootPath + "/") {
            return String(nodePath.dropFirst(rootPath.count + 1))
        }
        return name
    }
}

struct EditorDocument: Identifiable, Equatable {
    var id: URL { url }
    let url: URL
    var content: String
    var savedContent: String
    var lastLoadedAt: Date = Date()
    var cursorLine: Int = 1
    var cursorColumn: Int = 1

    var isDirty: Bool {
        content != savedContent
    }

    var fileName: String {
        url.lastPathComponent
    }

    var language: CodeLanguage {
        CodeLanguage.detect(from: url)
    }
}

enum CodeLanguage: String, CaseIterable {
    case swift = "Swift"
    case javascript = "JavaScript"
    case typescript = "TypeScript"
    case python = "Python"
    case json = "JSON"
    case markdown = "Markdown"
    case html = "HTML"
    case css = "CSS"
    case shell = "Shell"
    case rust = "Rust"
    case go = "Go"
    case cFamily = "C/C++"
    case yaml = "YAML"
    case plain = "Plain Text"

    static func detect(from url: URL) -> CodeLanguage {
        let name = url.lastPathComponent.lowercased()
        if name == "dockerfile" || name == "makefile" || name == ".zshrc" || name == ".bashrc" {
            return .shell
        }
        return detect(fromHint: url.pathExtension)
    }

    static func detect(fromHint hint: String) -> CodeLanguage {
        switch hint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "swift": return .swift
        case "js", "jsx", "mjs", "cjs", "javascript": return .javascript
        case "ts", "tsx", "typescript": return .typescript
        case "py", "python", "pyi": return .python
        case "json", "jsonc": return .json
        case "md", "markdown": return .markdown
        case "html", "htm", "xml", "svg": return .html
        case "css", "scss", "sass": return .css
        case "sh", "zsh", "bash", "shell": return .shell
        case "rs", "rust": return .rust
        case "go", "golang": return .go
        case "c", "h", "cpp", "cc", "cxx", "hpp", "m", "mm", "java", "kt", "csharp", "cs": return .cFamily
        case "yml", "yaml", "toml", "plist": return .yaml
        default: return .plain
        }
    }
}

struct RecentProject: Identifiable, Codable, Hashable {
    var id: String { path }
    let name: String
    let path: String
    let bookmarkData: Data
    var lastOpened: Date
    var autoAllowReads: Bool

    var url: URL {
        URL(fileURLWithPath: path, isDirectory: true)
    }
}
