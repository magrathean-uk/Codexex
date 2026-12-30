import Security
import XCTest
@testable import CodexMeterCore

final class CodexXPCClientIdentityRequirementTests: XCTestCase {
    func testMainAppRequirementMatchesSignedAppIdentity() {
        XCTAssertEqual(
            CodexXPCClientIdentityRequirement.mainAppRequirement,
            #"anchor apple generic and identifier "com.magrathean.CodexexApp" and (certificate leaf[subject.OU] = "NPSQV9WYS5" or entitlement["com.apple.developer.team-identifier"] = "NPSQV9WYS5")"#
        )
    }

    func testMainAppRequirementCanBeParsed() {
        var requirement: SecRequirement?
        XCTAssertEqual(
            SecRequirementCreateWithString(
                CodexXPCClientIdentityRequirement.mainAppRequirement as CFString,
                [],
                &requirement
            ),
            errSecSuccess
        )
    }

    func testDevelopmentBypassRequiresDebugBuildAndExplicitOptIn() {
        let cases: [(name: String, isDebugBuild: Bool, value: String, allowed: Bool)] = [
            ("release build with opt-in", false, "1", false),
            ("debug build with opt-in", true, "1", true),
            ("debug build with another value", true, "true", false)
        ]

        for (name, isDebugBuild, value, allowed) in cases {
            XCTAssertEqual(
                CodexXPCClientIdentityRequirement.allowsDevelopmentBypass(
                    isDebugBuild: isDebugBuild,
                    environment: [CodexXPCClientIdentityRequirement.developmentBypassEnvironmentKey: value]
                ),
                allowed,
                name
            )
        }
    }
}
