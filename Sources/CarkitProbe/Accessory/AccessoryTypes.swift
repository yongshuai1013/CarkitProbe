// Portions derived from ios151/wloc-ios-source and Reukix/Reloc (AGPL-3.0).
// See the acknowledgements in README.md and NOTICE.md.
import Foundation

public enum PairingKind: String, Equatable, Sendable {
    case remotePairing = "Remote Pairing"
    case lockdown = "Lockdown"
}

public enum SavedPairing: @unchecked Sendable {
    case remotePairing(data: Data, identifier: String)
    case lockdown(record: RLPairingRecord)

    public var kind: PairingKind {
        switch self {
        case .remotePairing: return .remotePairing
        case .lockdown: return .lockdown
        }
    }
}
