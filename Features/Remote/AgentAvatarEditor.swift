import SwiftUI
import BotMotion

/// 编辑中的养护、形象与伙伴关系统一在保存时写入。新建会话可传回草稿，等启动成功再保存。
struct AgentAvatarEditor: View {
    let store: AgentIdentities
    let sessionKey: String
    let tool: String
    private let onApply: ((AgentIdentity?) -> Void)?
    private let hasCustom: Bool
    @State private var draft: AgentIdentity
    @State private var controller = AgentAvatarController()
    @State private var tab = 0
    @State private var category: Int
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var previewStage: Int?
    @State private var yaw: Float = 0
    @State private var zoom: CGFloat = 1
    @GestureState private var rotation: Float = 0
    @GestureState private var pinch: CGFloat = 1
    @State private var confirming = false
    @State private var showingRoom = false
    @State private var preview = "idle"
    @State private var care: [AvatarHabit] = []
    @Environment(\.dismiss) private var dismiss

    init(store: AgentIdentities, sessionKey: String, tool: String, initial: AgentIdentity? = nil,
         onApply: ((AgentIdentity?) -> Void)? = nil) {
        self.store = store
        self.sessionKey = sessionKey
        self.tool = tool
        self.onApply = onApply
        let existing = onApply == nil ? store.getOrNull(sessionKey, tool: tool) : initial
        hasCustom = existing != nil
        let item = existing ?? AgentIdentity(tool: tool)
        _draft = State(initialValue: item)
        _category = State(initialValue: item.portrait / 9)
    }

    private var angle: Float? {
        let value = yaw + rotation
        return value == 0 ? nil : value
    }

    private func resetView() {
        zoom = 1
        yaw = 0
        previewStage = nil
    }

    private func apply(_ item: AgentIdentity?) {
        if let onApply { onApply(item) }
        else if var item {
            // 编辑期间会话可能刚完成一轮，保留新结算的任务。
            if let fresh = store.getOrNull(sessionKey, tool: tool) {
                item.growth = fresh.growth
                for activity in care { item.growth.experience(activity) }
            }
            store.save(sessionKey, item)
        } else { store.clear(sessionKey) }
        dismiss()
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                if proxy.size.width >= 660, proxy.size.height >= 400, !typeSize.isAccessibilitySize {
                    HStack(alignment: .top, spacing: 24) {
                        VStack(spacing: 20) {
                            inspector
                            playroom
                        }
                        .frame(width: min(340, proxy.size.width * 0.4))
                        ScrollView { controls }
                    }
                    .padding(20)
                } else {
                    ScrollView {
                        VStack(spacing: 18) {
                            inspector
                            controls
                            playroom
                        }
                        .padding(18)
                    }
                }
            }
            .navigationTitle("avatar.sheet_title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("avatar.cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("avatar.apply") { apply(draft) }
                        .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .sheet(isPresented: $showingRoom) {
                AvatarPlayroom(person: $draft, neighbors: store.neighbors(except: sessionKey))
            }
            .confirmationDialog("avatar.reset_message", isPresented: $confirming, titleVisibility: .visible) {
                Button("avatar.reset", role: .destructive) { apply(nil) }
            }
        }
        .presentationSizing(.page)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var controls: some View {
        VStack(spacing: 18) {
            Picker("avatar.sheet_title", selection: $tab) {
                Text("avatar.gallery").tag(0)
                Text("avatar.care").tag(1)
                Text("avatar.profile").tag(2)
            }
            .pickerStyle(.segmented)
            .onChange(of: tab) { _, _ in resetView(); preview = "idle" }
            switch tab {
            case 1: growthControls
            case 2: profile
            default: gallery
            }
        }
    }

    private var playroom: some View {
        Button {
            showingRoom = true
        } label: {
            Label("avatar.room", systemImage: "circle.hexagongrid")
        }.buttonStyle(.bordered).controlSize(.large)
    }

    private var inspector: some View {
        VStack(spacing: 8) {
            AgentAvatar(identity: draft, size: 164, phase: preview, yawOverride: angle, controller: controller,
                        previewStage: previewStage)
                .scaleEffect(max(0.72, min(2, zoom * pinch)))
                .frame(maxWidth: .infinity, minHeight: 200, maxHeight: 200)
                .background(PixelImageRenderer.color(from: CabinCatalog.background(draft.portrait)).opacity(0.42))
                .clipShape(.rect(cornerRadius: 24))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 6)
                    .updating($rotation) { value, state, _ in state = Float(value.translation.width) * 0.025 }
                    .onEnded { value in yaw += Float(value.translation.width) * 0.025 })
                .simultaneousGesture(MagnifyGesture()
                    .updating($pinch) { value, state, _ in state = value.magnification }
                    .onEnded { value in zoom = min(2, max(0.72, zoom * value.magnification)) })
                .onTapGesture(count: 2) {
                    if angle != nil || zoom != 1 { resetView() }
                    else { previewStage = nil; controller.signature() }
                }
                .onTapGesture { controller.tap() }
            HStack {
                Menu {
                    ForEach(["idle", "wave", "jump", "thinking", "shy", "spin", "working", "approval", "question", "done", "failed", "stopped", "read", "love"], id: \.self) { action in
                        Button(LocalizedStringKey("avatar." + action)) { resetView(); preview = action }
                    }
                } label: { Label(LocalizedStringKey("avatar." + preview), systemImage: "play.circle") }
                Spacer()
                Button {
                    resetView()
                    preview = "idle"
                    controller.signature()
                } label: { Label("avatar.signature", systemImage: "sparkles") }
            }.font(.subheadline)
            Text("avatar.inspector_hint").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var gallery: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(CabinCatalog.sections.indices, id: \.self) { index in
                            Button(LocalizedStringKey("avatar." + CabinCatalog.sections[index])) {
                                category = index
                                reader.scrollTo(index, anchor: .center)
                            }
                            .id(index)
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .tint(category == index ? SidekickStyle.accent : .secondary)
                            .accessibilityAddTraits(category == index ? .isSelected : [])
                        }
                    }
                }
                .onAppear { reader.scrollTo(category, anchor: .center) }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: typeSize.isAccessibilitySize ? 2 : 3), spacing: 12) {
                ForEach(CabinCatalog.groups[category], id: \.self) { slot in
                    portraitButton(slot)
                }
            }
        }
    }

    private func portraitButton(_ slot: Int) -> some View {
        let selected = draft.portrait == slot
        return Button {
            draft.portrait = slot
            resetView()
            controller.tap()
        } label: {
            VStack(spacing: 4) {
                AgentAvatar(identity: AgentIdentity(tool: tool, portrait: slot, growth: draft.growth), size: 72)
                Text(LocalizedStringKey("avatar." + CabinCatalog.name(slot)))
                    .font(.caption.weight(.medium)).lineLimit(2, reservesSpace: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(selected ? SidekickStyle.accent.opacity(0.13) : SidekickStyle.surface, in: .rect(cornerRadius: 16))
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, SidekickStyle.accent).padding(5)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var profile: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("avatar.nickname", text: $draft.name)
                .onChange(of: draft.name) { _, value in draft.name = String(value.prefix(24)) }
            TextField("avatar.bio", text: $draft.bio, axis: .vertical)
                .onChange(of: draft.bio) { _, value in draft.bio = String(value.prefix(80)) }
            Text("avatar.local").font(.footnote).foregroundStyle(.secondary)
            if hasCustom { Button("avatar.reset", role: .destructive) { confirming = true } }
        }.textFieldStyle(.roundedBorder)
    }

    private var growthControls: some View {
        let growth = draft.growth
        let stages = ["young", "growing", "mature", "awake", "mythic"]
        return VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: String(format: NSLocalizedString("avatar.growth_status", comment: ""),
                                  NSLocalizedString("avatar." + stages[growth.stage], comment: ""), growth.ageDays, growth.tasks))
                .font(.subheadline.bold())
            ProgressView(value: growth.progress)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(-1..<5, id: \.self) { index in
                        Button(LocalizedStringKey("avatar." + (index < 0 ? "current" : stages[index]))) {
                            resetView()
                            previewStage = index < 0 ? nil : index
                        }
                        .buttonStyle(.bordered)
                        .tint((previewStage ?? -1) == index ? SidekickStyle.accent : Color.secondary)
                    }
                }
            }
            Text(previewStage == nil ? LocalizedStringKey("avatar.growth_hint") : LocalizedStringKey("avatar.growth_preview"))
                .font(.footnote).foregroundStyle(.secondary)
            HStack {
                ForEach(AvatarHabit.allCases, id: \.rawValue) { activity in
                    Button(LocalizedStringKey(["avatar.study", "avatar.train", "avatar.bond"][activity.rawValue])) {
                        resetView()
                        draft.growth.experience(activity)
                        care.append(activity)
                        preview = ["read", "jump", "love"][activity.rawValue]
                    }
                    .buttonStyle(.bordered)
                }
            }
            Text(verbatim: String(format: NSLocalizedString("avatar.care_progress", comment: ""), growth.steps))
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
