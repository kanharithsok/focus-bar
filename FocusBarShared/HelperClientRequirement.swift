import Foundation

/// Builds the code-signing requirement the helper uses to reject XPC clients
/// that aren't the FocusBar app signed by the same team.
///
/// This fails closed: without a valid team identifier there is no requirement,
/// and the helper refuses every connection. A weaker fallback such as
/// `anchor apple generic` alone would accept any Apple-issued certificate, so
/// another developer's app with a FocusBar bundle identifier could drive the
/// root helper.
enum HelperClientRequirement {
    static func make(teamIdentifier: String? = CodeSigningInfo.teamIdentifier()) -> String? {
        guard let teamIdentifier, isValidTeamIdentifier(teamIdentifier) else {
            return nil
        }

        let identifiers = SystemBlockingConstants.appBundleIdentifiers
            .map { "identifier \"\($0)\"" }
            .joined(separator: " or ")

        return "(\(identifiers)) and anchor apple generic and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
    }

    /// Apple team identifiers are ten uppercase letters or digits. Validating
    /// the shape keeps the value from altering the requirement's syntax.
    static func isValidTeamIdentifier(_ value: String) -> Bool {
        value.count == 10 && value.unicodeScalars.allSatisfy {
            ("A"..."Z").contains($0) || ("0"..."9").contains($0)
        }
    }
}
