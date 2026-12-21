import Foundation

enum DiffEngine {
    static func splitLines(_ text: String) -> [String] {
        if text.isEmpty { return [] }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        return normalized.components(separatedBy: "\n")
    }

    static func computeDiff(original: String, modified: String) -> DiffResult {
        let oldLines = splitLines(original)
        let newLines = splitLines(modified)

        if oldLines == newLines {
            var unified: [DiffLine] = []
            var sideBySide: [DiffSideBySideRow] = []
            for (idx, line) in oldLines.enumerated() {
                unified.append(DiffLine(kind: .context, leftLineNumber: idx + 1, rightLineNumber: idx + 1, text: line))
                sideBySide.append(DiffSideBySideRow(
                    leftLineNumber: idx + 1,
                    leftText: line,
                    leftKind: .context,
                    rightLineNumber: idx + 1,
                    rightText: line,
                    rightKind: .context
                ))
            }
            return DiffResult(unifiedLines: unified, sideBySideRows: sideBySide, addedCount: 0, removedCount: 0)
        }

        // Trim common prefix and suffix for O(n) speedup on typical edits
        var prefixLen = 0
        let minLen = min(oldLines.count, newLines.count)
        while prefixLen < minLen && oldLines[prefixLen] == newLines[prefixLen] {
            prefixLen += 1
        }

        var suffixLen = 0
        while suffixLen < (minLen - prefixLen)
            && oldLines[oldLines.count - 1 - suffixLen] == newLines[newLines.count - 1 - suffixLen] {
            suffixLen += 1
        }

        let midOld = Array(oldLines[prefixLen ..< (oldLines.count - suffixLen)])
        let midNew = Array(newLines[prefixLen ..< (newLines.count - suffixLen)])

        var rawOps: [DiffOp] = []
        for i in 0 ..< prefixLen {
            rawOps.append(.equal(oldIndex: i, newIndex: i, text: oldLines[i]))
        }

        if midOld.count * midNew.count <= 450_000 {
            let lcsOps = computeLCSOps(midOld, midNew, oldOffset: prefixLen, newOffset: prefixLen)
            rawOps.append(contentsOf: lcsOps)
        } else {
            // Fast fallback for huge diffs
            for (i, line) in midOld.enumerated() {
                rawOps.append(.delete(oldIndex: prefixLen + i, text: line))
            }
            for (i, line) in midNew.enumerated() {
                rawOps.append(.insert(newIndex: prefixLen + i, text: line))
            }
        }

        for i in 0 ..< suffixLen {
            let oldIdx = oldLines.count - suffixLen + i
            let newIdx = newLines.count - suffixLen + i
            rawOps.append(.equal(oldIndex: oldIdx, newIndex: newIdx, text: oldLines[oldIdx]))
        }

        return buildResult(from: rawOps)
    }

    private enum DiffOp {
        case equal(oldIndex: Int, newIndex: Int, text: String)
        case delete(oldIndex: Int, text: String)
        case insert(newIndex: Int, text: String)
    }

    private static func computeLCSOps(
        _ a: [String],
        _ b: [String],
        oldOffset: Int,
        newOffset: Int
    ) -> [DiffOp] {
        let m = a.count
        let n = b.count
        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)

        if m > 0 && n > 0 {
            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if a[i] == b[j] {
                        dp[i][j] = dp[i + 1][j + 1] + 1
                    } else {
                        dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                    }
                }
            }
        }

        var ops: [DiffOp] = []
        var i = 0
        var j = 0
        while i < m && j < n {
            if a[i] == b[j] {
                ops.append(.equal(oldIndex: oldOffset + i, newIndex: newOffset + j, text: a[i]))
                i += 1
                j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                ops.append(.delete(oldIndex: oldOffset + i, text: a[i]))
                i += 1
            } else {
                ops.append(.insert(newIndex: newOffset + j, text: b[j]))
                j += 1
            }
        }
        while i < m {
            ops.append(.delete(oldIndex: oldOffset + i, text: a[i]))
            i += 1
        }
        while j < n {
            ops.append(.insert(newIndex: newOffset + j, text: b[j]))
            j += 1
        }
        return ops
    }

    private static func buildResult(from ops: [DiffOp]) -> DiffResult {
        var unified: [DiffLine] = []
        var sideBySide: [DiffSideBySideRow] = []
        var added = 0
        var removed = 0

        var pendingDeletes: [(Int, String)] = []
        var pendingInserts: [(Int, String)] = []

        func flushPending() {
            let count = max(pendingDeletes.count, pendingInserts.count)
            for idx in 0 ..< count {
                let del = idx < pendingDeletes.count ? pendingDeletes[idx] : nil
                let ins = idx < pendingInserts.count ? pendingInserts[idx] : nil
                sideBySide.append(
                    DiffSideBySideRow(
                        leftLineNumber: del.map { $0.0 + 1 },
                        leftText: del?.1 ?? "",
                        leftKind: del == nil ? .spacer : .removed,
                        rightLineNumber: ins.map { $0.0 + 1 },
                        rightText: ins?.1 ?? "",
                        rightKind: ins == nil ? .spacer : .added
                    )
                )
            }
            pendingDeletes.removeAll()
            pendingInserts.removeAll()
        }

        for op in ops {
            switch op {
            case .equal(let oldIdx, let newIdx, let text):
                flushPending()
                unified.append(DiffLine(kind: .context, leftLineNumber: oldIdx + 1, rightLineNumber: newIdx + 1, text: text))
                sideBySide.append(
                    DiffSideBySideRow(
                        leftLineNumber: oldIdx + 1,
                        leftText: text,
                        leftKind: .context,
                        rightLineNumber: newIdx + 1,
                        rightText: text,
                        rightKind: .context
                    )
                )
            case .delete(let oldIdx, let text):
                removed += 1
                pendingDeletes.append((oldIdx, text))
                unified.append(DiffLine(kind: .removed, leftLineNumber: oldIdx + 1, rightLineNumber: nil, text: text))
            case .insert(let newIdx, let text):
                added += 1
                pendingInserts.append((newIdx, text))
                unified.append(DiffLine(kind: .added, leftLineNumber: nil, rightLineNumber: newIdx + 1, text: text))
            }
        }
        flushPending()

        return DiffResult(
            unifiedLines: unified,
            sideBySideRows: sideBySide,
            addedCount: added,
            removedCount: removed
        )
    }
}
