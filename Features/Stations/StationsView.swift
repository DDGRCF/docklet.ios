import SwiftUI

struct StationsView: View {
    let account: AccountModel
    @Environment(PreviewRouter.self) private var previews
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    @Environment(\.scenePhase) private var phase
    @State private var opening: AlertDestination?
    @State private var confirmLogout = false
    @State private var pairing = false
    @State private var enrollment: Enrollment?
    @State private var workspace: RemoteWorkspace?
    @State private var connection: Task<Void, Never>?
    @State private var waitingForLogin = false
    private var busy: Bool { connection != nil }
    @State private var error: String?

    var body: some View {
        List {
            if let message = error ?? account.error {
                Text(message).foregroundStyle(.red)
            }
            Section {
                if busy {
                    HStack {
                        if waitingForLogin { ProgressView("正在等待工作站上线…") }
                        else { ProgressView("正在验证工作站…") }
                        Spacer()
                        Button("取消") { connection?.cancel() }.buttonStyle(.borderless)
                    }
                } else if account.busy {
                    ProgressView("正在刷新…")
                }
                ForEach(account.stations ?? []) { station in
                    let paired = account.session?.pins[station.id] != nil
                    Button {
                        if paired { startConnection(station) } else { pairing = true }
                    } label: {
                        HStack(spacing: 12) {
                            SessionIcon(symbol: "desktopcomputer", highlighted: station.online && paired)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(station.name).font(.body.weight(.semibold))
                                Text(paired ? NSLocalizedString("已配对", comment: "") : NSLocalizedString("等待配对", comment: "")).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Circle().fill(station.online ? Color.green : Color.secondary).frame(width: 6, height: 6)
                            Text(!paired ? NSLocalizedString("配对", comment: "") : station.online ? NSLocalizedString("在线", comment: "") : NSLocalizedString("离线", comment: ""))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 56).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(busy || account.busy)
                }
                Button("配对工作站", systemImage: "qrcode.viewfinder") { pairing = true }
                    .frame(minHeight: 44)
                    .disabled(busy || account.busy)
            } header: {
                let devices = account.stations ?? []
                if !devices.isEmpty {
                    Text(String(format: NSLocalizedString("%1$@ 台在线，共 %2$@ 台", comment: ""), "\(devices.filter { $0.online }.count)", "\(devices.count)")).textCase(nil)
                }
            } footer: {
                Label(account.address, systemImage: "lock").font(.footnote.monospaced())
            }
            if let library = account.library {
                NavigationLink { OfflineThreads(library: library) } label: {
                    Label("离线副本", systemImage: "tray")
                }.disabled(busy || account.busy)
            }
        }
        .scrollContentBackground(.hidden)
        .background(SidekickStyle.sidebar)
        .navigationTitle("工作站")
        .onDisappear { connection?.cancel() }
        .onChange(of: alertID, initial: true) { _, _ in
            if workspace == nil { routeAlert(in: nil) }
        }
        .refreshable { if !busy { await account.reload() } }
        .toolbar {
            if supportsMultipleWindows {
                ToolbarItem(placement: .topBarLeading) {
                    Button("新建窗口", systemImage: "plus.rectangle.on.rectangle") {
                        openWindow(id: "workstations")
                    }
                    .accessibilityIdentifier("newWorkstationWindow")
                    .keyboardShortcut("n", modifiers: .command)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu("账号", systemImage: "person.crop.circle") {
                    NavigationLink { AlertPreferences() } label: { Label("任务提醒", systemImage: "bell.badge") }
                    NavigationLink { D3Settings() } label: { Label("伙伴动作", systemImage: "pawprint") }
                    AppearancePicker().pickerStyle(.menu)
                    Divider()
                    Button("退出登录", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                        confirmLogout = true
                    }
                }.disabled(account.busy || busy)
            }
        }
        .confirmationDialog("退出并移除本机登录凭据、配对记录、草稿和离线副本？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { Task { await account.logout() } }
        }
        .sheet(isPresented: $pairing, onDismiss: {
            if let submission = enrollment {
                enrollment = nil
                startConnection(nil, submission)
            }
        }) {
            if let origin = account.session?.origin {
                PairStation(origin: origin) { enrollment = $0 }
            }
        }
        .fullScreenCover(item: $workspace) { space in
            RemoteWorkspaceView(space: space)
                .modifier(AlertSessionNavigation(space: space, opening: $opening))
                .onChange(of: alertID, initial: true) { _, _ in routeAlert(in: space) }
                .onDisappear { space.close() }
        }
    }

    private var alertID: String? {
        guard phase == .active, !previews.isPresenting, !busy, !account.busy, !pairing, account.stations != nil else { return nil }
        return AlertNavigation.shared.pending?.id
    }

    private func routeAlert(in space: RemoteWorkspace?) {
        let router = AlertNavigation.shared
        guard let id = alertID, let target = router.pending, target.id == id,
              let device = account.session, let stations = account.stations else { return }
        guard let station = stations.first(where: {
            device.pins[$0.id] != nil && target.station == AlertDestination.stationKey(device: device, stationID: $0.id)
        }) else {
            router.take(target)
            return
        }
        if let space {
            guard space.station.id == station.id else {
                if supportsMultipleWindows, router.needsWindow(target) { openWindow(id: "workstations") }
                return
            }
            router.take(target)
            opening = target
        } else if router.scene(for: target) == nil {
            router.take(target)
            startConnection(station, alert: target)
        }
    }

    private func startConnection(_ known: Station?, _ enrollment: Enrollment? = nil, alert: AlertDestination? = nil) {
        guard !busy else { return }
        error = nil
        waitingForLogin = enrollment?.action == .login
        connection = Task {
            defer { connection = nil; waitingForLogin = false }
            await connect(known, enrollment, alert)
        }
    }

    private func connect(_ known: Station?, _ enrollment: Enrollment?, _ alert: AlertDestination?) async {
        do {
            try Task.checkCancellation()
            let device = try await account.credentials()
            let station: Station
            let pin: Data
            if let enrollment {
                station = try await RelayClient(device.origin.absoluteString).approve(enrollment, device: device)
                pin = enrollment.key
                waitingForLogin = false
            } else if let known, let key = device.pins[known.id] {
                station = known
                pin = key
            } else { throw LinkError.handshake }
            try Task.checkCancellation()
            guard account.session?.tokens.device_id == device.tokens.device_id else { throw RelayFailure.expired }
            let space = RemoteWorkspace(account: account, station: station)
            try await space.open(device: device, pin: pin, secret: enrollment?.secret)
            opening = alert
            workspace = space
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error is WireFailure ? LinkError.handshake.localizedDescription : error.localizedDescription
        }
    }
}
