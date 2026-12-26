import SwiftUI

private struct FolderBrowser: View {
    let space: RemoteWorkspace
    @Binding var selected: String
    @Environment(\.dismiss) private var dismiss
    @State private var path = ""
    @State private var data: Fields = [:]
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            if !data.isEmpty {
                Text(data.string("current_path")).font(.footnote.monospaced())
                Button("选用此目录") {
                    Task {
                        do {
                            guard let link = space.link else { throw LinkError.offline }
                            let reply = try await link.call("add_workspace",
                                ["path": data.string("current_path"), "register_workspace": true], "add_workspace_resp")
                            space.folders = reply.rows("workspaces").map { $0.string("cwd") }
                            selected = reply.string("path")
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }
                if !data.string("parent_path").isEmpty {
                    Button("上一级", systemImage: "arrow.up") { path = data.string("parent_path") }
                }
                ForEach(data.rows("dirs"), id: \.selfPath) { dir in
                    Button(dir.string("name"), systemImage: "folder") { path = dir.string("path") }
                }
            }
        }
        .navigationTitle("工作站目录")
        .task(id: path) {
            data = [:]
            error = nil
            do {
                guard let link = space.link else { throw LinkError.offline }
                let reply = try await link.call("browse_host_dirs", ["path": path], "browse_host_dirs_resp")
                if !Task.isCancelled { data = reply }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

private extension Dictionary where Key == String, Value == Any {
    var selfPath: String { string("path") }
}

struct NewSession: View {
    let space: RemoteWorkspace
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var desktop = false
    @State private var tool = ""
    @State private var cwd = ""
    @State private var terminal = false
    @State private var busy = false
    @State private var error: String?
    @State private var editing = false
    @State private var drafts: [String: AgentIdentity] = [:]
    @State private var quotaRevision = 0
    @State private var refreshing = false
    @State private var quotaError: String?

    private var canDiscover: Bool { space.capabilities.contains("desktop_sessions_v1") }
    private var tools: [String] {
        space.tools.filter { $0 != "shell" } + (space.supportsPTY ? ["shell"] : [])
    }

    var body: some View {
        NavigationStack {
            Form {
                if canDiscover {
                    Picker("添加会话", selection: $desktop) {
                        Text("新建会话").tag(false)
                        Text("桌面会话").tag(true)
                    }
                    .pickerStyle(.segmented).disabled(busy)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                }
                if canDiscover && desktop {
                    DesktopBrowser(space: space, submitting: $busy) { dismiss() }
                } else {
                    Group { setup }.disabled(busy)
                }
            }
            .scrollContentBackground(.hidden).background(SidekickStyle.sidebar)
            .navigationTitle(canDiscover ? NSLocalizedString("添加会话", comment: "") : NSLocalizedString("新建会话", comment: ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
                if !desktop {
                    ToolbarItem(placement: .confirmationAction) {
                        if busy { ProgressView() }
                        else {
                            Button("开始", action: start)
                                .disabled(!tools.contains(tool) || !space.folders.contains(cwd) || space.link == nil)
                        }
                    }
                }
            }
            .onAppear {
                if tool.isEmpty { tool = tools.first ?? "" }
                if cwd.isEmpty { cwd = space.folders.first ?? "" }
            }
            .sheet(isPresented: $editing) {
                AgentAvatarEditor(store: space.avatars, sessionKey: "", tool: tool, initial: drafts[tool]) { drafts[tool] = $0 }
            }
        }
        .interactiveDismissDisabled(busy)
    }

    @ViewBuilder private var setup: some View {
        Section {
            ForEach(tools, id: \.self) { name in
                Button { tool = name } label: {
                    AgentChoice(name: name, identity: drafts[name], selected: tool == name, quota: space.quota(tool: name))
                }
                .buttonStyle(.plain).accessibilityAddTraits(tool == name ? .isSelected : [])
            }
            if tools.isEmpty { Text("工作站上未检测到已安装的工具。") }
            if let quotaError { Text(verbatim: quotaError).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            HStack {
                Text("工具")
                Spacer()
                if refreshing { ProgressView().controlSize(.small) }
                else {
                    Button("刷新额度", systemImage: "arrow.clockwise") { quotaRevision += 1 }
                        .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                }
            }
        }
        .task(id: phase == .active ? quotaRevision : -1) {
            guard phase == .active else { return }
            defer { if !Task.isCancelled { refreshing = false } }
            for delay in [0, 3, 10] {
                if delay > 0 {
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                }
                refreshing = true
                do { try await space.refreshQuotas(); quotaError = nil }
                catch { if !Task.isCancelled { quotaError = error.localizedDescription } }
                refreshing = false
            }
        }
        if !tool.isEmpty && tool != "shell" {
            Section {
                if !terminal { Button { editing = true } label: {
                    HStack {
                        Label("编辑头像", systemImage: "person.crop.circle")
                        Spacer()
                        if let identity = drafts[tool] { Text(verbatim: identity.name).foregroundStyle(.secondary) }
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                }
                }
                if space.supportsPTY { Toggle("终端会话", isOn: $terminal) }
            }
        }
        Section {
            if !space.folders.isEmpty {
                Picker("工作区", selection: $cwd) {
                    ForEach(space.folders, id: \.self) { Text(verbatim: $0).tag($0) }
                }.pickerStyle(.navigationLink)
            }
            NavigationLink(NSLocalizedString("浏览并添加工作区", comment: "")) { FolderBrowser(space: space, selected: $cwd) }
        }
        if let error { Text(verbatim: error).foregroundStyle(.red) }
    }

    private func start() {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await space.start(tool: tool, cwd: cwd, terminal: terminal || tool == "shell", avatar: drafts[tool])
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct AgentChoice: View {
    let name: String
    let identity: AgentIdentity?
    let selected: Bool
    let quota: Fields

    var body: some View {
        HStack(spacing: 12) {
            AgentIconOrAvatar(tool: name, identity: identity, iconSize: 25, avatarSize: 36, phase: "still", badge: true)
                .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if name == "shell" { Text("独立 Shell").font(.headline) }
                    else { Text(verbatim: name).font(.headline) }
                    if !quota.string("plan").isEmpty {
                        Text(verbatim: quota.string("plan")).font(.caption.weight(.medium))
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(SidekickStyle.prompt, in: Capsule())
                    }
                }
                let windows = QuotaWindow.windows(quota)
                if !windows.isEmpty {
                    let amounts = windows.map { "\($0.label)  \(100 - $0.used)%" }.joined(separator: "   ·   ")
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { Text("剩余额度"); Text(verbatim: amounts) }
                        VStack(alignment: .leading, spacing: 2) { Text("剩余额度"); Text(verbatim: amounts) }
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                } else if !quota.string("summary").isEmpty {
                    Text(verbatim: quota.string("summary")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(selected ? SidekickStyle.accent : Color.secondary.opacity(0.4))
                .accessibilityHidden(true)
        }.frame(minHeight: 48).contentShape(Rectangle())
    }
}
