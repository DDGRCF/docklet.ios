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
    @State private var pose = AvatarInspection()
    @State private var tab = 0
    @State private var category: Int
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    @Namespace private var categories
    @State private var confirming = false
    @State private var showingRoom = false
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
                let layout = AvatarEditorLayout(size: proxy.size, accessible: typeSize.isAccessibilitySize)
                editor(layout)
                    .padding(.horizontal, layout.inset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(SidekickStyle.paper)
            .navigationTitle("avatar.sheet_title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("avatar.cancel", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("cancelAvatar")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("avatar.apply", systemImage: "checkmark") { apply(draft) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("applyAvatar")
                }
            }
            .sheet(isPresented: $showingRoom) {
                AvatarPlayroom(person: $draft, neighbors: store.neighbors(except: sessionKey))
            }
            .confirmationDialog("avatar.reset_message", isPresented: $confirming, titleVisibility: .visible) {
                Button("avatar.reset", role: .destructive) { apply(nil) }
            }
        }
        .tint(SidekickStyle.accent)
        .presentationSizing(.page)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder private func editor(_ layout: AvatarEditorLayout) -> some View {
        let inspector = AvatarInspector(identity: draft, size: layout.imageSize, pose: $pose) { showingRoom = true }
        if let width = layout.previewWidth {
            HStack(alignment: .top, spacing: AvatarEditorLayout.gap) {
                ScrollView {
                    inspector.padding(.vertical, 12)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: width)
                VStack(spacing: 12) {
                    tabs.padding(.top, 12)
                    ScrollView {
                        controls(layout).padding(.bottom, 24)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .scrollBounceBehavior(.basedOnSize)
                    .id(tab)
                }
            }
        } else {
            ScrollView {
                VStack(spacing: 18) {
                    inspector
                    tabs
                    controls(layout)
                }
                .frame(maxWidth: layout.controlsWidth)
                .padding(.top, 8).padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private var tabs: some View {
        let picker = Picker("avatar.sheet_title", selection: $tab) {
            Text("avatar.gallery").tag(0)
            Text("avatar.care").tag(1)
            Text("avatar.profile").tag(2)
        }
        return Group {
            if typeSize.isAccessibilitySize {
                picker.pickerStyle(.menu).controlSize(.large)
            } else {
                picker.pickerStyle(.segmented)
            }
        }
        .accessibilityIdentifier("avatarTabs")
        .onChange(of: tab) { pose = AvatarInspection() }
    }

    @ViewBuilder private func controls(_ layout: AvatarEditorLayout) -> some View {
        switch tab {
        case 1: growthControls(width: layout.controlsWidth)
        case 2: profile
        default: gallery(layout)
        }
    }

    private var categoryPicker: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(CabinCatalog.sections.indices, id: \.self) { index in
                        let selected = category == index
                        Button {
                            withAnimation(reduced ? nil : .snappy(duration: 0.23)) {
                                category = index
                                reader.scrollTo(index, anchor: .center)
                            }
                        } label: {
                            Text(LocalizedStringKey("avatar." + CabinCatalog.sections[index]))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(selected ? SidekickStyle.accent : Color.secondary)
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background {
                                    if selected {
                                        Capsule().fill(SidekickStyle.prompt)
                                            .matchedGeometryEffect(id: "category", in: categories)
                                    }
                                }
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("avatarCategory-\(index)")
                        .id(index)
                    }
                }
            }
            .onAppear { reader.scrollTo(category, anchor: .center) }
        }
    }

    private func gallery(_ layout: AvatarEditorLayout) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: AvatarEditorLayout.tileGap, alignment: .top),
                            count: layout.columns)
        return VStack(alignment: .leading, spacing: 10) {
            categoryPicker
            LazyVGrid(columns: columns, alignment: .center, spacing: 14) {
                ForEach(CabinCatalog.groups[category], id: \.self) { slot in
                    portraitButton(slot, size: layout.tileSize)
                }
            }
            .sensoryFeedback(.selection, trigger: draft.portrait)
        }
    }

    private func portraitButton(_ slot: Int, size: CGFloat) -> some View {
        let selected = draft.portrait == slot
        let tint = PixelImageRenderer.color(from: CabinCatalog.background(slot))
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return Button {
            draft.portrait = slot
            pose = AvatarInspection()
        } label: {
            VStack(spacing: 6) {
                AgentAvatar(identity: AgentIdentity(tool: tool, portrait: slot, growth: draft.growth), size: size)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 2)
                    .background(tint.opacity(scheme == .dark ? (selected ? 0.22 : 0.09) : (selected ? 0.95 : 0.5)), in: shape)
                    .background(SidekickStyle.sidebar, in: shape)
                    .overlay {
                        shape.strokeBorder(selected ? SidekickStyle.accent : SidekickStyle.rule, lineWidth: selected ? 2 : 0.5)
                    }
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.white, SidekickStyle.ink)
                                .padding(6).accessibilityHidden(true)
                        }
                    }
                Text(LocalizedStringKey("avatar." + CabinCatalog.name(slot)))
                    .font(.footnote.weight(selected ? .semibold : .medium))
                    .foregroundStyle(selected ? SidekickStyle.accent : Color.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("avatarPortrait-\(slot)")
    }

    private var profile: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 16) {
                profileField("avatar.nickname", prompt: Text(verbatim: draft.tool), text: $draft.name, limit: 24)
                Divider()
                profileField("avatar.bio", prompt: Text("avatar.bio_prompt"), text: $draft.bio, limit: 80, axis: .vertical)
            }
            .padding(16)
            .background(SidekickStyle.surface, in: .rect(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(SidekickStyle.rule) }
            Label("avatar.local", systemImage: "lock")
                .font(.footnote).foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            if hasCustom {
                Button("avatar.reset", role: .destructive) { confirming = true }
                    .frame(minHeight: 44)
            }
        }
    }

    private func profileField(_ label: LocalizedStringKey, prompt: Text, text: Binding<String>, limit: Int,
                              axis: Axis = .horizontal) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).font(.subheadline.weight(.semibold))
                Spacer()
                Text(verbatim: "\(text.wrappedValue.count)/\(limit)")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            TextField(label, text: text, prompt: prompt, axis: axis)
                .lineLimit(1...4)
                .onChange(of: text.wrappedValue) { _, value in
                    if value.count > limit { text.wrappedValue = String(value.prefix(limit)) }
                }
        }
    }

    private func growthControls(width: CGFloat) -> some View {
        let growth = draft.growth
        let stage = NSLocalizedString("avatar." + AvatarInspector.stages[growth.stage], comment: "")
        let status = String(format: NSLocalizedString("avatar.growth_status", comment: ""), stage, growth.ageDays, growth.tasks)
        let actions = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: 8))
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: status).font(.subheadline.weight(.semibold))
                ProgressView(value: growth.progress).accessibilityLabel(Text(verbatim: status))
            }
            .padding(.top, 8)
            stagePicker(width: width)
            if pose.stage != nil {
                Button("avatar.back_to_current", systemImage: "arrow.uturn.backward") {
                    pose = AvatarInspection()
                }
                .frame(minHeight: 44)
                .accessibilityIdentifier("avatarCurrentStage")
                Text("avatar.growth_preview").font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("avatar.growth_hint").font(.footnote).foregroundStyle(.secondary)
            }
            Divider()
            actions {
                ForEach(AvatarHabit.allCases, id: \.rawValue) { habit in
                    careButton(habit)
                }
            }
            Text(verbatim: String(format: NSLocalizedString("avatar.care_progress", comment: ""), growth.steps))
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func stagePicker(width: CGFloat) -> some View {
        let cellWidth = typeSize.isAccessibilitySize ? 136 : max(60, floor((width - 24) / 5))
        let selected = pose.stage ?? draft.growth.stage
        return ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 6) {
                    ForEach(AvatarInspector.stages.indices, id: \.self) { index in
                        let active = index == selected
                        Button {
                            pose = AvatarInspection(stage: index == draft.growth.stage ? nil : index)
                        } label: {
                            VStack(spacing: 6) {
                                AgentAvatar(identity: draft, size: min(86, cellWidth), previewStage: index)
                                    .background(active ? SidekickStyle.prompt : SidekickStyle.sidebar, in: Circle())
                                    .overlay {
                                        Circle().strokeBorder(active ? SidekickStyle.accent : .clear, lineWidth: 2)
                                    }
                                Text(LocalizedStringKey("avatar." + AvatarInspector.stages[index]))
                                    .font(.caption.weight(active ? .bold : .medium))
                                    .multilineTextAlignment(.center)
                            }
                            .foregroundStyle(active ? SidekickStyle.accent : Color.secondary)
                            .frame(width: cellWidth)
                        }
                        .buttonStyle(.plain)
                        .id(index)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .accessibilityIdentifier("avatarStage-\(index)")
                    }
                }
            }
            .onAppear { reader.scrollTo(selected, anchor: .center) }
            .onChange(of: selected) { reader.scrollTo(selected, anchor: .center) }
        }
    }

    private func careButton(_ habit: AvatarHabit) -> some View {
        let choice: (label: LocalizedStringKey, icon: String, action: String) = switch habit {
        case .study: ("avatar.study", "book", "read")
        case .train: ("avatar.train", "figure.run", "jump")
        case .bond: ("avatar.bond", "heart", "love")
        }
        return Button {
            draft.growth.experience(habit)
            care.append(habit)
            pose.play(choice.action)
        } label: {
            VStack(spacing: 6) {
                Image(systemName: choice.icon).font(.title3)
                Text(choice.label).font(.subheadline.weight(.medium))
            }
            .frame(maxWidth: .infinity, minHeight: 54)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 16))
    }
}
