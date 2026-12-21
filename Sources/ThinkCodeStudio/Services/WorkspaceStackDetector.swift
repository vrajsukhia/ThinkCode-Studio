import Foundation

struct WorkspaceStackInfo: Equatable {
    let projectName: String
    let languages: [String]
    let frameworks: [String]
    let dependencies: [String]
    let manifestsFound: [String]

    var shortTag: String {
        let primaryLang = languages.first ?? ""
        let primaryFramework = frameworks.first ?? ""
        if !primaryLang.isEmpty && !primaryFramework.isEmpty {
            return "\(primaryLang) / \(primaryFramework)"
        }
        if !primaryLang.isEmpty {
            return primaryLang
        }
        if !primaryFramework.isEmpty {
            return primaryFramework
        }
        return ""
    }

    var promptSummary: String {
        var lines: [String] = ["Project: \(projectName)"]
        if !languages.isEmpty {
            lines.append("Languages: \(languages.joined(separator: ", "))")
        }
        if !frameworks.isEmpty {
            lines.append("Frameworks / Stack: \(frameworks.joined(separator: ", "))")
        }
        if !dependencies.isEmpty {
            lines.append("Key Dependencies: \(dependencies.prefix(10).joined(separator: ", "))")
        }
        if !manifestsFound.isEmpty {
            lines.append("Manifests: \(manifestsFound.joined(separator: ", "))")
        }
        return lines.joined(separator: "\n")
    }
}

enum WorkspaceStackDetector {
    private static let ignoredDirs: Set<String> = [
        ".git", "node_modules", ".build", "DerivedData", "__pycache__", ".swiftpm", ".next", "dist", "target", ".venv", "venv"
    ]

    /// Fast (<10ms) zero-config detector inspecting root manifests and shallow file extensions.
    static func detect(at rootURL: URL) -> WorkspaceStackInfo {
        let fm = FileManager.default
        let projectName = rootURL.lastPathComponent
        var languages: [String] = []
        var frameworks: [String] = []
        var dependencies: [String] = []
        var manifests: [String] = []

        func addUnique(_ value: String, to list: inout [String]) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !list.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else { return }
            list.append(trimmed)
        }

        // 1. Inspect root directory entries in one single call
        let rootEntries = (try? fm.contentsOfDirectory(atPath: rootURL.path)) ?? []
        let rootSet = Set(rootEntries)

        // Swift Package / Xcode project
        if rootSet.contains("Package.swift") {
            addUnique("Package.swift", to: &manifests)
            addUnique("Swift", to: &languages)
            if let text = readSmallFile(rootURL.appendingPathComponent("Package.swift")) {
                if text.contains("SwiftUI") { addUnique("SwiftUI", to: &frameworks) }
                if text.contains("AppKit") { addUnique("AppKit", to: &frameworks) }
                if text.contains("UIKit") { addUnique("UIKit", to: &frameworks) }
                if text.contains("vapor") || text.contains("Vapor") { addUnique("Vapor", to: &frameworks) }
                for pkg in extractRegexMatches(in: text, pattern: #"\.package\([^)]*url:\s*"[^"]*?/([A-Za-z0-9._-]+?)(?:\.git)?""#) {
                    addUnique(pkg, to: &dependencies)
                }
            }
        }

        if rootEntries.contains(where: { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") }) {
            addUnique("Xcode Project", to: &manifests)
            addUnique("Swift", to: &languages)
            if rootEntries.contains(where: { $0.lowercased().contains("swiftui") }) {
                addUnique("SwiftUI", to: &frameworks)
            }
        }

        // Node / JS / TS
        if rootSet.contains("package.json") {
            addUnique("package.json", to: &manifests)
            if rootSet.contains("tsconfig.json") {
                addUnique("TypeScript", to: &languages)
            } else {
                addUnique("JavaScript", to: &languages)
            }
            if let data = readSmallData(rootURL.appendingPathComponent("package.json")),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let deps = (json["dependencies"] as? [String: Any]) ?? [:]
                let devDeps = (json["devDependencies"] as? [String: Any]) ?? [:]
                let allKeys = Set(deps.keys).union(devDeps.keys)

                if allKeys.contains("next") { addUnique("Next.js", to: &frameworks) }
                if allKeys.contains("react") { addUnique("React", to: &frameworks) }
                if allKeys.contains("vue") { addUnique("Vue", to: &frameworks) }
                if allKeys.contains("svelte") { addUnique("Svelte", to: &frameworks) }
                if allKeys.contains("astro") { addUnique("Astro", to: &frameworks) }
                if allKeys.contains("express") { addUnique("Express", to: &frameworks) }
                if allKeys.contains("fastify") { addUnique("Fastify", to: &frameworks) }
                if allKeys.contains("tailwindcss") { addUnique("Tailwind CSS", to: &frameworks) }
                if allKeys.contains("vite") { addUnique("Vite", to: &frameworks) }
                if allKeys.contains("electron") { addUnique("Electron", to: &frameworks) }
                if allKeys.contains("typescript") { addUnique("TypeScript", to: &languages) }

                for key in deps.keys.sorted().prefix(10) {
                    addUnique(key, to: &dependencies)
                }
            }
        }

        // Python
        if rootSet.contains("pyproject.toml") {
            addUnique("pyproject.toml", to: &manifests)
            addUnique("Python", to: &languages)
            if let text = readSmallFile(rootURL.appendingPathComponent("pyproject.toml")) {
                detectPythonHints(in: text, frameworks: &frameworks, dependencies: &dependencies, addUnique: addUnique)
            }
        }
        if rootSet.contains("requirements.txt") {
            addUnique("requirements.txt", to: &manifests)
            addUnique("Python", to: &languages)
            if let text = readSmallFile(rootURL.appendingPathComponent("requirements.txt")) {
                detectPythonHints(in: text, frameworks: &frameworks, dependencies: &dependencies, addUnique: addUnique)
                for line in text.components(separatedBy: "\n").prefix(12) {
                    let clean = line.trimmingCharacters(in: .whitespaces)
                    if clean.isEmpty || clean.hasPrefix("#") || clean.hasPrefix("-") { continue }
                    let pkg = clean.components(separatedBy: CharacterSet(charactersIn: "=<>!~[; ")).first ?? ""
                    if !pkg.isEmpty { addUnique(pkg, to: &dependencies) }
                }
            }
        }

        // Rust
        if rootSet.contains("Cargo.toml") {
            addUnique("Cargo.toml", to: &manifests)
            addUnique("Rust", to: &languages)
            if let text = readSmallFile(rootURL.appendingPathComponent("Cargo.toml")) {
                let lower = text.lowercased()
                if lower.contains("axum") { addUnique("Axum", to: &frameworks) }
                if lower.contains("actix-web") { addUnique("Actix Web", to: &frameworks) }
                if lower.contains("rocket") { addUnique("Rocket", to: &frameworks) }
                if lower.contains("tokio") { addUnique("Tokio", to: &dependencies) }
                if lower.contains("serde") { addUnique("serde", to: &dependencies) }
                if lower.contains("tauri") { addUnique("Tauri", to: &frameworks) }
            }
        }

        // Go
        if rootSet.contains("go.mod") {
            addUnique("go.mod", to: &manifests)
            addUnique("Go", to: &languages)
            if let text = readSmallFile(rootURL.appendingPathComponent("go.mod")) {
                let lower = text.lowercased()
                if lower.contains("gin-gonic/gin") { addUnique("Gin", to: &frameworks) }
                if lower.contains("gofiber/fiber") { addUnique("Fiber", to: &frameworks) }
                if lower.contains("labstack/echo") { addUnique("Echo", to: &frameworks) }
                if lower.contains("go-chi/chi") { addUnique("Chi", to: &frameworks) }
            }
        }

        // Java / Kotlin / Ruby / C++
        if rootSet.contains("pom.xml") || rootSet.contains("build.gradle") || rootSet.contains("build.gradle.kts") {
            addUnique(rootSet.contains("pom.xml") ? "pom.xml" : "Gradle", to: &manifests)
            addUnique(rootSet.contains("build.gradle.kts") ? "Kotlin" : "Java", to: &languages)
        }
        if rootSet.contains("Gemfile") {
            addUnique("Gemfile", to: &manifests)
            addUnique("Ruby", to: &languages)
        }
        if rootSet.contains("CMakeLists.txt") {
            addUnique("CMakeLists.txt", to: &manifests)
            addUnique("C/C++", to: &languages)
        }

        // 2. Shallow extension count (depth <= 2, capped at 250 files for <10ms runtime)
        var extCounts: [String: Int] = [:]
        var sampled = 0
        var sawSwiftUI = false
        var sawAppKit = false

        func sampleDir(_ url: URL, depth: Int) {
            guard depth <= 2, sampled < 250 else { return }
            guard let items = try? fm.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            for item in items {
                guard sampled < 250 else { break }
                let name = item.lastPathComponent
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir {
                    if !ignoredDirs.contains(name) {
                        sampleDir(item, depth: depth + 1)
                    }
                } else {
                    sampled += 1
                    let ext = item.pathExtension.lowercased()
                    if !ext.isEmpty {
                        extCounts[ext, default: 0] += 1
                    }
                    // Quick 2KB peek for SwiftUI/AppKit if not yet detected
                    if ext == "swift" && (!sawSwiftUI || !sawAppKit),
                       let data = readSmallData(item, limit: 2048),
                       let head = String(data: data, encoding: .utf8) {
                        if head.contains("import SwiftUI") { sawSwiftUI = true }
                        if head.contains("import AppKit") { sawAppKit = true }
                    }
                }
            }
        }

        sampleDir(rootURL, depth: 0)

        if sawSwiftUI { addUnique("SwiftUI", to: &frameworks) }
        if sawAppKit { addUnique("AppKit", to: &frameworks) }

        let topExts = extCounts.sorted { $0.value > $1.value }.prefix(4)
        for (ext, _) in topExts {
            switch ext {
            case "swift": addUnique("Swift", to: &languages)
            case "py": addUnique("Python", to: &languages)
            case "ts", "tsx": addUnique("TypeScript", to: &languages)
            case "js", "jsx", "mjs": addUnique("JavaScript", to: &languages)
            case "rs": addUnique("Rust", to: &languages)
            case "go": addUnique("Go", to: &languages)
            case "c", "h", "cpp", "hpp", "cc": addUnique("C/C++", to: &languages)
            case "java": addUnique("Java", to: &languages)
            case "kt": addUnique("Kotlin", to: &languages)
            case "rb": addUnique("Ruby", to: &languages)
            case "html": addUnique("HTML", to: &languages)
            case "css", "scss": addUnique("CSS", to: &languages)
            default: break
            }
        }

        return WorkspaceStackInfo(
            projectName: projectName,
            languages: Array(languages.prefix(4)),
            frameworks: Array(frameworks.prefix(5)),
            dependencies: Array(dependencies.prefix(10)),
            manifestsFound: manifests
        )
    }

    private static func detectPythonHints(
        in text: String,
        frameworks: inout [String],
        dependencies: inout [String],
        addUnique: (String, inout [String]) -> Void
    ) {
        let lower = text.lowercased()
        let knownFrameworks: [(String, String)] = [
            ("fastapi", "FastAPI"),
            ("django", "Django"),
            ("flask", "Flask"),
            ("streamlit", "Streamlit"),
            ("pytorch", "PyTorch"),
            ("torch", "PyTorch"),
            ("tensorflow", "TensorFlow"),
            ("pydantic", "Pydantic"),
            ("sqlalchemy", "SQLAlchemy"),
            ("pytest", "pytest")
        ]
        for (needle, label) in knownFrameworks where lower.contains(needle) {
            if label == "Pydantic" || label == "SQLAlchemy" || label == "pytest" {
                addUnique(label, &dependencies)
            } else {
                addUnique(label, &frameworks)
            }
        }
    }

    private static func readSmallData(_ url: URL, limit: Int = 32_768) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: limit)
    }

    private static func readSmallFile(_ url: URL, limit: Int = 32_768) -> String? {
        guard let data = readSmallData(url, limit: limit) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func extractRegexMatches(in text: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return [] }
        let nsText = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
        return matches.prefix(10).compactMap { match in
            guard match.numberOfRanges > 1 else { return nil }
            let r = match.range(at: 1)
            guard r.location != NSNotFound else { return nil }
            return nsText.substring(with: r)
        }
    }
}
