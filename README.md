# ThinkCode Studio

Ultra-lightweight, native macOS (14.0+ Sonoma or newer) AI Thinking & Coding IDE built with pure Swift 5.9+, SwiftUI, and AppKit — **zero Electron, zero web wrappers, 100% offline-ready with local Apple Silicon MLX & Ollama**.

## Key Features
- **Local MLX & Multi-Provider Engine:**
  - Native Apple Silicon **MLX** support (`http://localhost:8080/v1`, e.g., `mlx-community/Inkling-2-Mini-4bit`, `8192` output tokens with automatic seamless continuation on `finish_reason == "length"`, `repetition_penalty: 1.15`, and **`Low / Med / High` Thinking Effort** selector).
  - Pre-configured presets for **Ollama** (`http://localhost:11434/v1`), **OpenAI**, **OpenRouter / Anthropic**, and custom OpenAI-compatible endpoints via the **+ Add / Manage Providers** sheet (API keys stored securely in macOS Keychain).
- **3-Expert Intent Router & Two-Layer Tool Execution:**
  - Deterministic `<1ms` Swift `ExpertRouter` selects only the exact expert profile and allowed tools per turn: **Research & Architecture** (`search_code`, `read_file_range`, `list_project_files`), **Code Builder** (`search_code`, `read_file_range`, `edit_file`, `write_file`), and **Terminal & Git Ops** (`run_command`, `read_file_range`).
  - Compact Markdown fenced ````tool` blocks (` :: ` separators) with zero JSON overhead, thinking-block tool rescue, **Studio Smart Auto-Dispatch** fallback, and anti-loop execution guards.
  - Fast `ripgrep` (`rg`) codebase search (with Swift fallback), interactive **Diff Approval Cards** with **1-click Undo** checkpoints (`git stash create` / local snapshot backups), and closed-loop Darwin `forkpty` terminal execution with automatic output/exit-code feedback.
- **0ms Inline Chat Summaries & Live Telemetry:**
  - Every completed AI response captures a hidden inline `<!-- TURN_SUMMARY: ... -->` entry, appends sequential `1. 2. 3...` steps into `<sessionID>.json`, and upserts one clean card per `chatID` in `~/.thinkcodestudio/session_summaries.md` (with automatic overflow meta-compression when long).
  - Top-toolbar **`~tok · GB RAM`** live telemetry pill (green `<10k`, amber `10k–16k`, red `>16k`) sampling active prompt tokens and `mlx_lm.server` RSS memory every 5s, paired with an instant **0ms Clean Context** button (`sparkles`).
  - Continuous selectable AppKit `NSTextView` transcript with **non-copyable attachment footers** showing **`Copy response`** + persistent timing & token usage (`⚡ 14.2s · 3.1k in · 640 out (3.7k tok)`).
- **Native 3-Pane Workspace + GitHub Integration:**
  - **Left Sidebar — File Explorer:** Security-Scoped Bookmark persistence, search filter, hidden-files toggle, New/Rename/Trash/Reveal, and `@filename` chat attachments.
  - **Right Pane — Code Editor & Diff Viewer:** High-performance `NSTextView` with line numbers, `SF Mono`, syntax coloring, unsaved-dot tabs, `Cmd + S` save, and Side-by-Side / Unified Diff Review.
  - **Bottom Drawer — Interactive `/bin/zsh` Terminal:** ANSI colors, live streaming output, **Clear**, **Skip & Go to Next**, and red **Stop Process (`Ctrl+C` / `SIGINT`)**.
  - **Git & GitHub Popover:** Active branch & changed-file badge, **AI Generate Commit Message**, and **Commit & Push to GitHub**.

## Keyboard Shortcuts
| Shortcut | Action |
|---|---|
| `Cmd + O` | Open Project Folder |
| `Cmd + S` | Save Active File |
| `Cmd + Shift + N` | New Chat (instant 0ms) |
| `Cmd + H` | Chat History & Expandable Summaries |
| `Cmd + M` | Memory & Rules / Chat Summary |
| `Cmd + J` | Toggle Integrated Terminal |
| `Cmd + B` | Toggle File Explorer |
| `Cmd + Shift + E` | Toggle Code Editor |
| `Return` / `Shift + Return` | Send Message / New Line |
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
│   ├── ChatHistoryService.swift
│   ├── CheckpointService.swift
│   ├── CommandRunnerService.swift
│   ├── DiffEngine.swift
│   ├── FileSystemService.swift
│   ├── GitService.swift
│   ├── KeychainService.swift
│   ├── LLMClient.swift
│   ├── MemoryService.swift
│   ├── PTYTerminalSession.swift
│   ├── SyntaxHighlighter.swift
│   ├── WorkspaceSearchService.swift
│   └── WorkspaceStackDetector.swift
├── ViewModels/
│   └── WorkspaceViewModel.swift
└── Views/
    ├── ChatHistoryPopoverView.swift
    ├── ChatStreamView.swift
    ├── ChatTranscriptTextView.swift
    ├── CodeEditorView.swift
    ├── ContentView.swift
    ├── DiffViewerView.swift
    ├── FileExplorerView.swift
    ├── GitPopoverView.swift
    ├── MarkdownMessageView.swift
    ├── MemorySettingsView.swift
    ├── ProviderSettingsView.swift
    └── TerminalDrawerView.swift
```

## Build & Install
```bash
./scripts/build_app.sh
rm -rf "/Applications/ThinkCode Studio.app"
cp -R "build/ThinkCode Studio.app" /Applications/
open "/Applications/ThinkCode Studio.app"
```
> **Note:** On macOS 27 Command Line Tools without full Xcode installed, `scripts/build_app.sh` automatically selects `MacOSX26.5.sdk` for SwiftUI compatibility.
