import SwiftUI
import ActivityKit
import UserNotifications

@main
struct SidekickApp: App {
    @AppStorage("docklet.appearance") private var appearance = AppAppearance.system
    @State private var account = AccountModel()

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-test-reset-session-lists") {
            for key in SessionIDs.Key.allCases { UserDefaults.standard.removeObject(forKey: key.rawValue) }
        }
        #endif
        UNUserNotificationCenter.current().delegate = AlertDelegate.shared
        let orphaned = Activity<SessionAttributes>.activities.map(\.id)
        Task {
            for id in orphaned { await SessionActivity.end(id, content: nil, immediate: true) }
        }
    }

    var body: some Scene {
        WindowGroup(id: "workstations") {
            Group {
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-test-remote-chat") {
                    RemoteFixtureView()
                } else {
                    AccountView(account: account)
                }
                #else
                AccountView(account: account)
                #endif
            }
            .modifier(WindowPreviews(account: account))
            .tint(SidekickStyle.accent)
            .preferredColorScheme(appearance.scheme)
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                Task { await D3Engine.shared.unload() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                Task { await D3Engine.shared.unload() }
            }
        }
    }
}
