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

@Suite struct DoubleCopyTrackerTests {
    private func press(_ tracker: inout DoubleCopyTracker, at time: Double, app: Int32? = 100) -> Bool {
        tracker.handle(isCopy: true, frontmostProcess: app, time: time)
    }

    /// `#expect` cannot hold a mutating call, so evaluate first.
    private func presses(_ times: [Double], app: Int32? = 100) -> [Bool] {
        var tracker = DoubleCopyTracker()
        return times.map { press(&tracker, at: $0, app: app) }
    }

    @Test func twoQuickCopiesInTheSameAppAreADouble() {
        #expect(presses([10.0, 10.2]) == [false, true])
    }

    @Test func slowCopiesAreNot() {
        #expect(presses([10.0, 11.0]) == [false, false])
    }

    @Test func switchingAppBetweenCopiesBreaksTheSequence() {
        var tracker = DoubleCopyTracker()
        let results = [
            press(&tracker, at: 10.0, app: 100),
            press(&tracker, at: 10.2, app: 200),
            press(&tracker, at: 10.4, app: 200),
        ]
        #expect(results == [false, false, true])
    }

    @Test func anotherKeyBetweenCopiesBreaksTheSequence() {
        var tracker = DoubleCopyTracker()
        let first = press(&tracker, at: 10.0)
        let other = tracker.handle(isCopy: false, frontmostProcess: 100, time: 10.1)
        let second = press(&tracker, at: 10.2)
        #expect([first, other, second] == [false, false, false])
    }

    @Test func aDoubleConsumesBothPresses() {
        #expect(presses([10.0, 10.2, 10.4]) == [false, true, false])
    }

    @Test func pressesQueuedWhileTheMainThreadWasBusyStillCountByTheirOwnTimestamps() {
        // The tap hears keys on its own thread with their event times, so a
        // late delivery cannot turn a double into two singles.
        #expect(presses([500.00, 500.15]) == [false, true])
    }
}

@Suite struct CopyKeyTests {
    @Test func latinLayoutsDecideByCharacter() {
        #expect(CopyKey.matches(characters: "c", keyCode: 8))
        #expect(CopyKey.matches(characters: "C", keyCode: 8))
        // Dvorak: the C key position types "j"; the physical key is not a copy.
        #expect(!CopyKey.matches(characters: "j", keyCode: 8))
        #expect(CopyKey.matches(characters: "c", keyCode: 34))
    }

    @Test func nonLatinLayoutsFallBackToThePhysicalKey() {
        #expect(CopyKey.matches(characters: "с", keyCode: 8))   // Cyrillic es on the C key
        #expect(!CopyKey.matches(characters: "с", keyCode: 9))
    }

    @Test func emptyOrOtherCharactersNeverMatch() {
        #expect(!CopyKey.matches(characters: "", keyCode: 8))
        #expect(!CopyKey.matches(characters: "v", keyCode: 9))
    }
}
