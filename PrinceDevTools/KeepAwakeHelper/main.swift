import Foundation
import KeepAwake
import Security

// A dispatch source installs no handler, so without this SIGTERM's default action kills the
// process before the source's handler runs.
signal(SIGTERM, SIG_IGN)

/// The team identifier from this process's own valid code signature, or `nil` when unsigned,
/// invalid or signed without a team.
func signingTeam() -> String? {
    var code: SecCode?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
          SecCodeCheckValidity(code, [], nil) == errSecSuccess
    else { return nil }
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
    var information: CFDictionary?
    guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
          let information = information as? [String: Any]
    else { return nil }
    return information[kSecCodeInfoTeamIdentifier as String] as? String
}

let service = HelperService()

// Explicit non-main serial queue + @Sendable handler prevents Swift 6 main-actor isolation traps
// when launchd sends SIGTERM (e.g. Login Items revocation, launchctl kill, or shutdown).
let signalQueue = DispatchQueue(label: "com.princelundgren.princedevtools.keepawake.helper.signal")
let terminationSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: signalQueue)
terminationSource.setEventHandler { @Sendable in service.terminate() }
terminationSource.activate()

guard let bootSession = BootSession.current() else {
    helperLog.fault("Couldn't read kern.bootsessionuuid; not accepting connections")
    exit(EXIT_FAILURE)
}
service.runBootCheck(bootFile: .standard, current: bootSession)

guard let team = signingTeam() else {
    helperLog.fault("No team in the helper's signature; not accepting connections")
    exit(EXIT_FAILURE)
}

#if DEBUG
let requiresDeveloperID = false
#else
let requiresDeveloperID = true
#endif
let listener = NSXPCListener(machServiceName: keepAwakeHelperMachService)
listener.setConnectionCodeSigningRequirement(ListenerRequirement.string(team: team, developerID: requiresDeveloperID))
let listenerDelegate = HelperListenerDelegate(service: service)
listener.delegate = listenerDelegate
listener.resume()

dispatchMain()
