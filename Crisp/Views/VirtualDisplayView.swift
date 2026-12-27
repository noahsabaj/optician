import SwiftUI
import CoreGraphics

/// Tools > Virtual Displays: an on/off switch per saved display. Creating, editing and deleting are rare and
/// live in Advanced Settings.
struct VirtualDisplayView: View {
    @StateObject private var service = VirtualDisplayService.shared
    let openManager: () -> Void
    @State private var activatingID: UUID?
    @State private var activateError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(service.configs) { config in
                VirtualDisplaySwitchRow(
                    config: config,
                    isOn: service.isActive(config.id),
                    isBusy: activatingID == config.id,
                    setOn: { on in
                        if on { activate(config) } else { service.destroy(configID: config.id) }
                    }
                )
            }
            RowError(text: activateError)
            PanelRow("Manage Virtual Displays…", icon: "gearshape").panelRowButton(openManager)
        }
    }

    private func activate(_ config: VirtualDisplayService.VirtualDisplayConfig) {
        guard activatingID == nil else { return }
        activatingID = config.id
        activateError = nil
        Task { @MainActor in
            let ok = await service.create(config: config)
            activatingID = nil
            if !ok { showError(String(localized: "Failed to activate virtual display. Please try again."), in: $activateError) }
        }
    }
}

private struct VirtualDisplaySwitchRow: View {
    let config: VirtualDisplayService.VirtualDisplayConfig
    let isOn: Bool
    let isBusy: Bool
    let setOn: (Bool) -> Void

    var body: some View {
        PanelRow(icon: "display.2", active: isOn) {
            VStack(alignment: .leading, spacing: 1) {
                Text(config.name)
                    .font(.body)
                    .lineLimit(1)
                Text(verbatim: VirtualDisplayService.summary(config))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        } trailing: {
            if isBusy {
                ProgressView().controlSize(.small)
            } else {
                Toggle("", isOn: Binding(get: { isOn }, set: { setOn($0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityLabel(config.name)
            }
        }
    }
}

// MARK: - Advanced Settings tab

/// Advanced Settings > Virtual Displays: saved displays in a list with + and −, selected one's settings
/// below. Changes apply at once; a size or refresh change on a live display recreates it
/// (VirtualDisplayService.updateConfig).
struct AdvancedVirtualDisplaysTab: View {
    @ObservedObject private var service = VirtualDisplayService.shared
    @State private var selection: UUID?
    @State private var confirmDelete = false
    @State private var errorText: String?
    @State private var newConfig: VirtualDisplayService.VirtualDisplayConfig?

    static let sizes: [(label: String, width: Int, height: Int)] = [
        ("1920×1080 (FHD)", 1920, 1080),
        ("2560×1440 (QHD)", 2560, 1440),
        ("3840×2160 (4K)", 3840, 2160),
        ("5120×2880 (5K)", 5120, 2880),
        ("2732×2048 (iPad Pro 12.9″)", 2732, 2048),
        ("2388×1668 (iPad Pro 11″)", 2388, 1668),
        ("2360×1640 (iPad Air)", 2360, 1640),
        ("2048×1536 (iPad 4:3)", 2048, 1536)
    ]

    static func sizeIndex(of config: VirtualDisplayService.VirtualDisplayConfig) -> Int? {
        sizes.firstIndex { $0.width == config.width && $0.height == config.height }
    }

    var body: some View {
        let selected = service.configs.first(where: { $0.id == selection }) ?? service.configs.first
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                List(selection: Binding(get: { selected?.id }, set: { selection = $0 })) {
                    ForEach(service.configs) { config in
                        HStack {
                            Text(config.name)
                            Spacer()
                            Text(verbatim: VirtualDisplayService.summary(config)).foregroundStyle(.secondary)
                        }
                        .tag(config.id)
                    }
                }
                .listStyle(.bordered(alternatesRowBackgrounds: false))
                .frame(height: 110)
                .overlay {
                    if service.configs.isEmpty {
                        VStack(spacing: 8) {
                            Text("No virtual displays yet").foregroundStyle(.secondary)
                            Button("Create Virtual Display") { add() }
                        }
                    }
                }
                HStack(spacing: 0) {
                    Button { add() } label: { Image(systemName: "plus").frame(width: 22, height: 18) }
                        .accessibilityLabel("Create Virtual Display")
                    Divider().frame(height: 14)
                    Button { confirmDelete = true } label: { Image(systemName: "minus").frame(width: 22, height: 18) }
                        .disabled(selected == nil)
                        .accessibilityLabel("Delete")
                    Spacer()
                    ErrorText(text: errorText)
                }
                .buttonStyle(.borderless)
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, selected == nil ? 20 : 0)  // the editor's form has its own margin
            if let selected {
                VirtualDisplayEditor(config: selected, onError: show).id(selected.id)
            }
        }
        .frame(maxWidth: .infinity)  // the window sets the width, scroll bar included
        .sheet(item: $newConfig) { config in
            VirtualDisplayEditor(config: config, onError: show, onCreate: create)
                .frame(width: 440)
        }
        .alert("Confirm Deletion", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                if let id = selected?.id { service.removeConfig(id: id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let id = selected?.id, service.isActive(id) {
                Text("This virtual display is currently active. Deleting it will disable it immediately.")
            } else {
                Text("Are you sure you want to delete this virtual display configuration?")
            }
        }
    }

    private func add() {
        let size = Self.sizes.first { size in
            !service.configs.contains { $0.width == size.width && $0.height == size.height }
        } ?? Self.sizes[0]
        newConfig = VirtualDisplayService.VirtualDisplayConfig(
            name: String(localized: "Virtual Display"), width: size.width, height: size.height)
    }

    private func create(_ config: VirtualDisplayService.VirtualDisplayConfig) async -> Bool {
        if await service.addAndCreate(config) {
            selection = config.id
            return true
        }
        show(String(localized: "Failed to create virtual display. Please try again."))
        return false
    }

    private func show(_ error: String) { showError(error, in: $errorText) }
}

/// One virtual display's settings. Saved (`onCreate` nil): changes apply at once. New (`onCreate` set, in a
/// sheet): nothing happens until Create.
private struct VirtualDisplayEditor: View {
    typealias Config = VirtualDisplayService.VirtualDisplayConfig

    /// The editor's working copy; the name and a custom size as typed.
    private struct Fields {
        var draft: Config
        var name: String
        var custom: Bool
        var width: String
        var height: String

        @MainActor
        init(_ config: Config) {
            draft = config
            name = config.name
            custom = AdvancedVirtualDisplaysTab.sizeIndex(of: config) == nil
            width = String(config.width)
            height = String(config.height)
        }
    }

    /// The saved display as the service has it now.
    let config: Config
    let onError: (String) -> Void
    let onCreate: ((Config) async -> Bool)?
    @Environment(\.dismiss) private var dismiss
    @State private var fields: Fields
    @State private var isCreating = false

    init(config: Config, onError: @escaping (String) -> Void, onCreate: ((Config) async -> Bool)? = nil) {
        self.config = config
        self.onError = onError
        self.onCreate = onCreate
        _fields = State(initialValue: Fields(config))
    }

    private var isNew: Bool { onCreate != nil }

    var body: some View {
        if isNew {
            // A sheet sizes to the form's minimum (near zero for a grouped form), so give it a height with
            // its buttons under the form.
            VStack(spacing: 0) {
                form.frame(height: fields.custom ? 236 : 200)
                HStack {
                    Spacer()
                    if isCreating { ProgressView().controlSize(.small) }
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Create") { create() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(isCreating || (fields.custom && customSize == nil))
                }
                .padding([.horizontal, .bottom], 20)
            }
        } else {
            // Leaving the editor keeps a typed custom size, as Return would; a deleted display has nothing
            // left to save.
            form.onDisappear {
                guard VirtualDisplayService.shared.configs.contains(where: { $0.id == config.id }) else { return }
                commitTyped()
            }
            // A change from outside the editor (crispctl): take it, or the next edit here writes the old
            // copy back over it. The editor's own saves already match.
            .onChange(of: config) { _, saved in
                if saved != fields.draft { fields = Fields(saved) }
            }
        }
    }

    private var form: some View {
        Form {
            Section {
                TextField("Name", text: $fields.name)
                    .onSubmit { commitName() }
                Picker("Resolution", selection: Binding(
                    get: { fields.custom ? -1 : AdvancedVirtualDisplaysTab.sizeIndex(of: fields.draft) ?? -1 },
                    set: { index in
                        fields.custom = index < 0
                        if index >= 0 {
                            let size = AdvancedVirtualDisplaysTab.sizes[index]
                            save { $0.width = size.width; $0.height = size.height }
                        }
                    }
                )) {
                    ForEach(AdvancedVirtualDisplaysTab.sizes.indices, id: \.self) { i in
                        Text(verbatim: AdvancedVirtualDisplaysTab.sizes[i].label).tag(i)
                    }
                    Text("Custom…").tag(-1)
                }
                if fields.custom {
                    LabeledContent("Custom…") {
                        HStack(spacing: 6) {
                            TextField("Width", text: $fields.width).frame(width: 64)
                            Text(verbatim: "×").foregroundStyle(.secondary)
                            TextField("Height", text: $fields.height).frame(width: 64)
                        }
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .onSubmit { commitCustomSize() }
                    }
                }
                Picker("Refresh Rate", selection: Binding(
                    get: { fields.draft.refreshRate },
                    set: { rate in save { $0.refreshRate = rate } }
                )) {
                    ForEach(rateOptions, id: \.self) { Text(verbatim: RefreshRateFormat.label($0)).tag($0) }
                }
                // The 2x mode needs an even width and height.
                Toggle("Start in HiDPI", isOn: Binding(
                    get: { fields.draft.startsHiDPI == true },
                    set: { on in save { $0.startsHiDPI = on } }
                ))
                .disabled(!fields.draft.width.isMultiple(of: 2) || !fields.draft.height.isMultiple(of: 2))
                Toggle("Create at launch", isOn: Binding(
                    get: { fields.draft.autoCreate },
                    set: { on in save { $0.autoCreate = on } }
                ))
            }
        }
        .settingsForm()  // the sheet's form is sized to fit
    }

    private var rateOptions: [Double] {
        let options = VirtualDisplayService.refreshRateOptions
        let rate = fields.draft.refreshRate
        return options.contains(rate) ? options : (options + [rate]).sorted()
    }

    private var customSize: (width: Int, height: Int)? {
        guard let width = Int(fields.width), let height = Int(fields.height),
              CrispControlModel.virtualWidths.contains(width), CrispControlModel.virtualHeights.contains(height) else { return nil }
        return (width, height)
    }

    private func commitName() {
        let trimmed = fields.name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        save { $0.name = trimmed }
    }

    /// On Return or when the editor goes away, never per keystroke: typing 1920 passes through 192, which must not resize a live display.
    private func commitCustomSize() {
        guard let size = customSize else { return }
        save { $0.width = size.width; $0.height = size.height }
    }

    private func commitTyped() {
        commitName()
        if fields.custom { commitCustomSize() }
    }

    private func save(_ change: (inout Config) -> Void) {
        var updated = fields.draft
        change(&updated)
        guard updated != fields.draft else { return }
        fields.draft = updated
        guard !isNew else { return }
        Task { @MainActor in
            if !(await VirtualDisplayService.shared.updateConfig(updated)) {
                onError(String(localized: "Failed to update virtual display. Please try again."))
            }
        }
    }

    private func create() {
        guard let onCreate, !isCreating else { return }
        commitTyped()
        isCreating = true
        Task { @MainActor in
            let ok = await onCreate(fields.draft)
            isCreating = false
            if ok { dismiss() }
        }
    }
}
