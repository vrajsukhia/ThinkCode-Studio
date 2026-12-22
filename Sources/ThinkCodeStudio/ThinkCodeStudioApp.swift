import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var workspaceViewModel: WorkspaceViewModel?
    private var didAttemptQuitSummary = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !didAttemptQuitSummary, let vm = workspaceViewModel else {
            return .terminateNow
        }
        didAttemptQuitSummary = true
        guard vm.shouldSummarizeCurrentSession else {
            return .terminateNow
        }

        Task { @MainActor in
            await vm.syncSessionSummary(timeoutInterval: 3.5)
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
struct ThinkCodeStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var vm = WorkspaceViewModel()

    var body: some Scene {
        WindowGroup("ThinkCode Studio") {
            ContentView(vm: vm)
                .frame(minWidth: 980, minHeight: 620)
                .onAppear {
                    appDelegate.workspaceViewModel = vm
                }
        }
        .defaultSize(width: 1360, height: 840)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Project Folder…") {
                    vm.openFolderPicker()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("New Conversation") {
                    vm.clearChat()
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])

                Divider()

                Button("Save Active File") {
                    vm.saveActiveDocument()
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(vm.activeDocument == nil)
            }

            CommandMenu("View") {
                Button(vm.isSidebarVisible ? "Hide File Explorer" : "Show File Explorer") {
                    vm.isSidebarVisible.toggle()
                }
                .keyboardShortcut("b", modifiers: .command)

                Button(vm.isEditorVisible ? "Hide Code Editor" : "Show Code Editor") {
                    vm.isEditorVisible.toggle()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])

                Button(vm.isTerminalVisible ? "Hide Integrated Terminal" : "Show Integrated Terminal") {
                    vm.toggleTerminal()
                }
                .keyboardShortcut("j", modifiers: .command)

                Divider()

                Button("Switch to Think / Architect Mode") {
                    vm.mode = .think
                }
                .keyboardShortcut("1", modifiers: [.command, .option])

                Button("Switch to Code / Build Mode") {
                    vm.mode = .code
                }
                .keyboardShortcut("2", modifiers: [.command, .option])
            }

            CommandMenu("AI") {
                Button("Chat History…") {
                    vm.showChatHistoryPopover.toggle()
                }
                .keyboardShortcut("h", modifiers: .command)

                Button("Memory & Rules…") {
                    vm.showMemorySheet = true
                }
                .keyboardShortcut("m", modifiers: .command)

                Button("Manage Providers & Models…") {
                    vm.showProviderSheet = true
                }
                .keyboardShortcut(",", modifiers: .command)

                Button("Stop Generating") {
                    vm.stopGeneration()
                }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!vm.isGenerating)

                Button("Stop Terminal Process (SIGINT)") {
                    vm.terminal.sendInterrupt()
                }
                .disabled(!vm.terminal.isRunning)
            }
        }
    }
}
