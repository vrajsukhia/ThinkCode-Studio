import SwiftUI

struct DiffViewerView: View {
    let action: ProposedAction
    @ObservedObject var vm: WorkspaceViewModel

    private var diff: DiffResult {
        DiffEngine.computeDiff(
            original: action.originalContent ?? "",
            modified: action.proposedContent ?? ""
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            diffHeader
            Divider()

            if let explanation = action.explanation, !explanation.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Text(explanation)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.03))
                Divider()
            }

            ScrollView([.vertical, .horizontal]) {
                if vm.diffDisplayMode == .sideBySide {
                    sideBySideContent
                } else {
                    unifiedContent
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
    }

    private var diffHeader: some View {
        HStack(spacing: 8) {
            Button {
                vm.rightPaneMode = .editor
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .help("Back to Editor")

            Image(systemName: action.isNewFile ? "doc.badge.plus" : "doc.text.magnifyingglass")
                .foregroundStyle(action.isNewFile ? Color.green : Color.accentColor)

            VStack(alignment: .leading, spacing: 1) {
                Text(action.path ?? action.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    Text(action.isNewFile ? "NEW FILE" : "PROPOSED EDIT")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("+\(diff.addedCount)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.green)
                    Text("-\(diff.removedCount)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.red)
                }
            }

            Spacer()

            if vm.canUndoLastAIChange {
                Button {
                    vm.undoLastAIChange()
                } label: {
                    Label("Undo Last AI Edit", systemImage: "arrow.uturn.backward")
                }
                .controlSize(.small)
                .help("Revert last AI turn (\(vm.lastCheckpointSummary ?? ""))")
            }

            Picker("", selection: $vm.diffDisplayMode) {
                ForEach(DiffDisplayMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 170)
            .controlSize(.small)

            if action.status == .pending {
                Button("Reject") {
                    vm.rejectAction(actionID: action.id)
                }
                .controlSize(.small)

                Button {
                    vm.acceptFileChange(actionID: action.id)
                } label: {
                    Label("Accept & Save", systemImage: "checkmark.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .controlSize(.small)
            } else {
                statusPill(action.status)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func statusPill(_ status: ActionStatus) -> some View {
        let label: String
        let color: Color
        switch status {
        case .accepted: (label, color) = ("Applied", .green)
        case .rejected: (label, color) = ("Rejected", .red)
        case .running: (label, color) = ("Running…", .accentColor)
        case .executed: (label, color) = ("Executed", .green)
        case .failed: (label, color) = ("Failed", .orange)
        case .stopped: (label, color) = ("Stopped", .yellow)
        case .skipped: (label, color) = ("Skipped", .secondary)
        case .pending: (label, color) = ("Pending", .secondary)
        }
        return Text(label)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.14)))
    }

    private var sideBySideContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text("ORIGINAL")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .frame(minWidth: 340, maxWidth: .infinity, alignment: .leading)
                Divider()
                Text("PROPOSED")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .frame(minWidth: 340, maxWidth: .infinity, alignment: .leading)
            }
            .background(Color.primary.opacity(0.04))
            Divider()

            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(diff.sideBySideRows) { row in
                    HStack(spacing: 0) {
                        sideCell(lineNumber: row.leftLineNumber, text: row.leftText, kind: row.leftKind)
                            .frame(minWidth: 340, maxWidth: .infinity, alignment: .leading)
                        Divider()
                        sideCell(lineNumber: row.rightLineNumber, text: row.rightText, kind: row.rightKind)
                            .frame(minWidth: 340, maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .font(.system(size: vm.editorFontSize, design: .monospaced))
        .textSelection(.enabled)
    }

    private func sideCell(lineNumber: Int?, text: String, kind: DiffLineKind) -> some View {
        HStack(spacing: 8) {
            Text(lineNumber.map(String.init) ?? "")
                .font(.system(size: max(10, vm.editorFontSize - 1.5), design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(width: 34, alignment: .trailing)

            Text(text.isEmpty ? " " : text)
                .foregroundStyle(kind == .spacer ? .tertiary : .primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 10)
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 6)
        .background(backgroundColor(for: kind))
    }

    private var unifiedContent: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(diff.unifiedLines) { line in
                HStack(spacing: 8) {
                    Text(line.leftLineNumber.map(String.init) ?? "")
                        .frame(width: 32, alignment: .trailing)
                        .foregroundStyle(.tertiary)
                    Text(line.rightLineNumber.map(String.init) ?? "")
                        .frame(width: 32, alignment: .trailing)
                        .foregroundStyle(.tertiary)
                    Text(prefixSymbol(for: line.kind))
                        .frame(width: 12)
                        .foregroundStyle(symbolColor(for: line.kind))
                    Text(line.text.isEmpty ? " " : line.text)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 16)
                }
                .font(.system(size: vm.editorFontSize, design: .monospaced))
                .padding(.vertical, 2)
                .padding(.horizontal, 8)
                .background(backgroundColor(for: line.kind))
            }
        }
        .textSelection(.enabled)
    }

    private func prefixSymbol(for kind: DiffLineKind) -> String {
        switch kind {
        case .added: return "+"
        case .removed: return "-"
        case .context, .spacer: return " "
        }
    }

    private func symbolColor(for kind: DiffLineKind) -> Color {
        switch kind {
        case .added: return .green
        case .removed: return .red
        case .context, .spacer: return .secondary
        }
    }

    private func backgroundColor(for kind: DiffLineKind) -> Color {
        switch kind {
        case .added: return Color.green.opacity(0.14)
        case .removed: return Color.red.opacity(0.14)
        case .spacer: return Color.primary.opacity(0.03)
        case .context: return Color.clear
        }
    }
}
