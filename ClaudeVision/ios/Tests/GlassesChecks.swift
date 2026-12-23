#if TEST_WEARABLES
import Foundation

// Exercise the real manager with a simulated device, denied permissions and
// delayed events. The cue expiry test uses the same clock as the app.
@main struct GlassesChecks {
    @MainActor static func main() async throws {
        func tick() async throws { try await Task.sleep(for: .milliseconds(75)) }
        let app = RayBanManager()
        let w = Wearables.shared
        app.startMonitoringRegistration()
        try await tick()
        let baseline = w.checks
        precondition(w.access == .denied)
        app.startDisplayOnly()
        try await tick()
        let first = w.sessions[0]
        precondition(w.checks == baseline && w.requests == 0 && first.camera == nil && first.display != nil)
        let d = first.display!
        precondition(app.displayStatus == "Ready" && app.isRunning == false)
        print("PASS: display-only route with camera denied, no request or camera attachment")
        first.errorPublisher.emit(.dwaOutOfStuRange)
        app.showCue("Eyes")
        app.showCue("Eyes up.")
        try await Task.sleep(for: .milliseconds(1100))
        precondition(d.visible?.cue == "Eyes up." && d.sends == 1)
        app.showCue("Another")
        d.visible!.tap()
        try await tick()
        precondition(d.visible == nil && d.clears == 1)
        app.showCue(nil)
        try await Task.sleep(for: .milliseconds(1050))
        precondition(d.sends == 1)
        print(
            "PASS: nonblocking warning; cue debounce, prior Dismiss still works, invalidated fragment stays hidden"
        )
        app.showCue("Hold the finish.")
        try await Task.sleep(for: .milliseconds(1050))
        precondition(d.visible?.cue == "Hold the finish.")
        for _ in 0..<17 {
            app.showCue("More speech")
            try await Task.sleep(for: .milliseconds(490))
        }
        precondition(d.visible == nil && d.clears == 2 && d.sends == 2)
        print("PASS: visible card expired after eight seconds despite sustained new fragments")
        first.needsManualTeardown = true
        app.setDisplayEnabled(false)
        precondition(d.stops == 1 && first.state == .stopping && app.displayStatus == "Off")
        app.startDisplayOnly()
        try await tick()
        precondition(w.sessions.count == 1)
        first.completeTeardown()
        try await Task.sleep(for: .milliseconds(165))
        precondition(w.sessions.count == 2 && app.displayStatus == "Ready")
        app.stop()
        print("PASS: opt out and immediate re-share waited for previous session")
        try app.start()
        try await tick()
        guard case .error = app.connectionStatus else { fatalError("Expected denied camera") }
        precondition(w.sessions.count == 2 && w.requests == 0)
        print("PASS: denied camera never opened a session")
        w.access = .granted
        w.device.hasDisplay = false
        app.setDisplayEnabled(true)
        var frames = [Int]()
        app.onLiveFrame = { frames.append($0) }
        try app.start()
        try await tick()
        let regular = w.sessions.last!
        precondition(regular.camera != nil && regular.display == nil)
        regular.camera!.stream.frame()
        try await tick()
        precondition(app.connectionStatus.isConnected && frames == [42])
        app.stop()
        regular.camera!.stream.frame()
        try await tick()
        precondition(frames == [42] && app.latestImage == nil)
        print("PASS: regular glasses delivered video without Display, delayed frames dropped after stop")
        w.device.hasDisplay = true
        app.setDisplayEnabled(true)
        try app.start()
        try await tick()
        let both = w.sessions.last!
        precondition(both.camera != nil && both.display != nil)
        both.camera!.stream.frame()
        try await tick()
        precondition(app.displayStatus == "Ready" && app.isRunning)
        app.showCue("Cancel this.")
        app.setDisplayEnabled(false)
        precondition(app.isRunning && both.display!.stops == 1 && both.state == .started)
        try await Task.sleep(for: .milliseconds(1100))
        precondition(both.display!.sends == 0 && app.displayStatus == "Off")
        both.camera!.stream.errorPublisher.emit(.permissionDenied)
        try await tick()
        guard case .error = app.connectionStatus else { fatalError("Permission loss not surfaced") }
        precondition(!app.isRunning && !app.hasCameraPermission)
        print("PASS: combined use, disabling Display left camera running, revocation stopped capture")
    }
}
#endif
