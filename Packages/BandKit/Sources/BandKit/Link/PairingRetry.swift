import Foundation

// What comes after a handshake that did not work out. The band keeps the pairing of one phone app: once Huawei Health has
// had it, the key saved here is worth nothing, and the band shows it with an error, with silence or by hanging up.
struct PairingRetry {
    enum Failure: Equatable {
        case rejected       // the band says that it does not know this phone
        case silent         // no answer, or one that makes no sense
        case hungUp
    }

    enum Step: Equatable {
        case again
        case againLater     // less and less often
        case withNewKey     // forget the saved key and pair from the start
        case askThePerson   // only pairing again helps, and nobody has asked for it
        case giveUp
    }

    var hasPaired: Bool
    var hasKey: Bool
    // The person has just asked for the band, and this has not been used yet
    var mayRenewKey: Bool
    // Someone is looking at the app
    var isVisible: Bool

    // `failures` in a row, this one included
    func step(after failure: Failure, during stage: PairingStage, failures: Int) -> Step {
        // At the edge of its range the band hangs up too: once is not enough
        let isKeyInDoubt = failure == .rejected || (stage == .authenticating && (failure == .silent || failures >= 2))
        if hasKey, isKeyInDoubt, mayRenewKey { return .withNewKey }
        if failure == .rejected { return .askThePerson }

        // Before the band has shown anything on its screen, trying again bothers nobody
        let isEarly = stage == .none || stage == .negotiating
        guard hasKey || (isEarly && (hasPaired || failure == .hungUp)) else { return .giveUp }
        guard failures >= 3 else { return .again }
        guard hasPaired else { return .giveUp }
        // With someone looking it ends in a button. Hanging up on a good key is the distance, and gets over it by itself.
        if isVisible, failure == .silent || isKeyInDoubt || !hasKey { return .giveUp }
        return .againLater
    }
}
