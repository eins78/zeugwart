// SMAppService wrapper (is.ars.zeugwart.PKG-004). The plist name is derived from the bundle identifier so the
// ad-hoc counter-case bundle (<bundle id>-adhoc) registers its own agent.
import Foundation
import ServiceManagement

public enum AgentService {
    public struct Error: Swift.Error, CustomStringConvertible {
        public let description: String
    }

    public static func bundleIdentifier() throws(Error) -> String {
        guard let id = Bundle.main.bundleIdentifier else {
            throw Error(description: "not running from an app bundle (no CFBundleIdentifier); run Contents/MacOS/zeugwart inside Zeugwart.app")
        }
        return id
    }

    private static func service() throws(Error) -> SMAppService {
        let id = try bundleIdentifier()
        return SMAppService.agent(plistName: "\(id).plist")
    }

    public static func register() throws(Error) -> String {
        let s = try service()
        do {
            try s.register()
        } catch {
            throw Error(description: "register failed: \(error)")
        }
        return describe(s.status)
    }

    public static func unregister() throws(Error) -> String {
        let s = try service()
        do {
            try s.unregister()
        } catch {
            throw Error(description: "unregister failed: \(error)")
        }
        // The state after a successful unregister is `notRegistered`, which alone reads as "there was nothing to
        // unregister" (build 19 and 21 installs); the answer says what was done.
        return "unregistered (status now \(describe(s.status)))"
    }

    public static func status() throws(Error) -> String {
        describe(try service().status)
    }

    private static func describe(_ status: SMAppService.Status) -> String {
        switch status {
        case .notRegistered: "notRegistered"
        case .enabled: "enabled"
        case .requiresApproval: "requiresApproval (System Settings > General > Login Items & Extensions)"
        case .notFound: "notFound (never registered yet, or the plist is missing from Contents/Library/LaunchAgents)"
        @unknown default: "unknown(\(status.rawValue))"
        }
    }
}
