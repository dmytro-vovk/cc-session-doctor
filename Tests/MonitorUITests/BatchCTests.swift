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
