import SwiftUI
import UIKit

/// iOS can start the app in the background, without a screen, when the Pocket
/// turns up. Bluetooth has to be ready by the time this returns.
final class AppDelegate: NSObject, UIApplicationDelegate {
    let model = AppModel()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        model.processor.resume()
        return true
    }
}

@main
struct PocketLibreApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(delegate.model)
        }
    }
}

struct RootView: View {
    private enum Screen { case library, people, pocket, settings }

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = Screen.library
    @State private var showOnboarding = !UserDefaults.standard.bool(forKey: "onboarded")

    var body: some View {
        TabView(selection: $tab) {
            Tab("Library", systemImage: "waveform", value: Screen.library) { LibraryView() }
            Tab("People", systemImage: "person.2", value: Screen.people) { PeopleView() }
            Tab("Pocket", systemImage: "dot.radiowaves.left.and.right", value: Screen.pocket) { DeviceView() }
            Tab("Settings", systemImage: "gearshape", value: Screen.settings) { SettingsView() }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: model.syncing || model.processor.current != nil) { WorkingBar() }
        .onAppear { if model.library.items.isEmpty { tab = .pocket } }
        .overlay(alignment: .top) {
            if let banner = model.banner {
                BannerView(banner: banner) { model.banner = nil }
                    .padding(.horizontal)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: banner.id) {
                        try? await Task.sleep(for: .seconds(banner.isError ? 8 : 4))
                        if model.banner?.id == banner.id { model.banner = nil }
                    }
            }
        }
        .animation(.spring(duration: 0.3), value: model.banner)
        .sensoryFeedback(.success, trigger: model.processor.finishedCount)
        .sensoryFeedback(trigger: model.banner) { _, banner in
            guard let banner else { return nil }
            return banner.isError ? .warning : nil
        }
        .fullScreenCover(isPresented: $showOnboarding) {
            OnboardingView()
        }
        .onChange(of: scenePhase) { _, phase in
            // Files may have changed in the Files app or on another device.
            if phase == .active { model.library.refresh() }
        }
    }
}

/// What the app is busy with, above the tab bar on every screen.
private struct WorkingBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            if let progress = model.processor.status?.progress {
                ProgressView(value: progress).progressViewStyle(.circular).controlSize(.small)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(model.processor.status?.stage ?? model.syncText ?? "Working…")
                .font(.subheadline)
                .lineLimit(1)
            Spacer(minLength: 0)
            if !model.processor.queue.isEmpty {
                Text("\(model.processor.queue.count) waiting").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
    }
}

struct BannerView: View {
    let banner: AppModel.Banner
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(banner.isError ? .orange : .green)
            Text(banner.text)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.caption.bold())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20))
    }
}
