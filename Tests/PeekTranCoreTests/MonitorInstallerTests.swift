import Testing
@testable import PeekTranCore

@Suite struct MonitorInstallerTests {
    /// Records installs and removals so a test can see the monitor was replaced.
    final class Log {
        var live: [Int] = []
        var removed: [Int] = []
        var next = 0
    }

    private func makeInstaller(_ log: Log) -> MonitorInstaller<Int> {
        MonitorInstaller<Int>(
            install: { log.next += 1; log.live.append(log.next); return log.next },
            remove: { token in log.live.removeAll { $0 == token }; log.removed.append(token) }
        )
    }

    @Test func startInstallsOnceAndIsIdempotent() {
        let log = Log()
        let installer = makeInstaller(log)
        installer.start()
        installer.start()
        #expect(installer.isInstalled)
        #expect(log.live == [1])
        #expect(installer.installCount == 1)
    }

    @Test func reinstallReplacesTheRunningMonitor() {
        let log = Log()
        let installer = makeInstaller(log)
        installer.start()
        installer.reinstall()
        // The deaf first monitor is gone and exactly one fresh one is live.
        #expect(log.removed == [1])
        #expect(log.live == [2])
        installer.reinstall()
        #expect(log.live == [3])
    }

    @Test func reinstallDoesNothingWhileStopped() {
        let log = Log()
        let installer = makeInstaller(log)
        installer.reinstall()
        #expect(!installer.isInstalled)
        #expect(log.live.isEmpty)
        installer.start()
        installer.stop()
        installer.reinstall()
        #expect(!installer.isInstalled)
        #expect(log.live.isEmpty)
    }

    @Test func stopRemovesAndLaterStartInstallsAgain() {
        let log = Log()
        let installer = makeInstaller(log)
        installer.start()
        installer.stop()
        installer.stop()
        #expect(log.removed == [1])
        installer.start()
        #expect(log.live == [2])
    }
}

@Suite struct DoubleCopyPreferenceLaunchTests {
    @Test func freshLaunchWithPermissionDefaultsOn() {
        #expect(DoubleCopyPreference.isEnabled(stored: nil, hasPermission: true))
        #expect(!DoubleCopyPreference.isEnabled(stored: nil, hasPermission: false))
        #expect(!DoubleCopyPreference.isEnabled(stored: false, hasPermission: true))
    }
}
