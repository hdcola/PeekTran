import Testing
@testable import PeekTranCore

@Suite("DoubleCopyPreference")
struct DoubleCopyPreferenceTests {
    @Test("never chosen and permission granted: on")
    func untouchedGranted() {
        #expect(DoubleCopyPreference.isEnabled(stored: nil, hasPermission: true))
    }

    @Test("never chosen and no permission: off")
    func untouchedNotGranted() {
        #expect(!DoubleCopyPreference.isEnabled(stored: nil, hasPermission: false))
    }

    @Test("an explicit choice wins over the permission")
    func explicitChoice() {
        #expect(!DoubleCopyPreference.isEnabled(stored: false, hasPermission: true))
        #expect(DoubleCopyPreference.isEnabled(stored: true, hasPermission: false))
    }

    @Test("a late grant switches an untouched preference on")
    func lateGrant() {
        #expect(DoubleCopyPreference.shouldEnable(stored: nil, permissionGranted: true))
    }

    @Test("a late grant never overrides a stored choice, and revoking never enables")
    func lateGrantRespectsChoice() {
        #expect(!DoubleCopyPreference.shouldEnable(stored: false, permissionGranted: true))
        #expect(!DoubleCopyPreference.shouldEnable(stored: true, permissionGranted: true))
        #expect(!DoubleCopyPreference.shouldEnable(stored: nil, permissionGranted: false))
    }
}
