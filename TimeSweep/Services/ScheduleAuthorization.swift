import Foundation
import Security

final class ScheduleAuthorization {
    private let reference: AuthorizationRef

    init() throws {
        var authorization: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [], &authorization) == errAuthorizationSuccess,
              let authorization else {
            throw ScheduleError.message("Could not request administrator authorization.")
        }
        reference = authorization
    }

    deinit {
        AuthorizationFree(reference, [])
    }

    func externalForm() throws -> String {
        guard Self.check(reference, flags: [.interactionAllowed, .extendRights, .preAuthorize]) else {
            throw ScheduleError.message("Administrator authorization was cancelled or denied.")
        }
        var external = AuthorizationExternalForm()
        guard AuthorizationMakeExternalForm(reference, &external) == errAuthorizationSuccess else {
            throw ScheduleError.message("Could not authorize the helper request.")
        }
        return withUnsafeBytes(of: &external) { Data($0).base64EncodedString() }
    }

    static func validate(_ token: String) -> Bool {
        guard let data = Data(base64Encoded: token), data.count == MemoryLayout<AuthorizationExternalForm>.size else {
            return false
        }
        var external = AuthorizationExternalForm()
        _ = withUnsafeMutableBytes(of: &external) { data.copyBytes(to: $0) }
        var reference: AuthorizationRef?
        guard AuthorizationCreateFromExternalForm(&external, &reference) == errAuthorizationSuccess,
              let reference else { return false }
        defer { AuthorizationFree(reference, []) }
        return check(reference, flags: [.extendRights])
    }

    private static func check(_ reference: AuthorizationRef, flags: AuthorizationFlags) -> Bool {
        "system.privilege.admin".withCString { name in
            var item = AuthorizationItem(name: name, valueLength: 0, value: nil, flags: 0)
            return withUnsafeMutablePointer(to: &item) { pointer in
                var rights = AuthorizationRights(count: 1, items: pointer)
                return AuthorizationCopyRights(reference, &rights, nil, flags, nil) == errAuthorizationSuccess
            }
        }
    }
}
