# ThinkCode Studio

Ultra-lightweight, native macOS (14.0+ Sonoma or newer) AI Thinking & Coding IDE built with pure Swift 5.9+, SwiftUI, and AppKit — **zero Electron, zero web wrappers, 100% offline-ready with local Ollama**.

## Key Features
- **Local-First & Cloud-Ready AI Providers:** Pre-configured for Local Ollama (`http://localhost:11434/v1`, default model `inkling-2-mini`) with zero API key required. Instantly switch to OpenAI, OpenRouter / Anthropic, or custom OpenAI-compatible endpoints via the toolbar dropdown or **+ Add / Manage Providers** sheet (API keys stored in macOS Keychain).
- **Native 3-Pane Workspace + Bottom Terminal Drawer:**
  - **Left Sidebar — File Explorer:** Hierarchical tree of your granted project folder (macOS Security-Scoped Bookmarks remembered across restarts), search filter, hidden-files toggle, New File/Folder, Rename, Move to Trash, Reveal in Finder, and `@filename` chat attachment.
  - **Center Pane — AI Thinking & Coding Stream:** Streaming OpenAI-compatible SSE client (`URLSession` async/await), Markdown with syntax-highlighted code blocks, dedicated collapsible **Thinking Logic** card (`delta.reasoning_content` + `<think>...</think>` with live elapsed timer), and interactive permission cards (**Allow Read File** with per-project auto-allow toggle, **File Change Card** with Diff Review / Accept & Save / Reject, and **Command Permission Card** with Run in Terminal).
  - **Right Pane — Code Editor & Diff Viewer:** High-performance `NSTextView` with synchronized line-number gutter, `SF Mono`, adaptive syntax coloring, unsaved-dot tabs, `Cmd + S` save, plus Side-by-Side and Unified Diff Review modes.
  - **Bottom Drawer — Interactive `/bin/zsh` Terminal:** Real Darwin `forkpty` pseudo-terminal rooted in your active project folder with ANSI color support, interactive keyboard input, **Clear**, and a red **Stop Process (`Ctrl+C` / `SIGINT`)** button.
- **Mode Switcher:**
  - **Think / Architect Mode:** Read-only planning, system design, and debugging logic (file edits and shell commands disabled).
  - **Code / Build Mode:** Read files, propose diffs for review, and propose terminal commands for approval.

## Keyboard Shortcuts
| Shortcut | Action |
|---|---|
| `Cmd + O` | Open Project Folder |
| `Cmd + S` | Save Active File |
| `Cmd + J` | Toggle Integrated Terminal |
| `Cmd + B` | Toggle File Explorer |
| `Cmd + Shift + E` | Toggle Code Editor |
| `Cmd + Return` | Send Chat Message |
| `Cmd + .` | Stop Generating |
| `Cmd + ,` | Manage AI Providers & Models |
| `Cmd + Option + 1 / 2` | Switch Think / Code Mode |

## Project Structure
```text
Sources/ThinkCodeStudio/
├── ThinkCodeStudioApp.swift
├── Models/
│   ├── AppMode.swift
│   ├── ChatMessage.swift
│   ├── FileTreeNode.swift
│   └── LLMProvider.swift
├── Services/
│   ├── BookmarkService.swift
│   ├── DiffEngine.swift
│   ├── FileSystemService.swift
│   ├── KeychainService.swift
│   ├── LLMClient.swift
│   ├── PTYTerminalSession.swift
│   └── SyntaxHighlighter.swift
├── ViewModels/
│   └── WorkspaceViewModel.swift
└── Views/
    ├── ChatStreamView.swift
    ├── CodeEditorView.swift
    ├── ContentView.swift
    ├── DiffViewerView.swift
    ├── FileExplorerView.swift
    ├── MarkdownMessageView.swift
    ├── ProviderSettingsView.swift
    └── TerminalDrawerView.swift
```

## Build & Run
```bash
./scripts/build_app.sh
open "build/ThinkCode Studio.app"
```
> **Note:** On macOS 27 Command Line Tools without full Xcode installed, `scripts/build_app.sh` automatically selects `MacOSX26.5.sdk` for SwiftUI compatibility.
