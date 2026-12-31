import CoreBluetooth
import Observation
import UIKit

// The connection to the band. The connect/restore/write handling comes from HuaSideload (AGPL-3.0, WatchLink.swift),
// where it is proven on this band; what is new is that every automatic connection asks ConnectionPolicy first.
@MainActor @Observable
final class BandLink: NSObject {
    enum State: Equatable {
        case noBand                 // never paired
        case bluetoothOff
        case bluetoothDenied
        case released               // left to Huawei Health
        case connecting             // waiting for the band to be in range
        case pairing(PairingStage)
        case ready
        case failed(Problem)
    }

    enum Problem: Equatable {
        case pairingReplaced        // the band no longer knows this iPhone: pair again
        case removedByBand          // iOS still has a pairing the band deleted: remove it in Settings
        case needsMAC(isWrong: Bool) // an old watch that is only paired with its Bluetooth address
        case other(String)

        // Connecting again does not help
        var waitsForThePerson: Bool {
            switch self {
            case .pairingReplaced, .needsMAC: true
            case .removedByBand, .other: false
            }
        }
    }

    struct Found: Identifiable, Equatable {
        let id: UUID
        var name: String
        var rssi: Int?
    }

    private(set) var state = State.noBand
    // Paired at least once: until then only the pairing screen makes sense
    private(set) var hasPaired = false
    private(set) var found: [Found] = []
    private(set) var isSearching = false

    // Kept between launches, so the band's card is not empty while it is away
    private(set) var info: BandInfo?
    private(set) var battery: Int?
    private(set) var capabilities: BandCapabilities?

    private(set) var isSyncing = false
    private(set) var syncProgress: Double?
    private(set) var lastSync: Date?
    private(set) var syncProblem: String?

    private(set) var isMeasuring = false
    private(set) var heartRate: Int?
    private(set) var heartRateHistory: [HeartRateStream.Sample] = []

    private(set) var log = TechnicalLog()
    private(set) var account: AccountID?
    // The band works but did not accept the account ID
    private(set) var accountRejected = false

    // Called when a sync brought something new
    @ObservationIgnored var onHistoryChange: () -> Void = {}
    // The band is connected. True when it was paired again: what was chosen here may no longer be in it.
    @ObservationIgnored var onConnect: (Bool) -> Void = { _ in }
    // It was read, and is free for something else
    @ObservationIgnored var onIdle: () -> Void = {}
    // Last chance to tell it something. True when something was told.
    @ObservationIgnored var onRelease: () -> Bool = { false }
    // What is saved can be read, if it could not before
    @ObservationIgnored var onUnlock: () -> Void = {}
    // The band looks for the phone, or no longer does
    @ObservationIgnored var onFindPhone: (Bool) -> Void = { _ in }
    @ObservationIgnored var onWeatherWanted: () -> Void = {}
    @ObservationIgnored var onAlarmsChanged: () -> Void = {}

    @ObservationIgnored private let store: HistoryStore
    @ObservationIgnored private let policy = ConnectionPolicy()
    @ObservationIgnored private let credentials = CredentialStore.shared
    @ObservationIgnored private let defaults = UserDefaults.standard

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var peripheralsFound: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var advertisedMACs: [UUID: MACAddress] = [:]
    @ObservationIgnored private var restoredToDrop: [CBPeripheral] = []
    @ObservationIgnored private var writeCharacteristic: CBCharacteristic?
    @ObservationIgnored private var notifyCharacteristic: CBCharacteristic?
    @ObservationIgnored private var writeQueue = BluetoothWriteQueue()
    @ObservationIgnored private var writeTimer: Task<Void, Never>?
    @ObservationIgnored private let parser = HuaweiPacketParser()
    @ObservationIgnored private var session: HuaweiSession!
    @ObservationIgnored private var commands: CommandRunner!
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var keepAliveTask: Task<Void, Never>?
    @ObservationIgnored private var firstConnectTask: Task<Void, Never>?
    @ObservationIgnored private var channelTask: Task<Void, Never>?
    // The person asked to pair: without it a band without a saved key is not asked for a PIN again and again
    @ObservationIgnored private var pairingRequested = false
    // And a saved key that no longer works may be replaced, once
    @ObservationIgnored private var mayRenewKey = false
    @ObservationIgnored private var failedConnects = 0
    // Since the last time the band was ready
    @ObservationIgnored private var failedPairings = 0
    @ObservationIgnored private var hasRenewedLink = false
    @ObservationIgnored private var hasRenewedForSensor = false
    @ObservationIgnored private var lastOffer: Date?
    // A night offered at a moment when it could not be read
    @ObservationIgnored private var hasOffer = false
    // Seconds the next connection has to wait
    @ObservationIgnored private var nextWait = 0
    // This app dropped the link, to open it again
    @ObservationIgnored private var isRenewing = false
    @ObservationIgnored private var sensorTask: Task<Void, Never>?
    // Seconds from GMT that the band was told
    @ObservationIgnored private var sentOffset: Int?
    // The file is there and could not be read: not to be written over
    @ObservationIgnored private var isLogUnread = false

    private static let service = CBUUID(string: HuaweiUUID.service)
    private static let writeUUID = CBUUID(string: HuaweiUUID.write)
    private static let notifyUUID = CBUUID(string: HuaweiUUID.notify)
    private static let logFile = URL.applicationSupportDirectory.appending(path: "registro.json")

    private enum Key {
        static let info = "bandInfo", capabilities = "bandCapabilities", lastSync = "lastSync", battery = "battery", paired = "paired"
        static let unfinished = "unfinishedSync"
    }

    init(store: HistoryStore) {
        self.store = store
        super.init()
        load()
        makeSession()
        state = idleState
        central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionRestoreIdentifierKey: "PulsoCentral"])
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(unlocked), name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        center.addObserver(self, selector: #selector(clockChanged), name: UIApplication.significantTimeChangeNotification, object: nil)
    }

#if DEBUG
    // Screenshots and previews: a fixed state and no Bluetooth
    init(store: HistoryStore, demo state: State, configure: (BandLink) -> Void = { _ in }) {
        self.store = store
        super.init()
        self.state = state
        makeSession()
        if state != .noBand {
            hasPaired = true
            info = BandInfo(model: "NOR-B29", name: "NOR-B29", firmware: "5.0.0.167")
            capabilities = .demo
            battery = 76
            lastSync = Date().addingTimeInterval(-240)
        }
        configure(self)
    }

    func demoFound(_ found: [Found], account: String?) {
        self.found = found
        self.account = account.flatMap(AccountID.init)
        isSearching = true
    }

    func demoFirstTime() { hasPaired = false }

    func demoReading() { (isSyncing, syncProgress) = (true, 0.62) }

    func demoHeartRate(_ values: [Int]) {
        let start = Date().addingTimeInterval(-TimeInterval(values.count))
        heartRateHistory = values.enumerated().map {
            HeartRateStream.Sample(bpm: $0.element, time: start.addingTimeInterval(TimeInterval($0.offset)), confidence: nil)
        }
        heartRate = values.last
        isMeasuring = true
    }

    func demoLog(_ lines: [(LogKind, String)]) {
        for (i, line) in lines.enumerated() { log.append(line.0, line.1, at: Date().addingTimeInterval(TimeInterval(i - lines.count))) }
    }
#endif

    private func makeSession() {
        session = HuaweiSession(
            writeFrame: { [weak self] in self?.write($0) },
            maxWriteLength: { [weak self] in self?.maxWriteLength ?? 182 },
            log: { [weak self] in self?.note($0, $1) })
        session.onSecret = { [weak self] in self?.log.hide($0) }
        session.onPairingStage = { [weak self] in self?.state = .pairing($0) }
        session.onHeartRate = { [weak self] in self?.received($0) }
        session.onHeartRateStuck = { [weak self] in self?.renewLinkForSensor() }
        session.onFindPhone = { [weak self] in self?.onFindPhone($0) }
        session.onWeatherWanted = { [weak self] in self?.onWeatherWanted() }
        session.onAlarmsChanged = { [weak self] in self?.onAlarmsChanged() }
        session.onFileOffered = { [weak self] offer in
            // The band has a new night: read it the usual way. An offer that comes too late for the reading that asked
            // for it lands here too, and must not start one reading after another.
            guard let self, offer.file.type == FileDownload.Kind.sleep.type else { return }
            guard self.state == .ready, self.commands.current == nil else { self.hasOffer = true; return }
            guard self.lastOffer.map({ Date().timeIntervalSince($0) > 600 }) ?? true else { return }
            self.lastOffer = Date()
            self.sync()
        }
        commands = CommandRunner { _ in }
    }

    // MARK: - Saved state

    private func load() {
        hasPaired = defaults.bool(forKey: Key.paired)
        // A first pairing that never finished: start again from the list. Before the first unlock after a restart both
        // read as empty, and there is nothing to forget.
        if !hasPaired, policy.band != nil { policy.forget() }
        info = defaults.data(forKey: Key.info).flatMap { try? JSONDecoder().decode(BandInfo.self, from: $0) }
        capabilities = defaults.data(forKey: Key.capabilities).flatMap { try? JSONDecoder().decode(BandCapabilities.self, from: $0) }
        lastSync = defaults.object(forKey: Key.lastSync) as? Date
        battery = defaults.object(forKey: Key.battery) as? Int
        let savedLog = try? Data(contentsOf: Self.logFile)
        isLogUnread = savedLog == nil && FileManager.default.fileExists(atPath: Self.logFile.path)
        if let savedLog, let entries = try? JSONDecoder().decode([TechnicalLog.Entry].self, from: savedLog) {
            log = TechnicalLog(entries: entries)
        }
        loadAccount()
    }

    // The Keychain cannot be read before the first unlock after a restart, when iOS may already have opened the app
    private func loadAccount() {
        account = credentials.string(CredentialStore.huaweiAccountKey).flatMap(AccountID.init)
        if let account { log.hide(account.digits) }
    }

    private func save(_ info: BandInfo) {
        // The serial number is only for the band's own answers, never for the disk
        var kept = info
        kept.serial = nil
        self.info = kept
        defaults.set(try? JSONEncoder().encode(kept), forKey: Key.info)
    }

    private func save(_ capabilities: BandCapabilities) {
        self.capabilities = capabilities
        defaults.set(try? JSONEncoder().encode(capabilities), forKey: Key.capabilities)
    }

    private func save(battery: Int) {
        self.battery = battery
        defaults.set(battery, forKey: Key.battery)
    }

    // iOS may have opened the app before the first unlock after a restart, with nothing readable yet
    @objc private func unlocked() {
        onUnlock()
        if !hasPaired, defaults.bool(forKey: Key.paired) {
            load()
            connect(.launch)
        } else if hasPaired, account == nil {
            loadAccount()
            if account != nil, !policy.isReleased { reconnect() }
        }
    }

    func saveLog() {
        guard central != nil, !isLogUnread, let data = try? JSONEncoder().encode(log.entries) else { return }
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        try? data.write(to: Self.logFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // What happens behind the person's back would be gone if iOS closed the app
    private func saveLogIfHidden() {
        if UIApplication.shared.applicationState != .active { saveLog() }
    }

    func clearLog() {
        log.clear()
        isLogUnread = false
        saveLog()
    }

    func note(_ kind: LogKind, _ text: String) { log.append(kind, text) }

    // MARK: - Choosing a band

    // Lists bands while the pairing screen is open. A band in use by Huawei Health does not advertise, so the ones iOS
    // is already connected to are listed too.
    func startSearch() {
        guard searchTask == nil, central != nil else { return }
        isSearching = true
        found = []
        searchTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.searchOnce()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    func stopSearch() {
        searchTask?.cancel()
        searchTask = nil
        guard isSearching else { return }
        isSearching = false
        if central?.state == .poweredOn { central?.stopScan() }
    }

    private func searchOnce() {
        guard let central, central.state == .poweredOn else { return }
        for known in central.retrieveConnectedPeripherals(withServices: [Self.service]) { discovered(known, name: known.name, rssi: nil, isHuawei: true) }
        let services = [CBUUID(string: "180A"), CBUUID(string: "180F"), CBUUID(string: "1812"), CBUUID(string: "1805")]
        for known in central.retrieveConnectedPeripherals(withServices: services) { discovered(known, name: known.name, rssi: nil, isHuawei: false) }
        if !central.isScanning {
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
    }

    private func discovered(_ peripheral: CBPeripheral, name: String?, rssi: Int?, isHuawei: Bool) {
        guard let name = name ?? peripheral.name, isHuawei || isWatchName(name) else { return }
        peripheralsFound[peripheral.identifier] = peripheral
        let item = Found(id: peripheral.identifier, name: name, rssi: rssi)
        if let i = found.firstIndex(where: { $0.id == item.id }) {
            if found[i] != item { found[i] = Found(id: item.id, name: name, rssi: rssi ?? found[i].rssi) }
        } else {
            found.append(item)
            found.sort { ($0.rssi ?? 0) > ($1.rssi ?? 0) }
        }
    }

    // First pairing. Needs the account ID: there is no way to pair without one.
    func pair(_ band: Found, account: AccountID) {
        guard central != nil else { return }
        stopSearch()
        cut()
        log.hide(account.digits)
        credentials.set(account.digits, for: CredentialStore.huaweiAccountKey)
        self.account = account
        policy.use(band.id)
        pairingRequested = true
        mayRenewKey = true
        failedPairings = 0
        nextWait = 0
        connect(.person)
    }

    // Nothing else is tried until the person says so
    private func giveUp(_ problem: Problem) {
        pairingRequested = false
        mayRenewKey = false
        if hasPaired { cut() } else { chooseAgain() }
        state = .failed(problem)
    }

    // An old watch needs its Bluetooth address, or did not work with the one it was tried with
    private func askForMAC(isWrong: Bool) {
        cut()
        state = .failed(.needsMAC(isWrong: isWrong))
    }

    // What there is to begin with when it is asked for
    var knownMAC: MACAddress? {
        guard let band = policy.band else { return nil }
        return session.identity.mac(for: band.uuidString) ?? advertisedMACs[band]
    }

    // Goes on with the same watch
    func pair(with mac: MACAddress) {
        guard central != nil, let band = policy.band else { return }
        log.hide(mac.text)
        guard session.identity.setMAC(mac, for: band.uuidString) else { return note(.error, "El llavero no guardó la dirección MAC") }
        pairingRequested = true
        failedPairings = 0
        nextWait = 0
        connect(.person)
    }

    // Back to the list, with the account ID at hand to correct it
    func chooseAgain() {
        if let band = policy.band {
            session.forgetPairing(for: band.uuidString)
            session.identity.forgetMAC(for: band.uuidString)
        }
        policy.forget()
        cut()
        defaults.removeObject(forKey: Key.paired)
        hasPaired = false
        accountRejected = false
        hasOffer = false
        state = idleState
    }

    // After a failure, or when the band no longer knows this iPhone
    func pairAgain() {
        guard hasPaired, let band = policy.band, known(band) != nil else { return chooseAgain() }
        if case .failed(.pairingReplaced) = state { session.forgetPairing(for: band.uuidString) }
        pairingRequested = true
        mayRenewKey = true
        failedPairings = 0
        nextWait = 0
        reconnect()
    }

    // The account ID stays for the next pairing, unless told otherwise
    func forgetBand(andAccount: Bool = false) {
        chooseAgain()
        for key in [Key.info, Key.capabilities, Key.lastSync, Key.battery, Key.unfinished] { defaults.removeObject(forKey: key) }
        if andAccount {
            credentials.set(nil, for: CredentialStore.huaweiAccountKey)
            account = nil
        }
        info = nil
        battery = nil
        capabilities = nil
        lastSync = nil
    }

    // MARK: - Connection

    // Leaves the band to Huawei Health. Written down first: from here on nothing connects until takeBack().
    func release() {
        policy.release()
        hasOffer = false
        note(.info, "Pulsera liberada")
        let wasMeasuring = isMeasuring
        if wasMeasuring { stopHeartRate() }
        let hasLastWord = onRelease()
        state = .released
        saveLog()
        guard wasMeasuring || hasLastWord else { return cut() }
        Task {
            // Leaves time for what was said to get there
            try? await Task.sleep(for: .milliseconds(200))
            if wasMeasuring { session.stopHeartRateForGood() }
            try? await Task.sleep(for: .milliseconds(200))
            guard policy.isReleased else { return }
            cut()
        }
    }

    func takeBack() {
        guard let band = policy.band else { return }
        note(.info, "Conectar")
        policy.use(band)
        // Huawei Health may have paired the band for itself meanwhile
        pairingRequested = true
        mayRenewKey = true
        failedPairings = 0
        nextWait = 0
        connect(.person)
    }

    // Drops the link and connects again; didDisconnectPeripheral does the second half
    func reconnect() {
        guard policy.mayConnect(.person), policy.band != nil else { return }
        if let peripheral, peripheral.state == .connected {
            state = .connecting
            isRenewing = true
            central?.cancelPeripheralConnection(peripheral)
        } else {
            // Cancelling a connection that is only pending is not reported back, so go on right away
            if let peripheral { central?.cancelPeripheralConnection(peripheral) }
            connect(.person)
        }
    }

    private func known(_ band: UUID) -> CBPeripheral? {
        peripheralsFound[band] ?? central?.retrievePeripherals(withIdentifiers: [band]).first
    }

    // The only place that connects. The wait is left to iOS, which goes on with the app suspended.
    private func connect(_ trigger: ConnectionPolicy.Trigger, after seconds: Int = 0) {
        guard let central else { return }
        guard policy.mayConnect(trigger), let band = policy.band, central.state == .poweredOn else {
            state = idleState
            return
        }
        guard let known = known(band) else {
            state = .failed(.other(String(localized: "iOS no encuentra la pulsera")))
            return
        }
        peripheral = known
        known.delegate = self
        state = .connecting
        // No timeout: iOS connects as soon as the band is in range, with the app closed too
        let wait = max(seconds, nextWait)
        nextWait = 0
        central.connect(known, options: wait > 0 ? [CBConnectPeripheralOptionStartDelayKey: wait] : nil)
        // Only until the first pairing: afterwards the band may be away for days
        firstConnectTask?.cancel()
        guard !hasPaired else { return }
        firstConnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, let self, self.state == .connecting, !self.hasPaired else { return }
            self.note(.error, "No se encontró la pulsera")
            self.giveUp(.other(String(localized: "No se encontró la pulsera")))
        }
    }

    private var idleState: State {
        if policy.isReleased { return .released }
        switch central?.state {
        case .poweredOff: return .bluetoothOff
        case .unauthorized: return .bluetoothDenied
        default: return policy.band == nil ? .noBand : .connecting
        }
    }

    // Closes this app's connection and clears what belongs to it. Nothing is sent to the band.
    private func cut() {
        firstConnectTask?.cancel()
        let closing = peripheral
        peripheral = nil
        if let closing, central?.state == .poweredOn {
            if closing.state == .connected, let notifyCharacteristic, notifyCharacteristic.isNotifying {
                closing.setNotifyValue(false, for: notifyCharacteristic)
            }
            central?.cancelPeripheralConnection(closing)
        }
        clearConnection()
    }

    private func clearConnection() {
        keepAliveTask?.cancel()
        channelTask?.cancel()
        sensorTask?.cancel()
        writeTimer?.cancel()
        isRenewing = false
        writeCharacteristic = nil
        notifyCharacteristic = nil
        writeQueue = BluetoothWriteQueue()
        parser.reset()
        commands.cancel()
        session.reset()
        isSyncing = false
        syncProgress = nil
        isMeasuring = false
        heartRate = nil
        heartRateHistory = []
    }

    // The channel is open: pair (or resume with the saved key), set up and read
    private func channelReady() {
        channelTask?.cancel()
        guard let band = policy.band, let account else { return }
        let hasKey = session.hasPairing(for: band.uuidString)
        guard hasKey || pairingRequested else {
            state = .failed(.pairingReplaced)
            return
        }
        firstConnectTask?.cancel()
        let isFirst = !hasPaired
        session.advertisedMAC = advertisedMACs[band]
        commands.run("Emparejar", { [self] in
            // Or the waits for a band that does not answer would stop with the app
            let time = BackgroundTime("Emparejar")
            defer { time.end() }
            try await session.pair(band: band.uuidString)
            try checkConnection()
            pairingRequested = false
            mayRenewKey = false
            state = .pairing(.settingUp)
            let offset = TimeZone.current.secondsFromGMT()
            let setup = try await session.setUp(bandName: peripheral?.name ?? "", account: account, known: capabilities)
            try checkConnection()
            sentOffset = setup.failed.contains(SetupResult.time) ? nil : offset
            if var info = setup.info {
                info.advertised = BandInfo.advertised(peripheral?.name)
                save(info)
            }
            if let battery = setup.battery { save(battery: battery) }
            if let told = setup.capabilities, !told.expanded.isEmpty || capabilities == nil { save(told) }
            accountRejected = setup.refused.contains(SetupResult.account)
            defaults.set(true, forKey: Key.paired)
            hasPaired = true
            failedPairings = 0
            state = .ready
            onConnect(!hasKey)
            note(.success, setup.failed.isEmpty ? "Lista" : "Lista, sin: " + setup.failed.joined(separator: ", "))
            keepAlive()
            // At the edge of its range the band comes and goes: not everything again every time
            let isVisible = UIApplication.shared.applicationState == .active
            if isFirst || hasOffer || syncProblem != nil || isSyncOld || (isVisible && isUnfinished) {
                try await readHistory(filesEvery: isFirst || hasOffer || isVisible ? 0 : 7200)
            }
            onIdle()
        }, failed: { [self] in pairingFailed($0) })
    }

    // The band may have left while the last answer was on its way here
    private func checkConnection() throws {
        guard !Task.isCancelled else { throw HuaweiSessionError.disconnected }
    }

    private func pairingFailed(_ error: Error) {
        note(.error, "\(error)")
        defer { saveLogIfHidden() }
        // The connection is gone or being replaced: didDisconnectPeripheral decides what comes next
        if case HuaweiSessionError.disconnected = error { return }
        if state == .ready || policy.isReleased { return }
        switch error {
        case HuaweiAuthError.pairingReplaced:
            handle(.rejected, .pairingReplaced)
        case HuaweiSessionError.needsMAC(let isWrong):
            askForMAC(isWrong: isWrong)
        case HuaweiSessionError.timeout where state == .pairing(.confirmOnBand), HuaweiAuthError.watchError where state == .pairing(.confirmOnBand):
            giveUp(.other(String(localized: "No se aceptó en la pulsera")))
        case HuaweiSessionError.timeout:
            handle(.silent, .other(String(localized: "La pulsera no respondió")))
        default:
            handle(.silent, .other(String(localized: "No se pudo emparejar")))
        }
    }

    // Again always on a fresh link: the band can still hold the encrypted session of the app's last run, or another
    // app's, and ignore a new handshake on this one.
    private func handle(_ failure: PairingRetry.Failure, _ problem: Problem) {
        failedPairings += 1
        let retry = PairingRetry(hasPaired: hasPaired, hasKey: hasKey, mayRenewKey: mayRenewKey,
                                 isVisible: UIApplication.shared.applicationState == .active)
        switch retry.step(after: failure, during: stage, failures: failedPairings) {
        case .again: break
        case .againLater: nextWait = laterWait
        case .withNewKey:
            note(.info, "La clave guardada ya no vale: emparejar otra vez")
            mayRenewKey = false
            failedPairings = 0
            if let band = policy.band { session.forgetPairing(for: band.uuidString) }
        case .askThePerson:
            pairingRequested = false
            mayRenewKey = false
            state = .failed(.pairingReplaced)
            return
        case .giveUp: return giveUp(problem)
        }
        if failure == .hungUp { connect(.connectionLost) } else { reconnect() }
    }

    private var hasKey: Bool { policy.band.map { session.hasPairing(for: $0.uuidString) } ?? false }

    private var stage: PairingStage {
        if case .pairing(let current) = state { current } else { .none }
    }

    private var laterWait: Int { min(longestWait, 15 << min(max(0, failedPairings - 3), 5)) }
    // Nobody waits minutes in front of the screen
    private var longestWait: Int { UIApplication.shared.applicationState == .active ? 15 : 300 }

    private func connectionLost(_ error: Error?) {
        let wasRenewing = isRenewing
        let wasTryingMAC = session.isTryingMAC
        clearConnection()
        if (error as? CBError)?.code == .peerRemovedPairingInformation {
            // What the person asked for goes on once it is fixed in Settings
            peripheral = nil
            state = .failed(.removedByBand)
        } else if state == .failed(.pairingReplaced) {
            // Only pairing again helps
            peripheral = nil
        } else if wasTryingMAC {
            // Hanging up is one more way of not taking the key
            askForMAC(isWrong: true)
        } else if stage != .none || !(hasPaired || wasRenewing) {
            // The band left in the middle of the pairing or the setup
            handle(.hungUp, .other(String(localized: "La pulsera cortó el emparejamiento")))
        } else {
            connect(.connectionLost)
        }
        saveLogIfHidden()
    }

    // A failed connection is rare and passing (CBCentralManager.h): 2, 4, 8, 16, 32 and 64 s
    private func retry() {
        failedConnects += 1
        connect(.connectFailed, after: min(longestWait, 1 << min(failedConnects, 6)))
    }

    // MARK: - While connected

    func appBecameActive() {
        guard central != nil else { return }
        unlocked()
        hasRenewedLink = false
        nextWait = 0
        // The person may be back from fixing it in Settings
        if hasPaired, case .failed(let problem) = state, !problem.waitsForThePerson {
            failedPairings = 0
            failedConnects = 0
            reconnect()
        } else if state == .connecting, failedPairings >= 3 || failedConnects > 0 {
            // Waiting for its next turn: with someone looking, now
            failedPairings = 0
            failedConnects = 0
            reconnect()
        }
        guard state == .ready else { return }
        tellTime()
        if isSyncOld || isUnfinished { sync() }
    }

    // The last reading broke off or left the files for later
    private var isUnfinished: Bool {
        get { defaults.bool(forKey: Key.unfinished) }
        set { defaults.set(newValue, forKey: Key.unfinished) }
    }

    private var isSyncOld: Bool { lastSync.map { abs(Date().timeIntervalSince($0)) > 600 } ?? true }

    // The band keeps the time it was told: a trip or a change of the clocks has to be sent again
    private func tellTime() {
        let offset = TimeZone.current.secondsFromGMT()
        guard state == .ready, offset != sentOffset else { return }
        Task {
            do {
                try await session.sendTime()
                sentOffset = offset
            } catch {
                note(.error, "\(error)")
            }
        }
    }

    // Also posted at midnight and when the time itself is set
    @objc private func clockChanged() {
        sentOffset = nil
        tellTime()
    }

    func appWentToBackground() {
        stopHeartRate()
        // Given up with someone looking, but the night has to be read. Not at once: Huawei Health may be what they open.
        // Without a key only the person can go on, with the button that is there.
        if hasPaired, hasKey, case .failed(.other) = state { connect(.background, after: 60) }
        saveLog()
    }

    // The battery keeps the session alive (never connect_status again), and only when nothing else was said for a while
    private func keepAlive() {
        keepAliveTask?.cancel()
        keepAliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self, self.state == .ready else { return }
                guard UIApplication.shared.applicationState == .active,
                      Date().timeIntervalSince(self.session.lastActivity) > 45 else { continue }
                if let level = try? await self.session.battery() { self.save(battery: level) }
            }
        }
    }

    // What the person tells the band, apart from the reading
    func perform<T>(_ work: (HuaweiSession) async throws -> T) async throws -> T {
        guard state == .ready else { throw HuaweiSessionError.disconnected }
        do {
            return try await work(session)
        } catch {
            note(.error, "\(error)")
            throw error
        }
    }

    // For what takes a while and must not be mixed with a reading, which is waited for
    func performAlone<T>(_ label: String, _ work: @escaping (HuaweiSession) async throws -> T) async throws -> T {
        while commands.current != nil, state == .ready { try await Task.sleep(for: .milliseconds(200)) }
        guard state == .ready else { throw HuaweiSessionError.disconnected }
        let time = BackgroundTime(label)
        defer { time.end() }
        return try await withCheckedThrowingContinuation { continuation in
            commands.run(label, { [self] in
                do {
                    let result = try await work(session)
                    note(.success, label)
                    continuation.resume(returning: result)
                } catch {
                    note(.error, "\(label): \(error)")
                    continuation.resume(throwing: error)
                }
                // A night it offered meanwhile
                if hasOffer, state == .ready, !Task.isCancelled { try await readHistory() }
            }, failed: { [self] in note(.error, "\($0)") })
        }
    }

    func tell(_ work: (HuaweiSession) -> Void) {
        if state == .ready { work(session) }
    }

    func sync() {
        guard state == .ready, !isSyncing else { return }
        // Set here and not when the reading begins, for syncAndWait
        let isStarted = commands.run("Sincronizar", { [self] in
            try await readHistory()
            onIdle()
        }, failed: { [self] in note(.error, "\($0)") })
        if isStarted { isSyncing = true }
    }

    // For pull to refresh: comes back when the reading ends
    func syncAndWait() async {
        sync()
        while isSyncing, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
    }

    private func readHistory(filesEvery: TimeInterval = 0) async throws {
        isSyncing = true
        syncProblem = nil
        isUnfinished = true
        if filesEvery == 0 { hasOffer = false }
        // iOS gives an app woken by the band only a few seconds; this asks for as many as there are
        let time = BackgroundTime("Sincronizar")
        defer {
            isSyncing = false
            syncProgress = nil
            saveLogIfHidden()
            time.end()
        }
        tellTime()
        if let level = try? await session.battery() { save(battery: level) }
        if capabilities == nil, let told = try? await session.capabilities() { save(told) }
        let engine = SyncEngine(session: session, store: store, capabilities: capabilities)
        let report = try await engine.run(filesEvery: filesEvery, progress: { [weak self] in self?.syncProgress = $0 },
                                          changed: { [weak self] in self?.onHistoryChange() })
        syncProblem = report.isComplete ? nil : report.failed.map(\.name).formatted(.list(type: .and, width: .narrow))
        isUnfinished = filesEvery > 0
        note(report.isComplete ? .success : .error, report.isComplete ? "Sincronizada" : "Sincronizada, sin: " + report.failed.map(\.rawValue).joined(separator: ", "))
        if !report.isEmpty {
            lastSync = Date()
            defaults.set(lastSync, forKey: Key.lastSync)
            hasRenewedLink = false
            // The person opened the app meanwhile, or the band has a new night: now the files too
            if filesEvery > 0, state == .ready, hasOffer || UIApplication.shared.applicationState == .active { try await readHistory() }
        } else if report.isDead, !hasRenewedLink, state == .ready, !policy.isReleased {
            // Another app may have taken the encrypted session over. Once: two apps doing this would never end.
            hasRenewedLink = true
            note(.info, "La pulsera no contesta: conexión nueva")
            reconnect()
        }
    }

    // MARK: - Live heart rate

    func startHeartRate() {
        guard state == .ready, !isMeasuring else { return }
        isMeasuring = true
        hasRenewedForSensor = false
        heartRate = nil
        heartRateHistory = []
        expectReading(within: 30)
        Task {
            // Closed again before it opened: opening now would leave the sensor on
            guard isMeasuring else { return }
            do {
                try await session.startHeartRate()
            } catch {
                note(.error, "\(error)")
                isMeasuring = false
            }
        }
    }

    func stopHeartRate() {
        guard isMeasuring else { return }
        isMeasuring = false
        sensorTask?.cancel()
        guard central != nil else { return }
        session.stopHeartRate()
    }

    // Off the wrist or out of touch, an old number must not go on beating as if it were now
    private func expectReading(within seconds: Int) {
        sensorTask?.cancel()
        sensorTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.isMeasuring else { return }
            self.note(.error, "Pulso en vivo sin lecturas")
            self.stopHeartRate()
            self.heartRate = nil
        }
    }

    private func received(_ sample: HeartRateStream.Sample) {
        // Still measuring for nobody: the closing got lost, or the connection did
        guard isMeasuring else { return session.stopHeartRate() }
        expectReading(within: 20)
        heartRate = sample.bpm
        heartRateHistory.append(HeartRateStream.Sample(bpm: sample.bpm, time: sample.time ?? Date(), confidence: sample.confidence))
        if heartRateHistory.count > 300 { heartRateHistory.removeFirst(heartRateHistory.count - 300) }
    }

    // The last resort for a sensor that does not go off
    private func renewLinkForSensor() {
        guard !hasRenewedForSensor, state == .ready, !policy.isReleased else { return }
        hasRenewedForSensor = true
        reconnect()
    }

    // MARK: - Writing

    private var maxWriteLength: Int {
        guard let peripheral, let writeCharacteristic else { return 182 }
        return peripheral.maximumWriteValueLength(for: writeType(writeCharacteristic))
    }

    private func writeType(_ characteristic: CBCharacteristic) -> CBCharacteristicWriteType {
        characteristic.properties.contains(.write) ? .withResponse : .withoutResponse
    }

    private func write(_ frame: [UInt8]) {
        guard let peripheral, let writeCharacteristic else { return }
        writeQueue.add(frame, limit: peripheral.maximumWriteValueLength(for: writeType(writeCharacteristic)))
        flushWrites()
    }

    private func flushWrites(force: Bool = false) {
        guard let peripheral, let characteristic = writeCharacteristic else { return }
        let type = writeType(characteristic)
        writeQueue.flush(while: { force || type == .withResponse || peripheral.canSendWriteWithoutResponse }) {
            peripheral.writeValue($0, for: characteristic, type: type)
        }
        writeTimer?.cancel()
        guard writeQueue.waiting > 0 else { return }
        // peripheralIsReady(toSendWriteWithoutResponse:) goes on from here; should it never come, write on after 5 s
        writeTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.flushWrites(force: !peripheral.canSendWriteWithoutResponse)
        }
    }

    private func isCurrent(_ peripheral: CBPeripheral) -> Bool { peripheral.identifier == self.peripheral?.identifier }
}

// MARK: - CBCentralManagerDelegate

extension BandLink: @preconcurrency CBCentralManagerDelegate {
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        guard policy.mayConnect(.restored), let ours = restored.first(where: { $0.identifier == policy.band }) else {
            // Released: iOS kept the connection for us, so it has to be dropped, once Bluetooth is ready
            restoredToDrop = restored
            return
        }
        restoredToDrop = restored.filter { $0.identifier != ours.identifier }
        peripheral = ours
        ours.delegate = self
        note(.info, "iOS abrió Pulso para la pulsera")
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else {
            // Connection, pending connections and scan are gone with it
            clearConnection()
            peripheral = nil
            peripheralsFound = [:]
            found = []
            state = idleState
            return
        }
        restoredToDrop.forEach { central.cancelPeripheralConnection($0) }
        restoredToDrop = []
        failedConnects = 0
        if let peripheral, peripheral.state == .connected, policy.mayConnect(.restored) {
            // The band may still hold the previous run's session and ignore a new handshake: start with a fresh link.
            // didDisconnectPeripheral connects again.
            state = .connecting
            central.cancelPeripheralConnection(peripheral)
        } else {
            connect(.bluetoothOn)
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        if let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
           let mac = MACAddress(advertised: [UInt8](data), name: advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name) {
            advertisedMACs[peripheral.identifier] = mac
        }
        discovered(peripheral, name: advertisementData[CBAdvertisementDataLocalNameKey] as? String,
                   rssi: RSSI.intValue == 127 ? nil : RSSI.intValue, isHuawei: services.contains(Self.service))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard isCurrent(peripheral), policy.mayConnect(.connectionLost) else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        failedConnects = 0
        note(.info, "Conectada")
        firstConnectTask?.cancel()
        peripheral.discoverServices([Self.service])
        channelTask?.cancel()
        // The first time iOS may be asking the person whether to pair
        let patience = hasPaired ? 20 : 60
        channelTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(patience))
            guard !Task.isCancelled, let self, self.state == .connecting else { return }
            self.note(.error, "El canal no se abrió")
            self.handle(.silent, .other(String(localized: "La pulsera no respondió")))
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard isCurrent(peripheral) else { return }
        note(.error, "Sin conexión: \(error?.localizedDescription ?? "sin motivo")")
        if (error as? CBError)?.code == .peerRemovedPairingInformation {
            self.peripheral = nil
            state = .failed(.removedByBand)
        } else {
            retry()
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard isCurrent(peripheral) else { return }
        note(.info, "Desconectada" + (error.map { ": \($0.localizedDescription)" } ?? ""))
        connectionLost(error)
    }
}

// MARK: - CBPeripheralDelegate

extension BandLink: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard isCurrent(peripheral) else { return }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
            handle(.silent, .other(error == nil ? String(localized: "No es una pulsera Huawei") : String(localized: "No se pudo abrir el canal")))
            return
        }
        peripheral.discoverCharacteristics([Self.writeUUID, Self.notifyUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard isCurrent(peripheral), service.uuid == Self.service else { return }
        writeCharacteristic = service.characteristics?.first { $0.uuid == Self.writeUUID }
        notifyCharacteristic = service.characteristics?.first { $0.uuid == Self.notifyUUID }
        guard writeCharacteristic != nil, let notifyCharacteristic else {
            handle(.silent, .other(error == nil ? String(localized: "No es una pulsera Huawei") : String(localized: "No se pudo abrir el canal")))
            return
        }
        peripheral.setNotifyValue(true, for: notifyCharacteristic)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard isCurrent(peripheral), characteristic.uuid == Self.notifyUUID else { return }
        if let error {
            note(.error, "Canal: \(error.localizedDescription)")
            handle(.silent, .other(String(localized: "No se pudo abrir el canal")))
            return
        }
        guard characteristic.isNotifying else { return }
        note(.info, "Canal abierto, hasta \(maxWriteLength) B")
        channelReady()
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        flushWrites()
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error { note(.error, "Al escribir: \(error.localizedDescription)") }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard isCurrent(peripheral), characteristic.uuid == Self.notifyUUID, let data = characteristic.value else { return }
        for result in parser.feed([UInt8](data)) {
            switch result {
            case .success(let packet): session.receive(packet)
            case .failure(let error): note(.error, "\(error)")
            }
        }
    }
}
