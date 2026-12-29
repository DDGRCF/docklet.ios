import SwiftUI
import UserNotifications

/// 通知回调可能先于账户恢复和窗口创建。只在对应窗口就绪后消费一次。
@Observable @MainActor final class AlertNavigation {
    static let shared = AlertNavigation()
    private(set) var pending: AlertDestination?
    private let storageKey = "docklet.alert.destinations"
    @ObservationIgnored private let scenes = NSMapTable<NSData, UIWindowScene>.strongToWeakObjects()
    @ObservationIgnored private var requestedWindow: String?

    private var stored: [AlertDestination] {
        get {
            guard let bytes = UserDefaults.standard.data(forKey: storageKey),
                  let all = try? JSONDecoder().decode([AlertDestination].self, from: bytes) else { return [] }
            return all.filter { $0.valid(at: .now) }
        }
        set {
            if newValue.isEmpty { UserDefaults.standard.removeObject(forKey: storageKey) }
            else if let bytes = try? JSONEncoder().encode(Array(newValue.prefix(128))) {
                UserDefaults.standard.set(bytes, forKey: storageKey)
            }
        }
    }

    func save(_ destination: AlertDestination) {
        stored = [destination] + stored.filter { $0.id != destination.id }
    }

    func remove(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        let records = stored
        let keep = records.filter { !identifiers.contains($0.id) }
        if keep.count != records.count { stored = keep }
    }

    func reset() {
        pending = nil
        stored = []
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    func open(_ key: String) {
        guard let target = stored.first(where: { $0.id == key }) else { return }
        remove([key])
        pending = target
        if let scene = scene(for: target), scene.activationState != .foregroundActive {
            let request = UISceneSessionActivationRequest(session: scene.session, userActivity: nil, options: nil)
            UIApplication.shared.activateSceneSession(for: request)
        }
    }

    func register(_ scene: UIWindowScene, for station: Data) {
        scenes.setObject(scene, forKey: station as NSData)
    }

    func unregister(_ scene: UIWindowScene, for station: Data) {
        if scenes.object(forKey: station as NSData) === scene { scenes.removeObject(forKey: station as NSData) }
    }

    func scene(for target: AlertDestination) -> UIWindowScene? { scenes.object(forKey: target.station as NSData) }

    func needsWindow(_ target: AlertDestination) -> Bool {
        guard requestedWindow != target.id, scene(for: target) == nil else { return false }
        requestedWindow = target.id
        return true
    }

    func take(_ target: AlertDestination) {
        if pending == target { pending = nil }
    }
}

/// 记录实际承载工作站的场景，避免依赖 connectedScenes 的无序遍历。
struct AlertSceneAnchor: UIViewRepresentable {
    let station: Data

    @MainActor final class Anchor: UIView {
        var station = Data()
        private weak var bound: UIWindowScene?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let bound { AlertNavigation.shared.unregister(bound, for: station) }
            bound = window?.windowScene
            if let bound { AlertNavigation.shared.register(bound, for: station) }
        }
    }

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.station = station
        anchor.isUserInteractionEnabled = false
        return anchor
    }
    func updateUIView(_ uiView: Anchor, context: Context) {}
}

struct AlertSessionNavigation: ViewModifier {
    let space: RemoteWorkspace
    @Binding var opening: AlertDestination?
    @State private var waiting: AlertDestination?
    @Environment(\.scenePhase) private var phase
    @Environment(\.horizontalSizeClass) private var width

    /// 冷启动后订阅会得到新的随机键。只有对话和请求都匹配时，才把新键交给当前界面。
    private var requestKey: String? {
        guard phase == .active, let waiting, opening == waiting, let chat = space.chat,
              chat.canWrite, chat.panel == nil, waiting.matches(chat.entry, conversation: chat.conversation),
              let request = chat.requests.first(where: { waiting.matches($0) }) else { return nil }
        return chat.notificationKeys[request.string("request_id")]
    }

    func body(content: Content) -> some View {
        content
            .background {
                if let device = space.account.session {
                    AlertSceneAnchor(station: AlertDestination.stationKey(device: device, stationID: space.station.id))
                }
            }
            .task(id: opening?.id) {
                guard let target = opening else { return }
                defer {
                    if waiting == target { waiting = nil }
                    if opening == target { opening = nil }
                }
                do {
                    try await locate(target)
                } catch is CancellationError {
                    return
                } catch {
                    if !Task.isCancelled { space.error = error.localizedDescription }
                }
            }
            .onChange(of: requestKey, initial: true) { _, token in
                guard let token else { return }
                waiting = nil
                opening = nil
                NotificationCenter.default.post(name: .dockletRequestOpened, object: token)
            }
    }

    @MainActor private func locate(_ target: AlertDestination) async throws {
        guard let device = space.account.session, target.valid(at: .now),
              target.station == AlertDestination.stationKey(device: device, stationID: space.station.id) else { return }
        let previous = space.chat
        if space.link == nil { await space.reconnect() }
        try Task.checkCancellation()
        guard let link = space.link else { throw LinkError.offline }
        let snapshot = try await link.call("list_sessions", [:], "sessions")
        try Task.checkCancellation()
        guard space.link === link, space.chat === previous else { return }
        let matches = snapshot.rows("sessions").filter { $0.flag("live") }.map { RemoteEntry($0) }
            .filter { target.matches($0, conversation: $0.conversation) }
        guard matches.count == 1, let entry = matches.first else {
            let message = NSLocalizedString("通知对应的会话已失效。", comment: "")
            if let previous { previous.error = message } else { space.error = message }
            return
        }
        try space.activate(entry)
        guard let chat = space.chat, target.needsRequest else { return }
        if width == .compact && chat.sharedPTY != nil { try await chat.setSharedTerminal(false) }
        try Task.checkCancellation()
        guard space.chat === chat, space.link === link else { return }
        waiting = target
        // 订阅确认和待办事件可先后到达。使用观察驱动打开，计时器只负责停止等待。
        try await Task.sleep(for: .seconds(12))
        guard waiting == target, space.chat === chat, space.link === link,
              target.matches(chat.entry, conversation: chat.conversation) else { return }
        chat.error = NSLocalizedString("未找到通知中的待办，请查看当前会话状态。", comment: "")
    }
}
