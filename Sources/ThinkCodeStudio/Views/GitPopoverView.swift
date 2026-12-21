import SwiftUI

struct GitPopoverView: View {
    @ObservedObject var vm: WorkspaceViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()

            if vm.gitStatus.isGitRepo {
                changedFilesSection
                Divider()
                commitSection
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("Not a Git Repository")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("Open a folder initialized with Git to view branches, commit, and push to GitHub.")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }
        }
        .padding(14)
        .frame(width: 360)
        .onAppear {
            vm.refreshGitStatus()
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(vm.gitStatus.isGitRepo ? vm.gitStatus.branch : "Git")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                if let remote = vm.gitStatus.remoteURL {
                    Text(remote)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else if vm.gitStatus.isGitRepo {
                    Text("Local repository (no origin remote)")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
            Button {
                vm.refreshGitStatus()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.borderless)
            .help("Refresh Git Status")
        }
    }

    private var changedFilesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("CHANGES (\(vm.gitStatus.changedCount))")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if vm.canUndoLastAIChange {
                    Button {
                        vm.undoLastAIChange()
                    } label: {
                        Label("Undo Last AI Edit", systemImage: "arrow.uturn.backward")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .controlSize(.mini)
                }
            }

            if vm.gitStatus.changedFiles.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.green)
                    Text("Working tree clean")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(vm.gitStatus.changedFiles.prefix(40)) { file in
                            HStack(spacing: 7) {
                                Text(file.label)
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(statusColor(file.label))
                                    .frame(width: 14)
                                Text(file.path)
                                    .font(.system(size: 11, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                .frame(maxHeight: 130)
            }
        }
    }

    private var commitSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("COMMIT MESSAGE")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    Task {
                        await vm.generateAICommitMessage()
                    }
                } label: {
                    HStack(spacing: 4) {
                        if vm.isGeneratingCommitMessage {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10))
                        }
                        Text(vm.isGeneratingCommitMessage ? "Drafting…" : "AI Generate Commit Message")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                }
                .buttonStyle(.borderless)
                .disabled(vm.isGeneratingCommitMessage || vm.gitStatus.changedFiles.isEmpty)
            }

            TextField("feat: describe your changes", text: $vm.commitMessageDraft)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
                .onSubmit {
                    if !vm.commitMessageDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !vm.gitStatus.changedFiles.isEmpty {
                        vm.performGitCommit(push: true)
                    }
                }

            if let feedback = vm.gitActionFeedback {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: feedback.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(feedback.isError ? Color.orange : Color.green)
                    Text(feedback.text)
                        .font(.system(size: 11))
                        .foregroundStyle(feedback.isError ? Color.orange : .secondary)
                        .lineLimit(3)
                }
            }

            HStack(spacing: 8) {
                Button {
                    vm.performGitCommit(push: false)
                } label: {
                    Text("Commit")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.regular)
                .disabled(vm.isCommittingGit || vm.gitStatus.changedFiles.isEmpty || vm.commitMessageDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button {
                    vm.performGitCommit(push: true)
                } label: {
                    HStack(spacing: 5) {
                        if vm.isCommittingGit {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.up.circle.fill")
                        }
                        Text("Commit & Push to GitHub")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(vm.isCommittingGit || vm.gitStatus.changedFiles.isEmpty || vm.commitMessageDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func statusColor(_ label: String) -> Color {
        switch label {
        case "A", "U": return .green
        case "D": return .red
        case "R": return .purple
        default: return .orange
        }
    }
}
