import Darwin
import Foundation

struct SearchCodeMatch: Equatable {
    let relativePath: String
    let lineNumber: Int
    let snippet: String

    var formattedLine: String {
        "\(relativePath):\(lineNumber): \(snippet)"
    }
}

struct SearchCodeResult: Equatable {
    let query: String
    let filePattern: String?
    let matches: [SearchCodeMatch]
    let engine: String
    let truncated: Bool

    var formattedForModel: String {
        if matches.isEmpty {
            let filterNote = filePattern.map { " matching `\($0)`" } ?? ""
            return "No matches found for `\(query)`\(filterNote)."
        }
        var header = "Search results for `\(query)` (\(matches.count) match\(matches.count == 1 ? "" : "es")\(truncated ? ", capped at top \(matches.count)" : "") via \(engine)):"
        if let filePattern, !filePattern.isEmpty {
            header += " [filter: \(filePattern)]"
        }
        let body = matches.map(\.formattedLine).joined(separator: "\n")
        return "\(header)\n\(body)"
    }

    var pillSummary: String {
        let cap = truncated ? "+" : ""
        return "Searched for \"\(query)\" (\(matches.count)\(cap) \(matches.count == 1 ? "match" : "matches"))"
    }
}

struct ProjectListingResult: Equatable {
    let directory: String
    let maxDepth: Int
    let entryCount: Int
    let fileCount: Int
    let truncated: Bool
    let formattedOutput: String

    var pillSummary: String {
        let label = directory.isEmpty || directory == "." ? "project root" : directory
        return "Listed \(label) (\(fileCount) file\(fileCount == 1 ? "" : "s")\(truncated ? "+" : ""))"
    }
}

struct FileRangeResult: Equatable {
    let relativePath: String
    let startLine: Int
    let endLine: Int
    let totalLines: Int
    let numberedContent: String
    let wasClamped: Bool

    var formattedForModel: String {
        var header = "File: \(relativePath) (lines \(startLine)-\(endLine) of \(totalLines))"
        if wasClamped {
            header += " [clamped to max \(WorkspaceSearchService.maxReadRangeLines) lines per call]"
        }
        var text = "\(header)\n```\n\(numberedContent)\n```"
        if endLine < totalLines {
            text += "\n(More lines available: call read_file_range with start_line=\(endLine + 1))"
        }
        return text
    }

    var pillSummary: String {
        let fileName = URL(fileURLWithPath: relativePath).lastPathComponent
        return "Read \(fileName) lines \(startLine)–\(endLine)"
    }
}

enum WorkspaceSearchService {
    static let maxSearchMatches = 40
    static let maxReadRangeLines = 250
    static let maxListingEntries = 180
    static let maxSnippetLength = 200
    static let maxSearchFileBytes = 2 * 1024 * 1024
    static let maxSymbolScanBytes = 48 * 1024

    static let ignoredDirectories: Set<String> = [
        ".git",
        "node_modules",
        ".build",
        "DerivedData",
        "__pycache__",
        ".swiftpm",
        ".next",
        ".venv",
        "venv",
        "dist",
        "target",
        ".cache"
    ]

    // MARK: - 1. search_code(query, file_pattern)
    static func searchCode(
        query: String,
        filePattern: String? = nil,
        in rootURL: URL,
        maxMatches: Int = maxSearchMatches
    ) -> SearchCodeResult {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let cappedLimit = max(1, min(maxMatches, maxSearchMatches))
        guard !trimmedQuery.isEmpty else {
            return SearchCodeResult(query: query, filePattern: filePattern, matches: [], engine: "swift", truncated: false)
        }

        let cleanPattern = filePattern?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectivePattern = (cleanPattern?.isEmpty == false) ? cleanPattern : nil

        if let rgPath = findRipgrepBinary(),
           let rgResult = runRipgrep(
               rgPath: rgPath,
               query: trimmedQuery,
               filePattern: effectivePattern,
               rootURL: rootURL,
               maxMatches: cappedLimit
           ) {
            return rgResult
        }

        return runSwiftParallelSearch(
            query: trimmedQuery,
            filePattern: effectivePattern,
            rootURL: rootURL,
            maxMatches: cappedLimit
        )
    }

    private static func findRipgrepBinary() -> String? {
        let candidates = ["/opt/homebrew/bin/rg", "/usr/local/bin/rg", "/usr/bin/rg"]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    private static func runRipgrep(
        rgPath: String,
        query: String,
        filePattern: String?,
        rootURL: URL,
        maxMatches: Int
    ) -> SearchCodeResult? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: rgPath)
        process.currentDirectoryURL = rootURL

        var args = [
            "--no-heading",
            "--line-number",
            "--color", "never",
            "--smart-case",
            "--max-count", "\(maxMatches)",
            "--max-filesize", "2M"
        ]

        for dir in ignoredDirectories.sorted() {
            args.append(contentsOf: ["--glob", "!**/" + dir + "/**"])
            args.append(contentsOf: ["--glob", "!" + dir + "/**"])
        }

        if let filePattern {
            args.append(contentsOf: ["--glob", filePattern])
        }

        args.append(contentsOf: ["--", query, "."])
        process.arguments = args

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return nil
        }

        // Read stdout safely and stop early once enough lines are collected
        let handle = stdoutPipe.fileHandleForReading
        var matches: [SearchCodeMatch] = []
        var truncated = false
        var lineBuffer = Data()
        let newlineByte: UInt8 = 0x0A

        func processLineData(_ data: Data) {
            guard !data.isEmpty, let rawLine = String(data: data, encoding: .utf8) else { return }
            guard let firstColon = rawLine.firstIndex(of: ":") else { return }
            let pathPart = String(rawLine[..<firstColon])
            let afterPath = rawLine[rawLine.index(after: firstColon)...]
            guard let secondColon = afterPath.firstIndex(of: ":") else { return }
            let lineStr = String(afterPath[..<secondColon])
            guard let lineNumber = Int(lineStr) else { return }
            let snippetRaw = String(afterPath[afterPath.index(after: secondColon)...])
            let cleanedPath = pathPart.hasPrefix("./") ? String(pathPart.dropFirst(2)) : pathPart
            let snippet = truncateSnippet(snippetRaw)

            if matches.count < maxMatches {
                matches.append(SearchCodeMatch(relativePath: cleanedPath, lineNumber: lineNumber, snippet: snippet))
            } else {
                truncated = true
            }
        }

        while true {
            let chunk = handle.readData(ofLength: 8192)
            if chunk.isEmpty { break }
            lineBuffer.append(chunk)

            while let nlIndex = lineBuffer.firstIndex(of: newlineByte) {
                let lineData = lineBuffer[..<nlIndex]
                processLineData(Data(lineData))
                lineBuffer.removeSubrange(...nlIndex)
                if truncated { break }
            }

            if truncated {
                process.terminate()
                break
            }
        }

        if !truncated && !lineBuffer.isEmpty {
            processLineData(lineBuffer)
        }

        process.waitUntilExit()
        // Exit code 0 = matches found, 1 = no matches, 143/15 = terminated after cap
        if process.terminationStatus == 2 && matches.isEmpty {
            return nil
        }

        return SearchCodeResult(
            query: query,
            filePattern: filePattern,
            matches: matches,
            engine: "ripgrep",
            truncated: truncated
        )
    }

    private static func runSwiftParallelSearch(
        query: String,
        filePattern: String?,
        rootURL: URL,
        maxMatches: Int
    ) -> SearchCodeResult {
        let rootPath = rootURL.standardizedFileURL.path
        let fm = FileManager.default
        let resourceKeys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey]

        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return SearchCodeResult(query: query, filePattern: filePattern, matches: [], engine: "swift", truncated: false)
        }

        var candidateFiles: [(url: URL, relativePath: String)] = []
        candidateFiles.reserveCapacity(512)

        for case let itemURL as URL in enumerator {
            let name = itemURL.lastPathComponent
            let values = try? itemURL.resourceValues(forKeys: resourceKeys)
            if values?.isSymbolicLink == true {
                if values?.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            if values?.isDirectory == true {
                if ignoredDirectories.contains(name) {
                    enumerator.skipDescendants()
                }
                continue
            }
            if (values?.fileSize ?? 0) > maxSearchFileBytes { continue }

            let stdPath = itemURL.standardizedFileURL.path
            let relPath = stdPath.hasPrefix(rootPath + "/")
                ? String(stdPath.dropFirst(rootPath.count + 1))
                : name

            if let filePattern, !matchesGlob(path: relPath, fileName: name, pattern: filePattern) {
                continue
            }
            candidateFiles.append((itemURL, relPath))
        }

        let compiledRegex = try? NSRegularExpression(pattern: query, options: [.caseInsensitive])
        let lowerQuery = query.lowercased()

        let lock = NSLock()
        var matches: [SearchCodeMatch] = []
        var truncated = false
        let maxPerFile = 5

        DispatchQueue.concurrentPerform(iterations: candidateFiles.count) { index in
            lock.lock()
            let done = truncated
            lock.unlock()
            if done { return }

            let item = candidateFiles[index]
            guard let data = try? Data(contentsOf: item.url, options: .mappedIfSafe) else { return }
            if data.prefix(1024).contains(0) { return }
            guard let text = String(data: data, encoding: .utf8) else { return }

            var fileMatches: [SearchCodeMatch] = []
            let lines = text.components(separatedBy: "\n")
            for (lineIdx, rawLine) in lines.enumerated() {
                if fileMatches.count >= maxPerFile { break }
                let matched: Bool
                if let regex = compiledRegex {
                    let nsLine = rawLine as NSString
                    matched = regex.firstMatch(in: rawLine, options: [], range: NSRange(location: 0, length: nsLine.length)) != nil
                } else {
                    matched = rawLine.lowercased().contains(lowerQuery)
                }

                if matched {
                    fileMatches.append(
                        SearchCodeMatch(
                            relativePath: item.relativePath,
                            lineNumber: lineIdx + 1,
                            snippet: truncateSnippet(rawLine)
                        )
                    )
                }
            }

            if !fileMatches.isEmpty {
                lock.lock()
                for m in fileMatches {
                    if matches.count < maxMatches {
                        matches.append(m)
                    } else {
                        truncated = true
                        break
                    }
                }
                lock.unlock()
            }
        }

        matches.sort {
            if $0.relativePath != $1.relativePath {
                return $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending
            }
            return $0.lineNumber < $1.lineNumber
        }

        return SearchCodeResult(
            query: query,
            filePattern: filePattern,
            matches: matches,
            engine: "swift",
            truncated: truncated
        )
    }

    private static func matchesGlob(path: String, fileName: String, pattern: String) -> Bool {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if !trimmed.contains("/") {
            return fnmatch(trimmed, fileName, FNM_CASEFOLD) == 0 || fnmatch(trimmed, path, FNM_CASEFOLD) == 0
        }
        let normalizedPattern = trimmed.hasPrefix("**/") ? String(trimmed.dropFirst(3)) : trimmed
        return fnmatch(trimmed, path, FNM_CASEFOLD) == 0
            || fnmatch(normalizedPattern, path, FNM_CASEFOLD) == 0
            || fnmatch(normalizedPattern, fileName, FNM_CASEFOLD) == 0
    }

    private static func truncateSnippet(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.count <= maxSnippetLength {
            return trimmed
        }
        return String(trimmed.prefix(maxSnippetLength)) + "…"
    }

    // MARK: - 2. list_project_files(directory, max_depth)
    static func listProjectFiles(
        directory: String? = nil,
        maxDepth: Int = 3,
        in rootURL: URL
    ) -> ProjectListingResult {
        let clampedDepth = max(1, min(maxDepth, 6))
        let trimmedDir = (directory ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let targetURL: URL
        let displayDir: String

        if trimmedDir.isEmpty || trimmedDir == "." || trimmedDir == "/" {
            targetURL = rootURL
            displayDir = "."
        } else if let resolved = try? FileSystemService.resolveProjectURL(relativePath: trimmedDir, rootURL: rootURL) {
            targetURL = resolved
            displayDir = trimmedDir
        } else {
            return ProjectListingResult(
                directory: trimmedDir,
                maxDepth: clampedDepth,
                entryCount: 0,
                fileCount: 0,
                truncated: false,
                formattedOutput: "Error: directory `\(trimmedDir)` is outside the active project folder."
            )
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDir), isDir.boolValue else {
            return ProjectListingResult(
                directory: displayDir,
                maxDepth: clampedDepth,
                entryCount: 0,
                fileCount: 0,
                truncated: false,
                formattedOutput: "Error: directory `\(displayDir)` does not exist."
            )
        }

        var lines: [String] = []
        var entryCount = 0
        var fileCount = 0
        var truncated = false
        let fm = FileManager.default
        let resourceKeys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]

        func walk(_ dirURL: URL, depth: Int, indent: String) {
            guard depth <= clampedDepth, !truncated else { return }
            guard let items = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: Array(resourceKeys),
                options: [.skipsHiddenFiles]
            ) else { return }

            let sorted = items.sorted { lhs, rhs in
                let lDir = (try? lhs.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                let rDir = (try? rhs.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if lDir != rDir { return lDir }
                return lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
            }

            for item in sorted {
                if entryCount >= maxListingEntries {
                    truncated = true
                    return
                }
                let name = item.lastPathComponent
                let vals = try? item.resourceValues(forKeys: resourceKeys)
                let isDirectory = vals?.isDirectory ?? false
                let isSymlink = vals?.isSymbolicLink ?? false

                if isDirectory {
                    if ignoredDirectories.contains(name) { continue }
                    entryCount += 1
                    lines.append("\(indent)\(name)/")
                    if !isSymlink && depth < clampedDepth {
                        walk(item, depth: depth + 1, indent: indent + "  ")
                    }
                } else {
                    if name == ".DS_Store" { continue }
                    entryCount += 1
                    fileCount += 1
                    let size = vals?.fileSize ?? 0
                    let symbols = (size <= maxSymbolScanBytes) ? extractSymbols(from: item) : []
                    if symbols.isEmpty {
                        lines.append("\(indent)\(name)")
                    } else {
                        let sigSummary = symbols.joined(separator: ", ")
                        lines.append("\(indent)\(name)  [\(sigSummary)]")
                    }
                }
            }
        }

        walk(targetURL, depth: 1, indent: "")
        if truncated {
            lines.append("… (truncated at \(maxListingEntries) entries; pass a narrower `directory` or smaller `max_depth`)")
        }

        let header = "Project layout for `\(displayDir)` (max_depth=\(clampedDepth), \(fileCount) file\(fileCount == 1 ? "" : "s")):"
        let output = lines.isEmpty ? "\(header)\n(empty)" : "\(header)\n\(lines.joined(separator: "\n"))"
        return ProjectListingResult(
            directory: displayDir,
            maxDepth: clampedDepth,
            entryCount: entryCount,
            fileCount: fileCount,
            truncated: truncated,
            formattedOutput: output
        )
    }

    private static let symbolRegexes: [(extensions: Set<String>, regex: NSRegularExpression)] = {
        func compile(_ exts: [String], _ pattern: String) -> (Set<String>, NSRegularExpression)? {
            guard let rx = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return nil }
            return (Set(exts), rx)
        }
        return [
            compile(["swift"], #"^\s*(?:(?:public|private|internal|fileprivate|open|final|static|override|mutating|nonmutating)\s+)*((?:class|struct|enum|protocol|actor|func|extension)\s+[A-Za-z_][A-Za-z0-9_<>:,\s]*?)(?:\s*\{|\s*where\b|$)"#),
            compile(["py", "pyi"], #"^\s*((?:async\s+)?(?:def|class)\s+[A-Za-z_][A-Za-z0-9_]*\s*(?:\([^)]*\))?)"#),
            compile(["js", "jsx", "mjs", "cjs", "ts", "tsx"], #"^\s*(?:export\s+(?:default\s+)?)?((?:async\s+)?function\s+[A-Za-z_][A-Za-z0-9_]*\s*\([^)]*\)|class\s+[A-Za-z_][A-Za-z0-9_]*|interface\s+[A-Za-z_][A-Za-z0-9_]*|type\s+[A-Za-z_][A-Za-z0-9_]*)"#),
            compile(["rs"], #"^\s*(?:pub(?:\([^)]*\))?\s+)?((?:async\s+)?fn\s+[A-Za-z_][A-Za-z0-9_]*|struct\s+[A-Za-z_][A-Za-z0-9_]*|enum\s+[A-Za-z_][A-Za-z0-9_]*|trait\s+[A-Za-z_][A-Za-z0-9_]*|impl(?:<[^>]+>)?\s+[A-Za-z_][A-Za-z0-9_]*)"#),
            compile(["go"], #"^\s*(func\s+(?:\([^)]*\)\s+)?[A-Za-z_][A-Za-z0-9_]*|type\s+[A-Za-z_][A-Za-z0-9_]*\s+(?:struct|interface))"#),
            compile(["c", "cpp", "cc", "cxx", "h", "hpp", "java", "kt"], #"^\s*(?:(?:public|private|protected|static|final|virtual|abstract)\s+)*((?:class|struct|interface|enum)\s+[A-Za-z_][A-Za-z0-9_]*)"#)
        ].compactMap { $0 }
    }()

    private static func extractSymbols(from url: URL, maxSymbols: Int = 6) -> [String] {
        let ext = url.pathExtension.lowercased()
        let applicable = symbolRegexes.filter { $0.extensions.contains(ext) }
        guard !applicable.isEmpty else { return [] }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return [] }
        if data.prefix(512).contains(0) { return [] }
        guard let text = String(data: data, encoding: .utf8) else { return [] }

        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        var symbols: [String] = []
        var seen: Set<String> = []

        for entry in applicable {
            entry.regex.enumerateMatches(in: text, options: [], range: range) { match, _, stop in
                guard let match, match.numberOfRanges > 1 else { return }
                let capRange = match.range(at: 1)
                guard capRange.location != NSNotFound else { return }
                var sig = nsText.substring(with: capRange)
                    .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if sig.count > 48 {
                    sig = String(sig.prefix(45)) + "…"
                }
                if !sig.isEmpty && !seen.contains(sig) {
                    seen.insert(sig)
                    symbols.append(sig)
                    if symbols.count >= maxSymbols {
                        stop.pointee = true
                    }
                }
            }
            if symbols.count >= maxSymbols { break }
        }

        return symbols
    }

    // MARK: - 3. read_file_range(path, start_line, end_line)
    static func readFileRange(
        path: String,
        startLine: Int = 1,
        endLine: Int? = nil,
        in rootURL: URL
    ) throws -> FileRangeResult {
        let resolved = try FileSystemService.resolveProjectURL(relativePath: path, rootURL: rootURL)
        let text = try FileSystemService.readTextFile(at: resolved)
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let allLines = normalized.components(separatedBy: "\n")
        let total = max(1, allLines.count)

        let clampedStart = max(1, min(startLine, total))
        let requestedEnd = endLine ?? (clampedStart + maxReadRangeLines - 1)
        let maxAllowedEnd = min(total, clampedStart + maxReadRangeLines - 1)
        let wasClamped = requestedEnd > maxAllowedEnd
        let clampedEnd = max(clampedStart, min(requestedEnd, maxAllowedEnd))

        var outputLines: [String] = []
        outputLines.reserveCapacity(clampedEnd - clampedStart + 1)
        for lineNum in clampedStart ... clampedEnd {
            let content = lineNum - 1 < allLines.count ? allLines[lineNum - 1] : ""
            outputLines.append("\(lineNum): \(content)")
        }

        let rootPath = rootURL.standardizedFileURL.path
        let stdPath = resolved.standardizedFileURL.path
        let relPath = stdPath.hasPrefix(rootPath + "/")
            ? String(stdPath.dropFirst(rootPath.count + 1))
            : resolved.lastPathComponent

        return FileRangeResult(
            relativePath: relPath,
            startLine: clampedStart,
            endLine: clampedEnd,
            totalLines: total,
            numberedContent: outputLines.joined(separator: "\n"),
            wasClamped: wasClamped
        )
    }
}
