import SwiftUI

struct SettingsView: View {
    @Environment(SettingsStore.self) private var store
    @Environment(ModelCatalog.self) private var catalog
    @Environment(\.dismiss) private var dismiss

    @State private var showKeySheet = false
    @State private var keyStatus: String?
    @State private var testingKey = false

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form {
                keySection
                modelsSection(settings: $store.settings)
                Section {
                    NavigationLink {
                        DictionaryEditor(terms: $store.settings.dictionary)
                    } label: {
                        LabeledContent("My terms", value: "\(store.settings.dictionary.count)")
                    }
                } header: {
                    Text("Dictionary")
                } footer: {
                    Text("Names and jargon you use. They're never flagged as mistakes, and the transcriber is told to expect them.")
                }
                voiceCommandsSection(settings: $store.settings)
                feedbackSection(settings: $store.settings)
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .sheet(isPresented: $showKeySheet) { APIKeySheet { keyStatus = "Key saved." } }
            .task { await catalog.load() }
        }
    }

    // MARK: Key

    private var keySection: some View {
        Section {
            if let masked = store.maskedSecret(.gatewayAPIKey) {
                LabeledContent("Saved key", value: masked)
                Button(testingKey ? "Testing…" : "Test key") { Task { await testKey() } }
                    .disabled(testingKey)
                Button("Replace key") { showKeySheet = true }
                Button("Remove key", role: .destructive) {
                    try? store.setSecret(nil, for: .gatewayAPIKey)
                    keyStatus = nil
                }
            } else {
                Button("Add key") { showKeySheet = true }
            }
        } header: {
            Text("Vercel AI Gateway")
        } footer: {
            if let keyStatus { Text(keyStatus) } else { Text("Used for analysis and for cloud transcription.") }
        }
    }

    private func testKey() async {
        testingKey = true
        defer { testingKey = false }
        let key = store.secret(.gatewayAPIKey)
        do {
            let credits = try await GatewayClient(apiKey: { key }).credits()
            keyStatus = "Key works. Balance: $\(credits.balance)."
        } catch {
            keyStatus = error.localizedDescription
        }
    }

    // MARK: Models

    private func modelsSection(settings: Binding<AppSettings>) -> some View {
        Section {
            NavigationLink {
                ModelPicker(
                    title: "Transcription",
                    selection: settings.transcriptionEngine,
                    models: catalog.transcriptionModels.filter(\.isStreamingTranscription),
                    extraOption: (AppSettings.onDeviceEngineID, "On-device (Apple)", "Free, private, works offline")
                )
            } label: {
                LabeledContent("Transcription", value: engineName(settings.wrappedValue.transcriptionEngine))
            }
            modelLink("Sentence checks", selection: settings.analysisModel)
            modelLink("Help requests", selection: settings.helpModel)
            modelLink("Fallback", selection: settings.fallbackModel)
        } header: {
            Text("Models")
        } footer: {
            if let error = catalog.lastError {
                Text(error)
            } else {
                Text("Sentence checks run after every sentence, so pick a fast model. The fallback is used if that model is unavailable.")
            }
        }
    }

    private func modelLink(_ title: String, selection: Binding<String>) -> some View {
        NavigationLink {
            ModelPicker(title: title, selection: selection, models: catalog.languageModels, extraOption: nil)
        } label: {
            LabeledContent(title, value: selection.wrappedValue)
        }
    }

    private func engineName(_ id: String) -> String {
        id == AppSettings.onDeviceEngineID ? "On-device" : id
    }

    // MARK: Voice commands

    private func voiceCommandsSection(settings: Binding<AppSettings>) -> some View {
        Section {
            LabeledContent("Help in Russian") {
                TextField("Phrase", text: settings.russianTrigger).multilineTextAlignment(.trailing)
            }
            LabeledContent("Help in English") {
                TextField("Phrase", text: settings.englishTrigger).multilineTextAlignment(.trailing)
            }
            LabeledContent("End request") {
                TextField("Phrases", text: Binding(
                    get: { settings.wrappedValue.endPhrases.joined(separator: ", ") },
                    set: { settings.wrappedValue.endPhrases = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
                ))
                .multilineTextAlignment(.trailing)
            }
            Stepper(value: settings.sentencePause, in: 0.4...2.0, step: 0.1) {
                LabeledContent("Sentence ends after", value: "\(settings.wrappedValue.sentencePause.formatted(.number.precision(.fractionLength(1)))) s pause")
            }
            Stepper(value: settings.helpSilence, in: 1.0...5.0, step: 0.5) {
                LabeledContent("Request ends after", value: "\(settings.wrappedValue.helpSilence.formatted(.number.precision(.fractionLength(1)))) s pause")
            }
        } header: {
            Text("Voice commands")
        } footer: {
            Text("Separate several end phrases with commas.")
        }
    }

    // MARK: Feedback

    private func feedbackSection(settings: Binding<AppSettings>) -> some View {
        Section("Feedback") {
            ForEach(FeedbackKind.allCases) { kind in
                Toggle(kind.title, isOn: Binding(
                    get: { settings.wrappedValue.feedbackKinds.contains(kind) },
                    set: { on in
                        if on { settings.wrappedValue.feedbackKinds.insert(kind) } else { settings.wrappedValue.feedbackKinds.remove(kind) }
                    }
                ))
            }
            Picker("Strictness", selection: settings.strictness) {
                ForEach(Strictness.allCases) { Text($0.title).tag($0) }
            }
            Picker("English", selection: settings.englishVariant) {
                ForEach(EnglishVariant.allCases) { Text($0.title).tag($0) }
            }
            Picker("Pronunciation", selection: settings.pronunciation) {
                ForEach(PronunciationMode.allCases) { Text($0.title).tag($0) }
            }
        }
    }
}

/// Searchable list of Gateway models with prices.
private struct ModelPicker: View {
    var title: String
    @Binding var selection: String
    var models: [GatewayModel]
    /// An option that isn't a Gateway model, like on-device transcription: (id, name, detail).
    var extraOption: (String, String, String)?

    @Environment(ModelCatalog.self) private var catalog
    @State private var query = ""
    @State private var customID = ""

    var body: some View {
        List {
            if let (id, name, detail) = extraOption, query.isEmpty {
                row(id: id, name: name, detail: detail)
            }
            ForEach(filtered) { model in
                row(id: model.id, name: model.id, detail: model.priceLabel)
            }
            Section {
                TextField("provider/model-id", text: $customID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { if !customID.isEmpty { selection = customID } }
            } footer: {
                Text("Not in the list? Type a model ID from the Gateway catalog.")
            }
        }
        .overlay {
            if models.isEmpty, catalog.isLoading { ProgressView() }
        }
        .searchable(text: $query)
        .navigationTitle(title)
        .refreshable { await catalog.load(force: true) }
    }

    private var filtered: [GatewayModel] {
        query.isEmpty ? models : models.filter { $0.id.localizedCaseInsensitiveContains(query) }
    }

    private func row(id: String, name: String, detail: String?) -> some View {
        Button {
            selection = id
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).foregroundStyle(.primary)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if selection == id { Image(systemName: "checkmark").foregroundStyle(Theme.pencil) }
            }
        }
    }
}

private struct DictionaryEditor: View {
    @Binding var terms: [DictionaryTerm]
    @State private var newTerm = ""

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("Add a term", text: $newTerm)
                        .autocorrectionDisabled()
                        .onSubmit(add)
                    Button("Add", action: add).disabled(newTerm.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Section {
                ForEach($terms) { $term in
                    VStack(alignment: .leading) {
                        TextField("Term", text: $term.term).font(.body.weight(.medium))
                        TextField("Often heard as (optional)", text: $term.soundsLike)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .onDelete { terms.remove(atOffsets: $0) }
            } footer: {
                if !terms.isEmpty {
                    Text("\u{201C}Often heard as\u{201D} is how the transcriber tends to write it, which helps map it back.")
                }
            }
        }
        .navigationTitle("Dictionary")
    }

    private func add() {
        let term = newTerm.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty, !terms.contains(where: { $0.term.caseInsensitiveCompare(term) == .orderedSame }) else { return }
        terms.insert(DictionaryTerm(term: term), at: 0)
        newTerm = ""
    }
}
