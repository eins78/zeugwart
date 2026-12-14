// zeugwart: the launchd agent (is.ars.zeugwart.PKG-004). Subcommands: register | unregister | status |
// version | serve | selftest. `serve` is what the LaunchAgent plist runs.
import ZeugwartCore
import ZeugwartSys
import Darwin
import Dispatch
import Foundation

enum BundleInfo {
    static var identifier: String { Bundle.main.bundleIdentifier ?? "(no bundle)" }
    static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "(no bundle)" }
    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "(no bundle)" }
    static var summary: String { "\(identifier) version=\(version) build=\(build)" }
    static func config() -> BrokerConfig {
        BrokerConfig.fromInfo(bundleIdentifier: Bundle.main.bundleIdentifier,
                              adminClient: Bundle.main.infoDictionary?[BrokerConfig.adminClientInfoKey] as? String,
                              home: NSHomeDirectory(), version: version, build: build)
    }
}

func stderr(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

func usage() -> Never {
    stderr("usage: zeugwart register | unregister | status | version | serve | selftest")
    exit(2)
}

func serve() -> Never {
    let config = BundleInfo.config()
    Log.line("start \(BundleInfo.summary) pid=\(getpid()) ppid=\(getppid()) uid=\(getuid())")
    let broker: Broker
    do { broker = try Broker(config: config) } catch {
        Log.line("cannot start: \(error)")
        exit(1)
    }
    // SIGHUP reloads the client table (is.ars.zeugwart.TABLE-001). The signal source runs its handler on a
    // dispatch queue; the broker's state sits behind a Mutex, so that is safe.
    signal(SIGHUP, SIG_IGN)
    let hup = DispatchSource.makeSignalSource(signal: SIGHUP, queue: .global())
    hup.setEventHandler { broker.reload() }
    hup.resume()
    // SIGTERM (launchd stopping the agent) and SIGINT: unlink the sockets, then exit 0 (is.ars.zeugwart.WIRE-003).
    let stops = [SIGTERM, SIGINT].map { sig in
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
        source.setEventHandler {
            let count = broker.unlinkSockets()
            Log.line("stop on signal \(sig): \(count) sockets unlinked")
            exit(0)
        }
        source.resume()
        return source
    }
    // A released signal source is cancelled while the signal stays ignored, so all three are held
    // for as long as the broker serves. Before 2026-10-20 the two stop sources were loop locals:
    // SIGTERM did nothing and launchd had to kill the agent, leaving its sockets behind.
    withExtendedLifetime([hup] + stops) { () -> Never in
        do { try broker.serve() } catch {
            Log.line("serve failed: \(error)")
            exit(1)
        }
    }
}

/// Sends sys.selftest over the admin client's socket, so the agent itself opens every root. Run right after
/// `register`, the socket may not be there yet; it waits up to 60 s for it.
func selftest() -> Never {
    let config = BundleInfo.config()
    do {
        let client = try BrokerClient.waitingForSocket(config.socketPath(for: config.adminClient), timeoutMs: 90_000,   // two EventKit requests of 25 s each
                                                       waitMs: 60_000, onWait: { stderr("selftest: waiting for the agent's socket (up to 60 s)") })
        let result = try client.call("sys.selftest")
        print(String(decoding: JSONLine.encode(result), as: UTF8.self))
        exit(0)
    } catch {
        stderr("selftest: \(error)")
        exit(1)
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first ?? "serve" {
case "serve":
    serve()
case "selftest":
    selftest()
case "version":
    print(BundleInfo.summary)
case "register", "unregister", "status":
    let command = arguments[0]
    do {
        let result: String
        switch command {
        case "register": result = try AgentService.register()
        case "unregister": result = try AgentService.unregister()
        default: result = try AgentService.status()
        }
        print("\(command): \(result)")
    } catch {
        stderr("\(command): \(error)")
        exit(1)
    }
default:
    usage()
}
