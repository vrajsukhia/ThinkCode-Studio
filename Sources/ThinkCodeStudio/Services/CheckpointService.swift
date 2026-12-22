import Foundation

struct CheckpointFileBackup: Equatable {
    let relativePath: String
    let absolutePath: String
    let existedBefore: Bool
    let backupFileURL: URL?
}

struct CheckpointRecord: Identifiable, Equatable {
    let id: UUID
    let turnMessageID: UUID
    let timestamp: Date
    let projectRoot: URL
    let isGitRepo: Bool
    let gitStashSHA: String?
    var fileBackups: [CheckpointFileBackup]

    var fileNamesSummary: String {
        let names = fileBackups.map { URL(fileURLWithPath: $0.relativePath).lastPathComponent }
        if names.count == 1 { return names[0] }
        if names.count == 2 { return "\(names[0]), \(names[1])" }
        return "\(names[0]), \(names[1]) +\(names.count - 2)"
    }
}

final class CheckpointService {
    static let shared = CheckpointService()
    private let maxCheckpointsKept = 12
    private init() {}

    /// Saves a pre-edit snapshot for `targetURL` just before it is written to disk.
    /// Called from `WorkspaceViewModel.acceptFileChange` when the user approves a diff —
    /// never during streaming or generation. One snapshot is kept per file per AI turn: if the
    /// same absolute path was already captured for `turnMessageID`, it is left untouched so the
    /// original pre-turn state survives. Uses `.git/thinkcode_checkpoints/` +
    /// `git stash create` inside Git repos, or `~/.thinkcodestudio/checkpoints/` otherwise.
    func recordBeforeEdit(
        targetURL: URL,
        relativePath: String,
        projectRoot: URL,
        turnMessageID: UUID,
        existingTurnCheckpoint: CheckpointRecord?
    ) -> CheckpointRecord {
        let fm = FileManager.default
        let isGit = GitService.isGitRepository(at: projectRoot)
        let checkpointID = existingTurnCheckpoint?.id ?? UUID()

        let baseDir: URL
        if isGit {
            baseDir = projectRoot
                .appendingPathComponent(".git", isDirectory: true)
                .appendingPathComponent("thinkcode_checkpoints", isDirectory: true)
                .appendingPathComponent(checkpointID.uuidString, isDirectory: true)
        } else {
            baseDir = fm.homeDirectoryForCurrentUser
                .appendingPathComponent(".thinkcodestudio", isDirectory: true)
                .appendingPathComponent("checkpoints", isDirectory: true)
                .appendingPathComponent(checkpointID.uuidString, isDirectory: true)
        }
        try? fm.createDirectory(at: baseDir, withIntermediateDirectories: true)

        var record: CheckpointRecord
        if let existing = existingTurnCheckpoint {
            record = existing
        } else {
            let stashSHA = isGit ? GitService.createLightweightStashRef(at: projectRoot) : nil
            record = CheckpointRecord(
                id: checkpointID,
                turnMessageID: turnMessageID,
                timestamp: Date(),
                projectRoot: projectRoot,
                isGitRepo: isGit,
                gitStashSHA: stashSHA,
                fileBackups: []
            )
            pruneOldCheckpoints(in: baseDir.deletingLastPathComponent())
        }

        // Only snapshot each file once per AI turn (keep original pre-turn state!)
        let stdPath = targetURL.standardizedFileURL.path
        guard !record.fileBackups.contains(where: { $0.absolutePath == stdPath }) else {
            return record
        }

        let existed = fm.fileExists(atPath: stdPath)
        var backupURL: URL?
        if existed {
            let safeName = relativePath.replacingOccurrences(of: "/", with: "__")
            let dest = baseDir.appendingPathComponent(safeName)
            try? fm.removeItem(at: dest)
            if (try? fm.copyItem(at: targetURL, to: dest)) != nil {
                backupURL = dest
            }
        }

        record.fileBackups.append(
            CheckpointFileBackup(
                relativePath: relativePath,
                absolutePath: stdPath,
                existedBefore: existed,
                backupFileURL: backupURL
            )
        )
        return record
    }

    /// Reverts all files modified or created during `checkpoint`.
    func restore(_ checkpoint: CheckpointRecord) throws -> [URL] {
        let fm = FileManager.default
        var touchedURLs: [URL] = []

        for backup in checkpoint.fileBackups.reversed() {
            let targetURL = URL(fileURLWithPath: backup.absolutePath)
            if backup.existedBefore {
                if let backupURL = backup.backupFileURL, fm.fileExists(atPath: backupURL.path) {
                    let parent = targetURL.deletingLastPathComponent()
                    if !fm.fileExists(atPath: parent.path) {
                        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                    }
                    let data = try Data(contentsOf: backupURL)
                    try data.write(to: targetURL, options: .atomic)
                    touchedURLs.append(targetURL)
                }
            } else {
                // File was newly created by AI — remove it cleanly
                if fm.fileExists(atPath: targetURL.path) {
                    try fm.removeItem(at: targetURL)
                    touchedURLs.append(targetURL)
                }
            }
        }

        // Remove consumed checkpoint directory
        let checkpointDir: URL
        if checkpoint.isGitRepo {
            checkpointDir = checkpoint.projectRoot
                .appendingPathComponent(".git", isDirectory: true)
                .appendingPathComponent("thinkcode_checkpoints", isDirectory: true)
                .appendingPathComponent(checkpoint.id.uuidString, isDirectory: true)
        } else {
            checkpointDir = fm.homeDirectoryForCurrentUser
                .appendingPathComponent(".thinkcodestudio", isDirectory: true)
                .appendingPathComponent("checkpoints", isDirectory: true)
                .appendingPathComponent(checkpoint.id.uuidString, isDirectory: true)
        }
        try? fm.removeItem(at: checkpointDir)

        return touchedURLs
    }

    private func pruneOldCheckpoints(in containerDir: URL) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: containerDir,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        ), items.count > maxCheckpointsKept else { return }

        let sorted = items.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return lDate > rDate
        }
        for old in sorted.dropFirst(maxCheckpointsKept) {
            try? fm.removeItem(at: old)
        }
    }
}
