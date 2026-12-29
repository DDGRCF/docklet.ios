import ActivityKit
import SwiftUI
import UserNotifications

// Only pass IDs and value types across the main actor boundary.
enum SessionActivity {
    private typealias Live = Activity<SessionAttributes>
    typealias Content = ActivityContent<SessionAttributes.ContentState>

    @concurrent static func update(_ id: String, content: Content) async {
        guard !Task.isCancelled else { return }
        await Live.activities.first { $0.id == id }?.update(content)
    }

    @concurrent static func end(_ id: String, content: Content?, immediate: Bool) async {
        await Live.activities.first { $0.id == id }?.end(
            content, dismissalPolicy: immediate ? .immediate : .after(Date().addingTimeInterval(12)))
    }
}

final class AlertDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = AlertDelegate()
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        []
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let key = response.notification.request.identifier
        await MainActor.run { AlertNavigation.shared.open(key) }
    }
}

extension Notification.Name {
    static let dockletRequestOpened = Notification.Name("docklet.request.opened")
}

struct AlertPreferences: View {
    @AppStorage("docklet.session.alerts") private var alerts = false
    @AppStorage("docklet.session.live") private var live = true
    @State private var blocked = false
    @State private var requesting = false

    var body: some View {
        Form {
            Section {
                Toggle("锁屏与灵动岛", isOn: $live)
                Toggle("审批、提问与本轮结束", isOn: Binding(get: { alerts }, set: { enabled in
                    guard enabled else {
                        alerts = false
                        AlertNavigation.shared.reset()
                        return
                    }
                    requesting = true
                    Task {
                        defer { requesting = false }
                        let center = UNUserNotificationCenter.current()
                        alerts = (try? await center.requestAuthorization(options: [.alert, .sound])) == true
                        blocked = !alerts
                    }
                })).disabled(requesting)
                if blocked || !ActivityAuthorizationInfo().areActivitiesEnabled {
                    Link(NSLocalizedString("打开系统设置", comment: ""), destination: URL(string: UIApplication.openSettingsURLString)!)
                }
            } footer: {
                Text("仅跟踪当前连接的对话。锁屏仅显示工具和任务状态。灵动岛需要支持的机型。应用挂起或退出后无法接收新事件。")
            }
        }
        .navigationTitle("任务提醒")
        .task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            blocked = settings.authorizationStatus == .denied
            if blocked { alerts = false }
        }
    }
}

@MainActor final class SessionAlerts {
    private var activity: Activity<SessionAttributes>?
    private var previous: SessionSignal = .idle
    private var lastCount = 0
    private var requestID = ""
    private var requestKeys: [String: String] = [:]
    private var since = Date()
    private var pendingEnd: Task<Void, Never>?
    private var update: Task<Void, Never>?
    private var lastUpdate = Date.distantPast
    private let key = UUID().uuidString
    private let tool: String
    private let station: Data
    private let entry: RemoteEntry
    private var convId: String
    private var resultKey: String?
    private let center = UNUserNotificationCenter.current()

    init(device: DeviceSession, stationID: String, entry: RemoteEntry) {
        let tool = entry.tool
        let supported = ["codex", "claude", "pi", "opencode", "openai", "devin", "grok", "omp", "antigravity", "agy"]
        self.tool = supported.contains(tool.lowercased()) ? tool : "Docklet"
        self.entry = entry
        station = AlertDestination.stationKey(device: device, stationID: stationID)
        convId = entry.conversation
    }

    func refresh(_ chat: RemoteChat) {
        if convId != chat.conversation {
            clear()
            previous = .idle
            pendingEnd?.cancel()
            convId = chat.conversation
        }
        reconcileRequests(chat)
        let phase = SessionSignal.resolve(connected: chat.canWrite, requests: chat.requests.map { $0.number("kind") },
                                          running: chat.running, failed: chat.taskFailed)
        let count = chat.requests.count
        let request = chat.requests.first?.string("request_id") ?? ""
        let changed = previous != phase || request != requestID
        if phase == .disconnected || (chat.groupManaged && !phase.pending) {
            pendingEnd?.cancel()
            previous = .idle
            requestID = ""
            end(nil)
            clear()
            return
        }
        guard changed || count != lastCount || Date().timeIntervalSince(lastUpdate) > 60 ||
              (activity == nil && phase != .idle && UIApplication.shared.applicationState == .active) else { return }
        let old = previous
        previous = phase
        requestID = request
        lastCount = count
        lastUpdate = Date()
        if changed {
            pendingEnd?.cancel()
            since = Date()
            removeResult()
        }
        if phase == .idle {
            guard old == .working else {
                if old != .idle { end(nil) }
                return
            }
            pendingEnd = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                self?.notify(.finished)
                self?.end(.finished)
            }
            return
        }
        if changed && phase == .failed { notify(phase) }
        if phase == .failed { end(.failed); return }
        guard UserDefaults.standard.object(forKey: "docklet.session.live") as? Bool ?? true,
              ActivityAuthorizationInfo().areActivitiesEnabled else { end(nil); return }
        let value = ActivityContent(state: SessionAttributes.ContentState(phase: phase, pending: count, since: since),
                                    staleDate: Date().addingTimeInterval(300))
        if let activity {
            update?.cancel()
            update = Task { [id = activity.id] in await SessionActivity.update(id, content: value) }
        } else if UIApplication.shared.applicationState == .active {
            activity = try? Activity.request(attributes: SessionAttributes(tool: tool), content: value, pushType: nil)
        }
    }

    // 每项请求独立撤回。设备通知只携带随机标识，点开后必须仍是同一条待办。
    private func reconcileRequests(_ chat: RemoteChat) {
        let requests = chat.canWrite ? chat.requests : []
        let ids = Set(requests.map { $0.string("request_id") })
        let expired = requestKeys.keys.filter { !ids.contains($0) }
        remove(expired.compactMap { requestKeys.removeValue(forKey: $0) })
        for request in requests {
            let id = request.string("request_id")
            guard !id.isEmpty, requestKeys[id] == nil else { continue }
            let token = UUID().uuidString
            requestKeys[id] = token
            notify(request.number("kind") == 1 ? .approval : .question, identifier: token, request: request)
        }
        chat.notificationKeys = requestKeys
    }

    private func notify(_ phase: SessionSignal, identifier: String? = nil, request: Fields? = nil) {
        guard UIApplication.shared.applicationState != .active,
              UserDefaults.standard.bool(forKey: "docklet.session.alerts") else { return }
        let token = identifier ?? UUID().uuidString
        if identifier == nil { resultKey = token }
        let target = AlertDestination(id: token, station: station, entry: entry, conversation: convId, request: request)
        AlertNavigation.shared.save(target)
        let content = UNMutableNotificationContent()
        content.title = tool
        content.body = phase.label
        content.threadIdentifier = key
        if phase.pending { content.sound = .default }
        center.add(UNNotificationRequest(identifier: token, content: content, trigger: nil)) { error in
            if error != nil { Task { @MainActor in AlertNavigation.shared.remove([token]) } }
        }
    }

    private func remove(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        AlertNavigation.shared.remove(identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    private func removeResult() {
        if let resultKey { remove([resultKey]) }
        resultKey = nil
    }

    private func clear() {
        removeResult()
        remove(Array(requestKeys.values))
        requestKeys.removeAll()
    }

    private func end(_ phase: SessionSignal?) {
        update?.cancel()
        guard let activity else { return }
        self.activity = nil
        let content = phase.map {
            ActivityContent(state: SessionAttributes.ContentState(phase: $0, pending: 0, since: since), staleDate: nil)
        }
        Task { [id = activity.id] in await SessionActivity.end(id, content: content, immediate: phase == nil) }
    }
}
