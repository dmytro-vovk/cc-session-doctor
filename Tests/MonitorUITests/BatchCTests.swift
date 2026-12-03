import Foundation
import Testing
@testable import MonitorUI
@testable import SessionMonitorCore

@Suite struct FastScanGateTests {
    @Test func truthTable() {
        for fastRunning in [false, true] {
            for fullScanning in [false, true] {
                for cacheReady in [false, true] {
                    let expected = !fastRunning && (!fullScanning || cacheReady)
                    #expect(Store.canRunFast(fastRunning: fastRunning, fullScanning: fullScanning,
                                             cacheReady: cacheReady) == expected)
                }
            }
        }
    }
}

@Suite struct TimerModeTests {
    @MainActor @Test func timerFiresWhileATrackingMenuIsOpen() {
        // AppKit puts .eventTracking into the common modes of the main run loop; a bare test process
        // has not done that yet.
        CFRunLoopAddCommonMode(CFRunLoopGetMain(), CFRunLoopMode(RunLoop.Mode.eventTracking.rawValue as CFString))
        var fired = 0
        let t = Store.makeTimer(interval: 0.05) { fired += 1 }
        defer { t.invalidate() }
        RunLoop.main.run(mode: .eventTracking, before: Date().addingTimeInterval(0.4))
        #expect(fired > 0)
    }
}
