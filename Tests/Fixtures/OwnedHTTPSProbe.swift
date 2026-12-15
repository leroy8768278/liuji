import Darwin
import Foundation

// Executable harness for scripts/test-owned-https.py. All traffic is loopback.
@main
enum OwnedHTTPSProbe {
    static func main() {
        let args = CommandLine.arguments
        let originPort = UInt16(args[1])!
        let engine = ProxyEngine()
        let mobileTest = args.contains("--test-mobile")
        do {
            let route = try OwnedHTTPSRoute(host: args[2], port: originPort,
                                           file: URL(fileURLWithPath: args[3]), password: "fixture")
            engine.updateOwnedHTTPS([route])
        } catch {
            print("CONFIG_ERROR", error.localizedDescription)
            exit(2)
        }
        var options = ProxyTrafficOptions()
        options.breakpointsEnabled = true
        options.useLocalPathBreakpoint = false
        options.breakpointLocations = [BreakpointLocation(url: "https://localhost:\(originPort)/owned-check",
                                                          includeAllPaths: false, phase: .both)!]
        engine.updateTrafficOptions(options)
        engine.start(port: 0, onState: { state in
            switch state {
            case let .running(port) where mobileTest:
                startPairedPhone(engine: engine, macPort: port)
            case let .running(port): print("PORT", port)
            case let .failed(message): fputs(message, stderr); exit(1)
            default: break
            }
            fflush(stdout)
        }, onSession: { session in
            if session.isPausedAtBreakpoint == true, let phase = session.breakpointPhase {
                print("PAUSED", phase.rawValue)
                engine.resolveBreakpoint(sessionID: session.id, proceed: true,
                    edit: CaptureHeader(name: "X-Debug-Phase", value: phase.rawValue))
            }
            if session.finished && !mobileTest {
                print("FINISHED", session.method, session.url, session.statusCode ?? -1,
                      String(decoding: session.responseBody, as: UTF8.self))
            }
            fflush(stdout)
        })
        dispatchMain()
    }

    private static func startPairedPhone(engine: ProxyEngine, macPort: UInt16) {
        do {
            // The test build maps these synthetic, validated addresses onto loopback.
            let wifi = MobileProxyInterface(name: "fixture", address: "192.168.55.10", prefixLength: 24)
            let phone = try MobileProxyConfiguration(interface: wifi, clientAddress: "192.168.55.20")
            let ca = try MobileCertificateAuthority()
            engine.startMobile(phone, port: 0) { state in
                switch state {
                case let .running(port):
                    DispatchQueue.global().async {
                        let authorization = Data("\(phone.username):\(phone.password)".utf8).base64EncodedString()
                        print("MOBILE", macPort, port, authorization, ca.fingerprint)
                        fflush(stdout)
                        while let command = readLine() {
                            switch command {
                            case "download":
                                do {
                                    let grant = try MobileCertificateDownload(configuration: phone, port: port,
                                                                              certificateDER: ca.certificateDER)
                                    engine.updateMobileCertificate(grant)
                                    print("LINKS", grant.iosURL.absoluteString, grant.androidURL.absoluteString)
                                } catch {
                                    print("ERROR", error.localizedDescription)
                                }
                            case "revoke":
                                engine.updateMobileCertificate(nil)
                                print("REVOKED")
                            case "enable", "disable":
                                engine.useMobileAuthority(command == "enable" ? ca : nil)
                                print("UPDATED")
                            default: exit(3)
                            }
                            fflush(stdout)
                        }
                    }
                case let .failed(message):
                    fputs(message, stderr)
                    exit(1)
                default: break
                }
            }
        } catch {
            fputs(error.localizedDescription, stderr)
            exit(1)
        }
    }
}
