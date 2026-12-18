import SwiftUI

@main
@MainActor
struct BarPowerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var store = MeterStore()
    @StateObject private var reminders = ReminderManager()
    @ObservedObject private var bridge = ReminderBridge.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(reminders)
                .environmentObject(bridge)
                .task {
                    Diagnostics.shared.note("app.started")
                    reminders.refresh(store.book)
                }
                .onChange(of: store.book) { _, value in reminders.refresh(value) }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        Diagnostics.shared.note("app.active")
                        reminders.refresh(store.book)
                    } else if phase == .background { Diagnostics.shared.note("app.background") }
                }
                .alert("电力管家", isPresented: Binding(
                    get: { store.errorMessage != nil },
                    set: { if !$0 { store.errorMessage = nil } }
                )) {
                    Button("确定", role: .cancel) { store.errorMessage = nil }
                } message: {
                    Text(store.errorMessage ?? "")
                }
        }
    }
}
