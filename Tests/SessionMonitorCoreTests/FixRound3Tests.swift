import Foundation
import Testing
@testable import SessionMonitorCore

@Suite struct R3GitEnvTests {
    @Test func gitEnvironmentDisablesLazyFetch() {
        #expect(Run.gitEnv["GIT_NO_LAZY_FETCH"] == "1")
    }
}
