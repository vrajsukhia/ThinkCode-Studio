import SwiftUI

struct ProviderSettingsView: View {
    @ObservedObject var vm: WorkspaceViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var editingID: UUID?
    @State private var name: String = ""
    @State private var kind: ProviderKind = .ollama
    @State private var baseURL: String = ""
    @State private var modelsText: String = ""
    @State private var selectedModel: String = ""
    @State private var temperature: Double = 0.2
    @State private var isOfflineLocal: Bool = true
    @State private var apiKeyInput: String = ""
    @State private var hasStoredKey: Bool = false
    @State private var fetchStatus: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("AI Providers & Models")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Run offline with local Ollama or switch seamlessly to cloud APIs. Keys are stored in macOS Keychain.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)

            Divider()

            HStack(spacing: 0) {
                providerListSidebar
                    .frame(width: 220)
                Divider()
                providerEditorForm
            }
        }
        .frame(width: 720, height: 500)
        .onAppear {
            loadProviderIntoEditor(vm.selectedProvider)
        }
    }

    private var providerListSidebar: some View {
        VStack(spacing: 0) {
            List(selection: $editingID) {
                ForEach(vm.providers) { provider in
                    HStack(spacing: 8) {
                        Image(systemName: provider.kind.iconName)
                            .foregroundStyle(provider.isOfflineLocal ? Color.green : Color.accentColor)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(provider.name)
                                .font(.system(size: 12.5, weight: .medium))
                                .lineLimit(1)
                            Text(provider.selectedModel)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if provider.id == vm.selectedProviderID {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .tag(provider.id)
                    .padding(.vertical, 2)
                }
            }
            .listStyle(.sidebar)
            .onChange(of: editingID) { _, newID in
                if let newID, let provider = vm.providers.first(where: { $0.id == newID }) {
                    loadProviderIntoEditor(provider)
                }
            }

            Divider()

            HStack(spacing: 6) {
                Menu {
                    ForEach(ProviderKind.allCases) { preset in
                        Button {
                            createNewProvider(preset: preset)
                        } label: {
                            Label(preset.displayName, systemImage: preset.iconName)
                        }
                    }
                } label: {
                    Label("Add Provider", systemImage: "plus")
                        .font(.system(size: 12))
                }
                .menuStyle(.borderlessButton)

                Spacer()

                if vm.providers.count > 1, let currentID = editingID,
                   let current = vm.providers.first(where: { $0.id == currentID }) {
                    Button(role: .destructive) {
                        vm.deleteProvider(current)
                        loadProviderIntoEditor(vm.selectedProvider)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11.5))
                    }
                    .buttonStyle(.borderless)
                    .help("Remove Provider")
                }
            }
            .padding(10)
        }
    }

    private var providerEditorForm: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    TextField("Provider Name", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13, weight: .medium))

                    Toggle("Local / Offline", isOn: $isOfflineLocal)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Provider Type")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $kind) {
                        ForEach(ProviderKind.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    .labelsHidden()
                    .onChange(of: kind) { _, newKind in
                        if baseURL.isEmpty {
                            baseURL = newKind.defaultBaseURL
                        }
                        if newKind == .ollama {
                            isOfflineLocal = true
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("OpenAI-Compatible Base URL")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("http://localhost:11434/v1", text: $baseURL)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("API Key (macOS Keychain)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if hasStoredKey {
                            Label("Stored securely", systemImage: "lock.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.green)
                        } else if !kind.requiresAPIKey {
                            Text("Optional for local Ollama")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    SecureField(hasStoredKey ? "•••••••••••• (leave unchanged or enter new key)" : "sk-...", text: $apiKeyInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Models (comma-separated)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            Task {
                                await discoverModels()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                if vm.isFetchingModels {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                }
                                Text("Fetch from Endpoint")
                            }
                            .font(.system(size: 11))
                        }
                        .controlSize(.small)
                    }

                    TextField("inkling-2-mini, deepseek-r1:8b", text: $modelsText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))

                    if let status = fetchStatus {
                        Text(status)
                            .font(.system(size: 10.5))
                            .foregroundStyle(status.hasPrefix("Found") ? Color.green : Color.orange)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Default Model")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField("inkling-2-mini", text: $selectedModel)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Temperature")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format: "%.2f", temperature))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $temperature, in: 0...1.2, step: 0.05)
                }

                Divider()

                HStack {
                    if hasStoredKey, let id = editingID, let prov = vm.providers.first(where: { $0.id == id }) {
                        Button("Clear Keychain Key", role: .destructive) {
                            KeychainService.deleteAPIKey(account: prov.keychainAccount)
                            hasStoredKey = false
                            apiKeyInput = ""
                        }
                        .controlSize(.small)
                    }
                    Spacer()
                    Button {
                        saveCurrentProvider()
                    } label: {
                        Label("Save & Use Provider", systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(18)
        }
    }

    private func loadProviderIntoEditor(_ provider: LLMProviderConfig) {
        editingID = provider.id
        name = provider.name
        kind = provider.kind
        baseURL = provider.baseURL
        modelsText = provider.models.joined(separator: ", ")
        selectedModel = provider.selectedModel
        temperature = provider.temperature
        isOfflineLocal = provider.isOfflineLocal
        apiKeyInput = ""
        hasStoredKey = KeychainService.hasAPIKey(account: provider.keychainAccount)
        fetchStatus = nil
    }

    private func createNewProvider(preset: ProviderKind) {
        let newConfig = LLMProviderConfig(
            name: preset == .custom ? "Custom Provider" : preset.displayName,
            kind: preset,
            baseURL: preset.defaultBaseURL,
            models: preset.defaultModels,
            selectedModel: preset.defaultModels.first,
            temperature: 0.2,
            isOfflineLocal: preset == .ollama
        )
        vm.upsertProvider(newConfig, apiKey: nil)
        loadProviderIntoEditor(newConfig)
    }

    private func buildConfig() -> LLMProviderConfig {
        let parsedModels = modelsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let finalModels = parsedModels.isEmpty ? [selectedModel.isEmpty ? "default" : selectedModel] : parsedModels
        let chosen = selectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return LLMProviderConfig(
            id: editingID ?? UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? kind.displayName : name,
            kind: kind,
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            models: finalModels,
            selectedModel: chosen.isEmpty ? finalModels[0] : chosen,
            temperature: temperature,
            isOfflineLocal: isOfflineLocal
        )
    }

    private func saveCurrentProvider() {
        let cfg = buildConfig()
        let keyToSave: String? = apiKeyInput.isEmpty ? nil : apiKeyInput
        vm.upsertProvider(cfg, apiKey: keyToSave)
        hasStoredKey = KeychainService.hasAPIKey(account: cfg.keychainAccount)
        apiKeyInput = ""
        vm.showBanner("Saved \(cfg.name) (\(cfg.selectedModel))", kind: .success)
    }

    private func discoverModels() async {
        let cfg = buildConfig()
        let overrideKey = apiKeyInput.isEmpty ? nil : apiKeyInput
        let discovered = await vm.fetchModelsForProvider(cfg, apiKeyOverride: overrideKey)
        if !discovered.isEmpty {
            let existing = modelsText
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            var merged = existing
            for model in discovered where !merged.contains(model) {
                merged.append(model)
            }
            modelsText = merged.joined(separator: ", ")
            if selectedModel.isEmpty { selectedModel = merged[0] }
            fetchStatus = "Found \(discovered.count) model(s) from server."
        } else if let err = vm.modelFetchError {
            fetchStatus = "Could not fetch: \(err)"
        } else {
            fetchStatus = "No models returned by endpoint."
        }
    }
}
