import Foundation

struct GitFileChange: Identifiable, Equatable {
    var id: String { path }
    let statusCode: String
    let path: String

    var label: String {
        switch statusCode {
        case "??": return "U"
        case "A", " A", "A ": return "A"
        case "D", " D", "D ": return "D"
        case "R", "R ", " R": return "R"
        default: return "M"
        }
    }
}

struct GitStatusSnapshot: Equatable {
    let isGitRepo: Bool
    let branch: String
    let changedFiles: [GitFileChange]
    let remoteURL: String?
    let hasUpstream: Bool

    var changedCount: Int {
        changedFiles.count
    }

    static let notARepo = GitStatusSnapshot(
        isGitRepo: false,
        branch: "",
        changedFiles: [],
        remoteURL: nil,
        hasUpstream: false
    )
}

enum GitService {
    private static func findGitBinary() -> String {
        let candidates = ["/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git"]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return "/usr/bin/git"
    }

    private struct CommandResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private static func runGit(args: [String], at directory: URL) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: findGitBinary())
        process.currentDirectoryURL = directory
        process.arguments = args

        // Inherit environment with Homebrew & system credential helpers intact
        var env = ProcessInfo.processInfo.environment
        let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        if !existingPath.contains("/opt/homebrew/bin") {
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(existingPath)"
        }
        env["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
            try process.run()
        } catch {
            return CommandResult(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return CommandResult(
            exitCode: process.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
    }

    static func isGitRepository(at rootURL: URL) -> Bool {
        let res = runGit(args: ["rev-parse", "--is-inside-work-tree"], at: rootURL)
        return res.exitCode == 0 && res.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }

    /// Creates a lightweight dangling stash commit object without modifying HEAD, index, or stash list.
    static func createLightweightStashRef(at rootURL: URL) -> String? {
        let res = runGit(args: ["stash", "create"], at: rootURL)
        guard res.exitCode == 0 else { return nil }
        let sha = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return sha.isEmpty ? nil : sha
    }

    static func fetchStatus(at rootURL: URL) -> GitStatusSnapshot {
        guard isGitRepository(at: rootURL) else {
            return .notARepo
        }

        let branchRes = runGit(args: ["rev-parse", "--abbrev-ref", "HEAD"], at: rootURL)
        var branch = branchRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if branch.isEmpty { branch = "HEAD" }

        let statusRes = runGit(args: ["status", "--porcelain=v1"], at: rootURL)
        var files: [GitFileChange] = []
        if statusRes.exitCode == 0 {
            for rawLine in statusRes.stdout.components(separatedBy: "\n") where rawLine.count >= 4 {
                let code = String(rawLine.prefix(2))
                var pathPart = String(rawLine.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if let arrow = pathPart.range(of: " -> ") {
                    pathPart = String(pathPart[arrow.upperBound...])
                }
                if !pathPart.isEmpty {
                    files.append(GitFileChange(statusCode: code, path: pathPart))
                }
            }
        }

        let remoteRes = runGit(args: ["remote", "get-url", "origin"], at: rootURL)
        let remoteURL = remoteRes.exitCode == 0 ? remoteRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil

        let upstreamRes = runGit(args: ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"], at: rootURL)
        let hasUpstream = upstreamRes.exitCode == 0

        return GitStatusSnapshot(
            isGitRepo: true,
            branch: branch,
            changedFiles: files,
            remoteURL: (remoteURL?.isEmpty == false) ? remoteURL : nil,
            hasUpstream: hasUpstream
        )
    }

    static func diffSummaryForCommitMessage(at rootURL: URL) -> String {
        let status = runGit(args: ["status", "--short"], at: rootURL).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let diffStat = runGit(args: ["diff", "--stat"], at: rootURL).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let stagedStat = runGit(args: ["diff", "--cached", "--stat"], at: rootURL).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawDiff = runGit(args: ["diff", "--unified=1"], at: rootURL).stdout
        let clippedDiff = rawDiff.count > 2600 ? String(rawDiff.prefix(2600)) + "\n…(truncated)" : rawDiff

        var parts: [String] = []
        if !status.isEmpty { parts.append("Status:\n\(status)") }
        if !stagedStat.isEmpty { parts.append("Staged:\n\(stagedStat)") }
        if !diffStat.isEmpty { parts.append("Unstaged:\n\(diffStat)") }
        if !clippedDiff.isEmpty { parts.append("Diff excerpt:\n\(clippedDiff)") }
        return parts.joined(separator: "\n\n")
    }

    static func commitAndPush(
        message: String,
        push: Bool,
        at rootURL: URL
    ) -> (success: Bool, output: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (false, "Commit message cannot be empty.")
        }

        let addRes = runGit(args: ["add", "-A"], at: rootURL)
        guard addRes.exitCode == 0 else {
            return (false, addRes.stderr.isEmpty ? "Failed to stage changes." : addRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        let commitRes = runGit(args: ["commit", "-m", trimmed], at: rootURL)
        guard commitRes.exitCode == 0 else {
            let errText = (commitRes.stderr + "\n" + commitRes.stdout).trimmingCharacters(in: .whitespacesAndNewlines)
            return (false, errText.isEmpty ? "git commit failed." : errText)
        }

        if !push {
            return (true, "Committed changes locally.")
        }

        let snapshot = fetchStatus(at: rootURL)
        let pushArgs = snapshot.hasUpstream
            ? ["push"]
            : ["push", "-u", "origin", snapshot.branch]
        let pushRes = runGit(args: pushArgs, at: rootURL)
        if pushRes.exitCode == 0 {
            return (true, "Committed & pushed to \(snapshot.branch)!")
        }
        let pushErr = (pushRes.stderr + "\n" + pushRes.stdout).trimmingCharacters(in: .whitespacesAndNewlines)
        return (false, "Committed locally, but push failed: \(pushErr)")
    }
}
