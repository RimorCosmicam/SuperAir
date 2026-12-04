import SwiftUI
import AirRemote

@main
struct SuperAirRemoteApp: App {
    @StateObject private var remote = Remote()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(remote)
                .preferredColorScheme(.dark)
                .statusBarHidden(false)
        }
        .onChange(of: phase) { _, now in
            switch now {
            case .active: remote.resume()
            case .background: remote.suspend()
            default: break
            }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var remote: Remote

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if remote.pairing == nil || remote.status == .refused {
                PairView()
            } else {
                PadView()
            }
        }
        // The pad is held for long stretches with no screen change: it must not dim and lock.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
    }
}
