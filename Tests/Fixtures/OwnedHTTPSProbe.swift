import Darwin
import Foundation

// Executable harness for scripts/test-owned-https.py. All traffic is loopback.
@main
enum OwnedHTTPSProbe {
    static func main() {
        let args = CommandLine.arguments
        let originPort = UInt16(args[1])!
        let engine = ProxyEngine()
        let labPort = args.contains("--lab") ? UInt16(args[3]) : nil
        let mobileTest = args.contains("--test-mobile")
        do {
            let route = try labPort != nil ? OwnedHTTPSRoute(host: args[2], port: originPort) :
                OwnedHTTPSRoute(host: args[2], port: originPort,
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
            case .running where labPort != nil:
                startGroup(engine: engine, port: labPort!)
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
            if labPort != nil, session.finished, !session.isTunnel, session.method == "POST" {
                print("BODY", session.phoneDevice?.id ?? "-", session.statusCode ?? -1,
                      String(decoding: session.requestBody, as: UTF8.self),
                      String(decoding: session.responseBody, as: UTF8.self))
            } else if session.finished && !mobileTest && labPort == nil {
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

    private static func startGroup(engine: ProxyEngine, port: UInt16) {
        do {
            let wifi = MobileProxyInterface(name: "fixture", address: "192.168.55.10", prefixLength: 24)
            let devices = ["ios", "android", "harmony"].enumerated().map { index, id in
                CapturePhoneDevice(id: id, name: id, address: "192.168.55.\(20 + index)")
            }
            let access = try MobileLabAccess(interface: wifi, devices: devices)
            let reduced = try MobileLabAccess(interface: wifi, devices: Array(devices.dropFirst()))
            let ca = try MobileCertificateAuthority()
            let portal = try MobileLabPortal(authority: ca)
            engine.startLab(access, port: port, onPeer: { _, _ in }) { state in
                switch state {
                case let .running(actual):
                    precondition(actual == port)
                    engine.updateLabPortal(portal)
                    engine.useMobileAuthority(ca)
                    DispatchQueue.global().async {
                        print("LAB", actual, ca.fingerprint)
                        fflush(stdout)
                        while let command = readLine() {
                            switch command {
                            case "remove": engine.updateLab(reduced)
                            case "disable": engine.useMobileAuthority(nil)
                            case "stop": engine.stopMobile()
                            default: exit(3)
                            }
                            print("UPDATED")
                            fflush(stdout)
                        }
                    }
                case let .failed(message):
                    print("FAILED", message)
                    fflush(stdout)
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
