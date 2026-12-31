import Foundation

enum HuaweiSessionError: Error, CustomStringConvertible {
    case timeout(String)
    case disconnected
    case notPaired
    case unsupported(String)
    case forbidden
    // The legacy pairing cannot go on without the watch's Bluetooth address, or did not work with the one there is
    case needsMAC(isWrong: Bool)

    var description: String {
        switch self {
        case .timeout(let label): return "\(label): la pulsera no respondió"
        case .disconnected: return "Se perdió la conexión"
        case .notPaired: return "La pulsera no está emparejada"
        case .unsupported(let s): return "No compatible: \(s)"
        case .forbidden: return "Comando bloqueado"
        case .needsMAC(let isWrong): return isWrong ? "La pulsera no aceptó la clave con esta dirección MAC" : "Falta la dirección MAC de la pulsera"
        }
    }
}

// This phone's permanent identity towards the band and the saved pairing keys
struct BandIdentityStore {
    var credentials: CredentialStore = .shared

    // Same as Gadgetbridge's "androidID": 16 random bytes as upper-case hex. Kept with the pairing keys, which outlive
    // deleting the app and are worth nothing with another identity.
    var deviceId: [UInt8] {
        if let id = credentials.string("deviceId") { return Array(id.utf8) }
        let id = HCrypto.random(16).hexCompact
        credentials.set(id, for: "deviceId")
        return Array(id.utf8)
    }

    func authToken(for band: String) -> [UInt8]? {
        credentials.string(CredentialStore.authTokenKey(band)).flatMap { [UInt8](hex: $0) }
    }

    func setAuthToken(_ token: [UInt8]?, for band: String) {
        credentials.set(token?.hexCompact, for: CredentialStore.authTokenKey(band))
    }

    // The bond and the address only ever live in the Keychain: when it refuses the write there is no pairing

    func bond(for band: String) -> Bond? {
        credentials.secure.read(CredentialStore.bondKey(band)).flatMap { try? JSONDecoder().decode(Bond.self, from: Data($0.utf8)) }
    }

    func setBond(_ bond: Bond, for band: String) -> Bool {
        guard let data = try? JSONEncoder().encode(bond) else { return false }
        return credentials.secure.write(String(decoding: data, as: UTF8.self), for: CredentialStore.bondKey(band))
    }

    func mac(for band: String) -> MACAddress? { credentials.secure.read(CredentialStore.macKey(band)).flatMap { MACAddress($0) } }

    @discardableResult
    func setMAC(_ mac: MACAddress, for band: String) -> Bool { credentials.secure.write(mac.text, for: CredentialStore.macKey(band)) }

    func hasPairing(for band: String) -> Bool { authToken(for: band) != nil || bond(for: band)?.isProven == true }

    // The address stays: a new key needs it again
    func forgetPairing(for band: String) {
        setAuthToken(nil, for: band)
        credentials.secure.delete(CredentialStore.bondKey(band))
    }

    func forgetMAC(for band: String) { credentials.secure.delete(CredentialStore.macKey(band)) }
}

// Packets that arrive on their own schedule: whoever expects one takes it with next(), in order of arrival
@MainActor
final class Mailbox<Element> {
    private var items: [Element] = []
    private var waiting: (id: UUID, matches: (Element) -> Bool, continuation: CheckedContinuation<Element?, Error>)?
    // It failed while the reader was busy with the last one: told at the next
    private var failure: Error?
    private let timeScale: Double

    init(timeScale: Double = 1) { self.timeScale = timeScale }

    func push(_ element: Element) {
        if let waiting, waiting.matches(element) {
            self.waiting = nil
            waiting.continuation.resume(returning: element)
        } else {
            items.append(element)
        }
    }

    // nil after `timeout` seconds without a match
    func next(timeout: Double, where matches: @escaping (Element) -> Bool = { _ in true }) async throws -> Element? {
        if let failure {
            self.failure = nil
            throw failure
        }
        if let i = items.firstIndex(where: matches) { return items.remove(at: i) }
        precondition(waiting == nil, "one reader at a time")
        return try await withCheckedThrowingContinuation { continuation in
            let id = UUID()
            waiting = (id, matches, continuation)
            Task { [weak self, timeScale] in
                try? await Task.sleep(for: .seconds(timeout * timeScale))
                guard let self, let waiting = self.waiting, waiting.id == id else { return }
                self.waiting = nil
                waiting.continuation.resume(returning: nil)
            }
        }
    }

    // Ends the current wait with `error`, or the next one, and forgets what is queued
    func fail(_ error: Error) {
        items.removeAll()
        guard let waiting else {
            failure = error
            return
        }
        self.waiting = nil
        waiting.continuation.resume(throwing: error)
    }

    func clear() {
        items.removeAll()
        failure = nil
    }
}

// Request/response exchange with the band, pairing and encryption.
// From HuaSideload (AGPL-3.0, fe26eb1), changed for the Band 10: every message goes out in slices, encrypted file blocks
// are decrypted, and no value ever reaches the log. HiChain is here; for older watches, HiChainLite and LegacyPairing.
@MainActor
final class HuaweiSession {
    private struct Waiter {
        let id: UUID
        let serviceId: UInt8
        let commandId: UInt8
        let matches: (HuaweiPacket) -> Bool
        let continuation: CheckedContinuation<HuaweiPacket, Error>
    }

    // AccountRelated.SendCountryCodeToDevice: never sent to a Band 10, even when a capability bit announces it
    static let forbidden: Set<[UInt8]> = [[0x1A, 0x0A]]

    private(set) var link: LinkInfo?
    private(set) var isPaired = false
    private var sessionKey: [UInt8]?
    // HiChain Lite and legacy: the last number used in an IV
    private var ivCount: UInt32?
    // Paired in one of those two ways, which know nothing of Huawei accounts
    var isBonded: Bool { ivCount != nil }
    private var waiters: [Waiter] = []

    // When a packet last went out or came in; the keepalive only speaks when the link has been quiet
    private(set) var lastActivity = Date.distantPast

    // Identity details the band just told us, before anything about them is logged: the log masks them from then on
    var onSecret: ((String) -> Void)?
    var onPairingStage: ((PairingStage) -> Void)?
    // Files the band offers by itself (0x2C/0x07) while nobody is waiting for one, e.g. a night that just ended
    var onFileOffered: ((FileDownload.Offer) -> Void)?
    // The band looks for the phone, or no longer does
    var onFindPhone: ((Bool) -> Void)?
    var onWeatherWanted: (() -> Void)?
    // Changed on its screen or from here
    var onAlarmsChanged: (() -> Void)?

    let fileOffers: Mailbox<FileDownload.Offer>
    let fileBlocks: Mailbox<FileDownload.Block>
    // The file being downloaded. Blocks and offers of anything else are not kept.
    var activeFile: (name: String, id: UInt8?)?

    // The file being sent (FileUpload), and what the band says about it
    var transfer: FileUpload.Transfer?
    let uploadEvents: Mailbox<UploadEvent>
    // The last watch face it said to have stored
    var lastStoredFace: WatchFaces.Stored?
    // The one that went from here and was not yet put on the screen
    var sentFace: String?

    // Live heart rate (HeartRateStream)
    var onHeartRate: ((HeartRateStream.Sample) -> Void)?
    // The band goes on measuring whatever it is told
    var onHeartRateStuck: (() -> Void)?
    var heartRateClosing: HeartRateStream.Closing?

    // Seen in what the watch advertises; one that is saved goes first
    var advertisedMAC: MACAddress?
    // The key is on its way to the watch, wrapped with an address that has not worked yet
    var isTryingMAC = false

    private var sentConnectStatus = false
    private var notedOnce: Set<String> = []

    let identity: BandIdentityStore
    private let writeFrame: ([UInt8]) -> Void
    private let maxWriteLength: () -> Int
    private let logSink: (LogKind, String) -> Void
    // Multiplies every wait for the band. Only the unit tests change it.
    let timeScale: Double

    init(identity: BandIdentityStore = BandIdentityStore(), writeFrame: @escaping ([UInt8]) -> Void,
         maxWriteLength: @escaping () -> Int, log: @escaping (LogKind, String) -> Void, timeScale: Double = 1) {
        self.timeScale = timeScale
        fileOffers = Mailbox(timeScale: timeScale)
        fileBlocks = Mailbox(timeScale: timeScale)
        uploadEvents = Mailbox(timeScale: timeScale)
        self.identity = identity
        self.writeFrame = writeFrame
        self.maxWriteLength = maxWriteLength
        self.logSink = log
    }

    func log(_ kind: LogKind, _ text: String) { logSink(kind, text) }

    func reset() {
        link = nil
        isPaired = false
        sessionKey = nil
        ivCount = nil
        advertisedMAC = nil
        isTryingMAC = false
        sentConnectStatus = false
        notedOnce = []
        activeFile = nil
        heartRateClosing = nil
        lastActivity = .distantPast
        fileOffers.fail(HuaweiSessionError.disconnected)
        fileBlocks.fail(HuaweiSessionError.disconnected)
        uploadEvents.fail(HuaweiSessionError.disconnected)
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.continuation.resume(throwing: HuaweiSessionError.disconnected) }
    }

    func hasPairing(for band: String) -> Bool { identity.hasPairing(for: band) }

    func forgetPairing(for band: String) {
        identity.forgetPairing(for: band)
        isPaired = false
        sessionKey = nil
        ivCount = nil
    }

#if DEBUG
    // Unit tests start from a paired session instead of a whole pairing
    func startPaired(link: LinkInfo, key: [UInt8]) {
        self.link = link
        sessionKey = key
        isPaired = true
    }
#endif

    // MARK: - Incoming packets

    func receive(_ incoming: HuaweiPacket) {
        lastActivity = Date()
        var packet = incoming
        if incoming.isEncrypted {
            guard let plain = decrypt(incoming) else {
                log(.error, name(incoming.serviceId, incoming.commandId) + ": no se pudo descifrar")
                return
            }
            packet = HuaweiPacket(serviceId: incoming.serviceId, commandId: incoming.commandId, body: plain)
        }
        logPacket(packet, encrypted: incoming.isEncrypted)

        if let i = waiters.firstIndex(where: { $0.serviceId == packet.serviceId && $0.commandId == packet.commandId && $0.matches(packet) }) {
            waiters.remove(at: i).continuation.resume(returning: packet)
        } else if isPaired {
            handleUnsolicited(packet)
        }
    }

    private func decrypt(_ packet: HuaweiPacket) -> [UInt8]? {
        guard let envelope = packet.envelope, let key = sessionKey, let link,
              let iv = envelope.value(0x7D), let cipher = envelope.value(0x7E) else { return nil }
        return link.usesGCM ? try? HCrypto.gcmOpen(cipher, key: key, nonce: iv) : try? HCrypto.cbcDecrypt(cipher, key: key, iv: iv)
    }

    // Requests and data the band sends by itself (AsynchronousResponse in Gadgetbridge)
    private func handleUnsolicited(_ packet: HuaweiPacket) {
        switch (packet.serviceId, packet.commandId) {
        case (FileDownload.serviceId, FileDownload.Command.block):
            guard let block = FileDownload.Block(packet.body), activeFile?.id == block.fileId else { return }
            fileBlocks.push(block)
        case (FileDownload.serviceId, FileDownload.Command.requestBlock):
            // Only an error is answered to a block request; without this the download would wait for blocks in vain
            guard let code = packet.resultCode, code != HuaweiPacket.resultSuccess else { return }
            fileBlocks.fail(HuaweiAuthError.watchError(String(format: "0x%X", code)))
        case (FileDownload.serviceId, FileDownload.Command.offer):
            guard let offer = packet.tlv.flatMap(FileDownload.Offer.init) else { return }
            if let activeFile, activeFile.id == nil, activeFile.name == offer.file.name {
                fileOffers.push(offer)
            } else {
                onFileOffered?(offer)
            }
        case (FileUpload.serviceId, _):
            if let tlv = packet.tlv { handleUpload(packet.commandId, tlv) }
        case (WatchFaces.serviceId, WatchFaces.Command.stored):
            guard let stored = packet.tlv.flatMap(WatchFaces.Stored.init) else { return }
            lastStoredFace = stored
            send(WatchFaces.serviceId, WatchFaces.Command.stored, stored.reply)
            // Even when it took so long that nobody waits for it any more
            guard stored.wantsUse, stored.id == sentFace else { return }
            sentFace = nil
            send(WatchFaces.serviceId, WatchFaces.Command.operation, WatchFaces.operation(.use, stored.id, stored.version))
        case (HeartRateStream.serviceId, HeartRateStream.dataCommand):
            handleHeartRate(packet)
        case (0x01, PhoneInfo.commandId):
            guard let tags = packet.tlv.flatMap(PhoneInfo.requestedTags) else { return }
            send(0x01, PhoneInfo.commandId, PhoneInfo.answer(tags))
        case (0x01, PermissionCheck.commandId):
            guard let reply = packet.tlv.flatMap(PermissionCheck.reply) else { return }
            send(0x01, PermissionCheck.commandId, reply)
        case (FindPhone.serviceId, FindPhone.callCommand):
            if let tlv = packet.tlv { onFindPhone?(FindPhone.isCalling(tlv)) }
        case (BandWeather.serviceId, BandWeather.Command.request):
            // With a code it is about what the phone said
            guard packet.resultCode == nil else { return }
            send(BandWeather.serviceId, BandWeather.Command.request, BandWeather.heard)
            onWeatherWanted?()
        case (0x08, 0x08):
            // It asks for the holidays, for alarms that skip them: when it connects and after every change of its alarms
            onAlarmsChanged?()
        case (DataSync.serviceId, _):
            heard(packet)
        default:
            break
        }
    }

    // It may repeat itself every few seconds
    private func heard(_ packet: HuaweiPacket) {
        if let parties = packet.tlv.flatMap(DataSync.parties) { noteOnce(name(packet.serviceId, packet.commandId) + ": " + parties) }
    }

    // Once per connection
    func noteOnce(_ text: String) {
        if notedOnce.insert(text).inserted { log(.info, text) }
    }

    private func name(_ service: UInt8, _ command: UInt8) -> String { String(format: "%02X/%02X", service, command) }

    // Service, command, tags and lengths. Never a value.
    private func logPacket(_ packet: HuaweiPacket, encrypted: Bool) {
        // One line per file block or heartbeat would push everything else out of the log
        if packet.serviceId == FileDownload.serviceId, packet.commandId == FileDownload.Command.block { return }
        if packet.serviceId == HeartRateStream.serviceId, packet.commandId == HeartRateStream.dataCommand { return }
        if packet.serviceId == HealthData.serviceId, packet.commandId == HealthData.samplesCommand { return }
        if packet.serviceId == FileUpload.serviceId, packet.commandId == FileUpload.Command.wanted { return }
        var line = "← " + name(packet.serviceId, packet.commandId) + (encrypted ? " " : " (sin cifrar) ")
        line += packet.tlv?.description ?? "\(packet.body.count) B"
        if let code = packet.resultCode { line += String(format: " → 0x%X", code) }
        log(.received, line)
    }

    // MARK: - Sending

    // Fire and forget (acknowledgements and commands the band does not answer)
    func send(_ serviceId: UInt8, _ commandId: UInt8, _ tlv: HuaweiTLV, encrypted: Bool = true) {
        do {
            let frames = try frames(serviceId, commandId, tlv.serialize(), encrypted: encrypted)
            log(.sent, "→ " + name(serviceId, commandId) + " " + tlv.description)
            transmit(frames)
        } catch {
            log(.error, name(serviceId, commandId) + ": \(error)")
        }
    }

    // A body that is not TLV, one of many: not worth a line in the log
    func send(_ serviceId: UInt8, _ commandId: UInt8, _ body: [UInt8], encrypted: Bool) {
        do {
            transmit(try frames(serviceId, commandId, body, encrypted: encrypted))
        } catch {
            log(.error, name(serviceId, commandId) + ": \(error)")
        }
    }

    // Sends and waits for the answer: the first packet of the same service and command that `matching` accepts
    func request(_ serviceId: UInt8, _ commandId: UInt8, _ tlv: HuaweiTLV, label: String, encrypted: Bool = true,
                 timeout: Double = 10, quiet: Bool = false,
                 matching: @escaping (HuaweiPacket) -> Bool = { _ in true }) async throws -> HuaweiPacket {
        // What is left of a command whose connection went must not speak on the next one
        guard !Task.isCancelled else { throw HuaweiSessionError.disconnected }
        let frames = try frames(serviceId, commandId, tlv.serialize(), encrypted: encrypted)
        if !quiet {
            log(.sent, "→ " + name(serviceId, commandId) + " \(label): " + tlv.description + (frames.count > 1 ? " en \(frames.count) partes" : ""))
        }
        return try await withCheckedThrowingContinuation { continuation in
            let id = UUID()
            waiters.append(Waiter(id: id, serviceId: serviceId, commandId: commandId, matches: matching, continuation: continuation))
            transmit(frames)
            Task { [weak self, timeScale] in
                try? await Task.sleep(for: .seconds(timeout * timeScale))
                guard let self, let i = self.waiters.firstIndex(where: { $0.id == id }) else { return }
                self.waiters.remove(at: i).continuation.resume(throwing: HuaweiSessionError.timeout(label))
            }
        }
    }

    // Like request(), but a result code other than success is an error
    @discardableResult
    func command(_ serviceId: UInt8, _ commandId: UInt8, _ tlv: HuaweiTLV, label: String, timeout: Double = 10) async throws -> HuaweiTLV {
        let response = try await request(serviceId, commandId, tlv, label: label, timeout: timeout)
        if let code = response.resultCode, code != HuaweiPacket.resultSuccess {
            throw HuaweiAuthError.watchError(String(format: "%@ (0x%X)", label, code))
        }
        return response.tlv ?? HuaweiTLV()
    }

    private func transmit(_ frames: [[UInt8]]) {
        lastActivity = Date()
        frames.forEach(writeFrame)
    }

    // The only way out. Always in slices of what the band negotiated (244 bytes on a Band 10): iOS reports a larger
    // limit for writes with response, and a longer frame fails with "The attribute is not long".
    private func frames(_ serviceId: UInt8, _ commandId: UInt8, _ body: [UInt8], encrypted: Bool) throws -> [[UInt8]] {
        guard !Self.forbidden.contains([serviceId, commandId]) else { throw HuaweiSessionError.forbidden }
        return HuaweiPacket.serializeSliced(serviceId: serviceId, commandId: commandId, body: encrypted ? try encrypt(body) : body, sliceSize: sliceSize)
    }

    private var sliceSize: Int { max(32, min(link?.sliceSize ?? 0xF4, maxWriteLength())) }

    // HuaweiTLV.encryptRaw: encrypts raw bytes and wraps them in a 7C/7D/7E TLV
    private func encrypt(_ bytes: [UInt8]) throws -> [UInt8] {
        guard let key = sessionKey, let link else { throw HuaweiSessionError.notPaired }
        let iv = nextIV()
        let cipher = link.usesGCM
            ? try HCrypto.gcmSeal(bytes, key: key, nonce: iv)
            : try HCrypto.cbcEncrypt(bytes, key: key, iv: iv)
        return HuaweiTLV().with(0x7C, [0x01]).with(0x7D, iv).with(0x7E, cipher).serialize()
    }

    // ParamsProvider.getIv
    private func nextIV() -> [UInt8] {
        guard var count = ivCount else { return HCrypto.random(16) }
        defer { ivCount = count }
        return Bonding.nextIV(after: &count)
    }

    // MARK: - Pairing

    // HuaweiSupportProvider: LinkParams -> SecurityNegotiation -> (PinCode + HiChain op 1) -> HiChain op 2.
    // The oldest watches leave this way after LinkParams, others after SecurityNegotiation (initializeDeviceDealHiChain).
    func pair(band: String) async throws {
        isPaired = false
        sessionKey = nil
        ivCount = nil
        onPairingStage?(.negotiating)

        let linkResponse = try await request(LinkParams.serviceId, LinkParams.commandId, LinkParams.request, label: "Enlace", encrypted: false)
        guard let linkTLV = linkResponse.tlv else { throw HuaweiAuthError.unexpected("enlace") }
        let link = LinkInfo(linkTLV)
        self.link = link
        log(.info, "Protocolo \(link.protocolVersion), trozos de \(link.sliceSize) B, autenticación \(link.authVersion), tipo \(link.deviceSupportType), \(link.usesGCM ? "GCM" : "CBC")")
        switch link.deviceSupportType {
        case 0: return try await pairLegacy(band: band, link: link)
        case 1...4: break
        default: throw HuaweiSessionError.unsupported("pulsera de tipo \(link.deviceSupportType)")
        }

        let deviceId = identity.deviceId
        onSecret?(String(decoding: deviceId, as: UTF8.self))
        let negotiation = try await request(0x01, SecurityNegotiation.commandId,
                                            SecurityNegotiation.request(authMode: link.deviceSupportType == 4 ? 0x04 : 0x02,
                                                                        deviceId: deviceId, phoneModel: PhoneInfo.phoneModel,
                                                                        encryptMethod: link.encryptMethod),
                                            label: "Seguridad", encrypted: false)
        guard let negotiationTLV = negotiation.tlv else { throw HuaweiAuthError.unexpected("seguridad") }
        // The band's UDID and Bluetooth MAC: not used, only kept out of the log
        for tag in [UInt8(0x05), 0x09] { negotiationTLV.text(tag).map { onSecret?($0) } }
        let authType = SecurityNegotiation.authType(negotiationTLV)
        if HiChainLite.supports(link, authType: authType) { return try await pairLite(band: band, link: link) }
        guard SecurityNegotiation.isHiChain(authType) else {
            throw HuaweiSessionError.unsupported(String(format: "emparejamiento de tipo 0x%X", authType))
        }

        let saved = identity.authToken(for: band)
        var authToken = saved ?? []
        if saved == nil {
            let pinResponse = try await request(0x01, PinCode.commandId, HuaweiTLV().with(0x01), label: "PIN", encrypted: false)
            guard let pinTLV = pinResponse.tlv else { throw HuaweiAuthError.unexpected("PIN") }
            let pin = try PinCode.decrypt(pinTLV, link: link)
            onPairingStage?(.confirmOnBand)
            authToken = try await hiChain(operation: 1, key: HCrypto.sha256(Array(pin.hexCompact.utf8)), deviceId: deviceId)
        }
        onPairingStage?(.authenticating)
        sessionKey = try await hiChain(operation: 2, key: authToken, deviceId: deviceId)
        // Saved only now: a key from a handshake that did not finish would make every reconnect fail
        if saved == nil { identity.setAuthToken(authToken, for: band) }
        isPaired = true
        log(.success, "Conexión cifrada")
    }

    // The end of HiChain Lite and legacy: hands the key over, unless the watch has it, and opens the channel with it.
    // The answer to the key proves little, so the pairing only counts once an encrypted question has been answered.
    func openChannel(_ bond: Bond, count: UInt32, for band: String, wrappingKey: [UInt8]? = nil) async throws {
        guard let link else { throw HuaweiSessionError.disconnected }
        sessionKey = bond.secret
        ivCount = count
        do {
            if let wrappingKey {
                // Before it is sent: the watch may take it and the answer get lost
                guard bond.isProven || identity.setBond(bond, for: band) else { throw HuaweiAuthError.crypto("el llavero no guardó la clave") }
                let message = try Bonding.bond(bond.secret, wrappingKey: wrappingKey, iv: nextIV(), deviceId: identity.deviceId, usesGCM: link.usesGCM)
                let response = try await request(0x01, Bonding.Command.bond, message, label: "Vínculo", encrypted: false, timeout: 60)
                if let code = response.resultCode, code != HuaweiPacket.resultSuccess {
                    throw HuaweiAuthError.watchError(String(format: "Vínculo (0x%X)", code))
                }
                if !bond.isProven { onPairingStage?(.authenticating) }
            }
            do {
                _ = try await battery()
            } catch HuaweiSessionError.timeout where bond.isProven {
                // A good key is not given up for one lost answer
                _ = try await battery()
            }
        } catch {
            sessionKey = nil
            ivCount = nil
            if case HuaweiSessionError.disconnected = error { throw error }
            guard bond.isProven else { throw error }
            log(.error, "\(error)")
            throw HuaweiAuthError.pairingReplaced("clave")
        }
        if !bond.isProven {
            var proven = bond
            proven.isProven = true
            guard identity.setBond(proven, for: band) else { throw HuaweiAuthError.crypto("el llavero no guardó la clave") }
        }
        isPaired = true
        log(.success, "Conexión cifrada")
    }

    // GetHiChainRequest: operation 1 authenticates with the PIN and returns the permanent key, operation 2 binds with
    // that key and returns the session key
    private func hiChain(operation: UInt8, key: [UInt8], deviceId: [UInt8]) async throws -> [UInt8] {
        let message = HiChainMessage(operationCode: operation, requestId: UInt64(Date().timeIntervalSince1970 * 1000), selfAuthId: deviceId)
        let name = operation == 1 ? "HiChain autenticar" : "HiChain vincular"
        let seed = HCrypto.random(32)
        let randSelf = HCrypto.random(16)

        // Step 1: send salt and seed, verify the band's token
        let first = try await hiChainStep(message.stepOne(isoSalt: randSelf, seed: seed), label: "\(name) 1", timeout: operation == 1 ? 60 : 10)
        guard case .step(1, let payload1) = first else { throw HuaweiAuthError.unexpected("\(name) 1") }
        let randPeer = try HiChainMessage.hexField(payload1, "isoSalt")
        let authIdPeer = try HiChainMessage.hexField(payload1, "peerAuthId")
        let peerToken = try HiChainMessage.hexField(payload1, "token")

        let psk = HCrypto.hmac(key: key, seed)
        guard HCrypto.hmac(key: psk, randPeer + randSelf + deviceId + authIdPeer) == peerToken else {
            if operation == 2 { throw HuaweiAuthError.pairingReplaced("token") }
            throw HuaweiAuthError.tokenMismatch("PIN")
        }

        // Step 2: send our token
        let selfToken = HCrypto.hmac(key: psk, randSelf + randPeer + authIdPeer + deviceId)
        let second = try await hiChainStep(message.stepTwo(token: selfToken), label: "\(name) 2")
        guard case .step(2, let payload2) = second else { throw HuaweiAuthError.unexpected("\(name) 2") }
        guard try HiChainMessage.hexField(payload2, "returnCodeMac") == HCrypto.hmac(key: psk, [0, 0, 0, 0]) else {
            throw HuaweiAuthError.tokenMismatch("returnCodeMac")
        }

        let salt = randSelf + randPeer
        let isoKey = HCrypto.hkdf(psk, salt: salt, info: "hichain_iso_session_key", count: 32)

        // Step 3 (operation 1 only): receive the permanent key
        var authToken: [UInt8]?
        if operation == 1 {
            let nonce = HCrypto.random(12)
            let challenge = HCrypto.random(16)
            let encData = try HCrypto.gcmSeal(challenge, key: isoKey, nonce: nonce, aad: Array("hichain_iso_exchange".utf8))
            let third = try await hiChainStep(message.stepThree(nonce: nonce, encData: encData), label: "\(name) 3")
            guard case .step(3, let payload3) = third else { throw HuaweiAuthError.unexpected("\(name) 3") }
            authToken = try HCrypto.gcmOpen(try HiChainMessage.hexField(payload3, "encAuthToken"), key: isoKey,
                                            nonce: try HiChainMessage.hexField(payload3, "nonce"), aad: challenge)
        }

        // Step 4: report the result
        let nonce = HCrypto.random(12)
        let encResult = try HCrypto.gcmSeal([0, 0, 0, 0], key: isoKey, nonce: nonce, aad: Array("hichain_iso_result".utf8))
        let fourth = try await hiChainStep(message.stepFour(nonce: nonce, encResult: encResult), label: "\(name) 4")
        guard case .finished = fourth else { throw HuaweiAuthError.unexpected("\(name) 4") }

        return authToken ?? HCrypto.hkdf(isoKey, salt: salt, info: "hichain_return_key", count: 32)
    }

    private func hiChainStep(_ tlv: HuaweiTLV, label: String, timeout: Double = 10) async throws -> HiChainMessage.Response {
        let response = try await request(0x01, HiChainMessage.commandId, tlv, label: label, encrypted: false, timeout: timeout)
        guard let responseTLV = response.tlv else { throw HuaweiAuthError.unexpected(label) }
        return try HiChainMessage.parseResponse(responseTLV) { summary, adjusted in
            if adjusted { log(.info, "\(label): \(summary)") }
        }
    }

    // MARK: - Setup

    // DeviceConfig.ConnectStatusRequest: once per connection, as part of the setup. The keepalive is the battery.
    func connectStatus() async throws {
        guard !sentConnectStatus else { return }
        sentConnectStatus = true
        _ = try await request(0x01, 0x35, HuaweiTLV().with(0x01, [0x01]), label: "Estado de conexión", timeout: 5)
    }
}
