import Foundation
import CryptoKit
import MultipeerConnectivity
import Combine
import Security
import Network

struct SyncSnapshot: Codable, Sendable {
    let updated: Date
    let days: [Day]
    let detailDay: Date
    let hours: [Hour]
    let walks: [WalkingInterval]
    var historicalHours: [Date: [Hour]]?
    var replacingFrom: Date? = nil

    func applying(to previous: Self?, oldest: Date) -> Self {
        guard let replacingFrom else { return self }
        let earlier = (previous?.days ?? []).filter { $0.date < replacingFrom && $0.date >= oldest }
        let current = days.filter { $0.date >= replacingFrom && $0.date <= detailDay }
        return .init(updated: updated, days: earlier + current, detailDay: detailDay, hours: hours,
                     walks: walks, historicalHours: historicalHours)
    }
}

enum SyncPacket: Codable {
    case snapshot(SyncSnapshot)
    case workspace(WorkspaceSync)
    case phoneUsage(PhoneUsageTransfer)
    case receipt(Date)
    case invitation(Date)
}

struct PairingCode {
    private let bytes: Data
    var display: String {
        let hex = bytes.map { String(format: "%02X", $0) }
        return stride(from: 0, to: hex.count, by: 2)
            .map { hex[$0...($0 + 1)].joined() }.joined(separator: "-")
    }
    var discoveryID: String {
        SHA256.hash(data: bytes).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
    private var key: SymmetricKey { SymmetricKey(data: bytes) }

    static func random() -> Self {
        var random = SystemRandomNumberGenerator()
        return Self(bytes: Data((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &random) }))
    }

    private init(bytes: Data) { self.bytes = bytes }

    init?(_ input: String) {
        let digits = Array(input.filter { !$0.isWhitespace && $0 != "-" })
        guard digits.count == 32 else { return nil }
        var decoded: [UInt8] = []
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let value = UInt8(String(digits[index...index + 1]), radix: 16) else { return nil }
            decoded.append(value)
        }
        self.init(bytes: Data(decoded))
    }

    func seal(_ packet: SyncPacket) throws -> Data {
        let data = try JSONEncoder().encode(packet)
        guard let combined = try AES.GCM.seal(data, using: key).combined else { throw CocoaError(.coderInvalidValue) }
        return combined
    }

    func open(_ encrypted: Data) throws -> SyncPacket {
        let box = try AES.GCM.SealedBox(combined: encrypted)
        return try JSONDecoder().decode(SyncPacket.self, from: AES.GCM.open(box, using: key))
    }
}

private enum SyncKeychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "app.daymark.nearby",
        kSecAttrAccount as String: "pairing-v5", kSecAttrSynchronizable as String: false
    ]

    static func load() -> PairingCode? {
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let value = String(data: data, encoding: .utf8) else { return nil }
        return PairingCode(value)
    }

    static func save(_ pairing: PairingCode) -> Bool {
        let bytes = Data(pairing.display.utf8)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: bytes] as CFDictionary)
        if update == errSecSuccess { return true }
        var request = query
        request[kSecValueData as String] = bytes
        #if os(iOS)
        request[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        #endif
        return SecItemAdd(request as CFDictionary, nil) == errSecSuccess
    }

    static func clear() { SecItemDelete(query as CFDictionary) }
}

@MainActor
final class NearbySync: NSObject, ObservableObject {
    private static let service = "daymark-sync"
    @Published private(set) var code: String?
    @Published private(set) var status = "Sync off"
    @Published private(set) var active = false
    @Published private(set) var lastReceived: Date?
    @Published private(set) var lastSent: Date?
    @Published private(set) var lastMacSync: Date? = UserDefaults.standard.object(forKey: "daymark.lastMacSync") as? Date

    var onSnapshot: ((SyncSnapshot) -> Void)?
    var onWorkspace: ((WorkspaceSync) -> Void)?
    var onPhoneUsage: ((PhoneUsageTransfer) -> Void)?
    var onConnect: (() -> Void)?
    private var secret: PairingCode?
    private var session: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var candidate: MCPeerID?
    private var pending: SyncSnapshot?
    private var pendingPhoneUsage: PhoneUsageTransfer?
    private var workspace: WorkspaceSync?
    private var receivedWorkspaceAt: Date?
    private var peer: MCPeerID?
    private var lastAttempted: Date?
    private var healthListener: NWListener?
    #if os(macOS)
    private var lastReceiverStart = Date.distantPast
    private var lastIncomingTransfer = Date.distantPast
    #endif
    var isPaired: Bool { secret != nil || SyncKeychain.load() != nil }

    func resume() {
        #if os(macOS)
        if active, healthListener == nil, let secret { startHealthListener(secret) }
        #endif
        guard !active, let pairing = SyncKeychain.load() else { return }
        #if os(macOS)
        startListener(pairing)
        #else
        startBrowser(pairing)
        #endif
    }

    func listen() {
        let pairing = PairingCode.random()
        startListener(pairing)
        if !SyncKeychain.save(pairing) { status = "Pairing active · Keychain could not remember this code" }
    }

    private func startListener(_ pairing: PairingCode) {
        disconnect()
        let identity = MCPeerID(displayName: "Daymark Mac")
        configure(pairing, identity: identity)
        code = pairing.display
        status = "Ready to pair"
        advertise(pairing, as: identity)
        #if os(macOS)
        startHealthListener(pairing)
        #endif
    }

    private func advertise(_ pairing: PairingCode, as identity: MCPeerID) {
        advertiser?.stopAdvertisingPeer()
        advertiser?.delegate = nil
        let service = MCNearbyServiceAdvertiser(peer: identity, discoveryInfo: ["pair": pairing.discoveryID], serviceType: Self.service)
        service.delegate = self
        advertiser = service
        service.startAdvertisingPeer()
    }

    #if os(macOS)
    func refreshReceiver(force: Bool = false) {
        resume()
        guard let secret, let session, advertiser != nil else { return }
        let now = Date.now
        let idle = now.timeIntervalSince(max(lastIncomingTransfer, lastReceiverStart)) >= 300
        guard force || (peer == nil && idle) else { return }
        if peer == nil { advertise(secret, as: session.myPeerID) }
        startHealthListener(secret)
    }
    #endif

    func refreshSync(force: Bool = false) {
        #if os(macOS)
        refreshReceiver(force: force)
        if peer != nil { deliverWorkspace() }
        #else
        resume()
        guard let pairing = secret ?? SyncKeychain.load() else { return }
        if peer == nil {
            if force {
                if let candidate {
                    invite(candidate)
                } else {
                    startBrowser(pairing)
                }
            }
        } else {
            deliverWorkspace()
            deliverPending()
            deliverPhoneUsage()
        }
        #endif
    }

    func browse(code entered: String) {
        guard let pairing = PairingCode(entered) else {
            status = "Enter all 32 characters from the Mac pairing code."
            return
        }
        startBrowser(pairing)
        if !SyncKeychain.save(pairing) { status = "Pairing active · Keychain could not remember this code" }
    }

    private func startBrowser(_ pairing: PairingCode) {
        disconnect()
        let identity = MCPeerID(displayName: "Daymark iPhone")
        configure(pairing, identity: identity)
        status = "Looking for your Mac"
        let service = MCNearbyServiceBrowser(peer: identity, serviceType: Self.service)
        service.delegate = self
        browser = service
        service.startBrowsingForPeers()
    }

    private func configure(_ pairing: PairingCode, identity: MCPeerID) {
        secret = pairing
        session = MCSession(peer: identity, securityIdentity: nil, encryptionPreference: .required)
        session?.delegate = self
        active = true
    }

    func stop() {
        disconnect()
        SyncKeychain.clear()
        lastMacSync = nil
        UserDefaults.standard.removeObject(forKey: "daymark.lastMacSync")
    }

    private func recordMacSync(_ date: Date = .now) {
        if lastMacSync.map({ date > $0 }) ?? true {
            lastMacSync = date
            UserDefaults.standard.set(date, forKey: "daymark.lastMacSync")
        }
    }

    private func disconnect() {
        healthListener?.cancel()
        healthListener = nil
        advertiser?.stopAdvertisingPeer()
        advertiser?.delegate = nil
        browser?.stopBrowsingForPeers()
        browser?.delegate = nil
        session?.disconnect()
        session?.delegate = nil
        session = nil
        advertiser = nil
        browser = nil
        candidate = nil
        peer = nil
        secret = nil
        pending = nil
        pendingPhoneUsage = nil
        workspace = nil
        receivedWorkspaceAt = nil
        lastAttempted = nil
        code = nil
        lastReceived = nil
        lastSent = nil
        active = false
        status = "Sync off"
    }

    func publish(_ snapshot: SyncSnapshot) {
        guard browser != nil else { return }
        pending = snapshot
        deliverPending()
    }

    func dropPending() {
        pending = nil
        lastAttempted = nil
    }

    func publishPhoneUsage(_ capture: PhoneUsageTransfer) {
        guard browser != nil else { return }
        pendingPhoneUsage = capture
        deliverPhoneUsage()
    }

    private func deliverPhoneUsage() {
        guard let capture = pendingPhoneUsage, let peer, let session, let secret,
              session.connectedPeers.contains(peer) else { return }
        let refreshed = PhoneUsageTransfer(device: capture.device, sent: .now, events: capture.events)
        guard let data = try? secret.seal(.phoneUsage(refreshed)), data.count < HealthTransfer.limit else { return }
        try? session.send(data, toPeers: [peer], with: .reliable)
    }

    func publishWorkspace(_ value: WorkspaceSync) {
        guard active else { return }
        workspace = value
        deliverWorkspace()
    }

    #if os(macOS)
    private func startHealthListener(_ pairing: PairingCode) {
        guard let listener = try? NWListener(using: .tcp) else { return }
        lastReceiverStart = .now
        healthListener?.cancel()
        listener.service = NWListener.Service(name: pairing.discoveryID, type: HealthTransfer.service)
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            if case .failed = state {
                listener?.cancel()
                Task { @MainActor in
                    if self?.healthListener === listener { self?.healthListener = nil }
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak connection] in connection?.cancel() }
            HealthTransfer.read(connection) { [weak self] body in
                Task { @MainActor in
                    guard let self, self.secret?.discoveryID == pairing.discoveryID,
                          let body, let packet = try? pairing.open(body) else { connection.cancel(); return }
                    let timestamp: Date
                    switch packet {
                    case .snapshot(let snapshot):
                        guard snapshot.replacingFrom != nil, snapshot.days.count <= 2, snapshot.hours.count <= 25,
                              abs(snapshot.updated.timeIntervalSinceNow) < 300 else { connection.cancel(); return }
                        self.acceptSnapshot(snapshot)
                        timestamp = snapshot.updated
                    case .phoneUsage(let capture):
                        guard abs(capture.sent.timeIntervalSinceNow) < 300, capture.events.count <= 2_400,
                              let receive = self.onPhoneUsage else { connection.cancel(); return }
                        receive(capture)
                        timestamp = capture.sent
                    default:
                        connection.cancel()
                        return
                    }
                    self.lastIncomingTransfer = .now
                    guard let receipt = try? pairing.seal(.receipt(timestamp)) else { connection.cancel(); return }
                    HealthTransfer.write(receipt, to: connection) { _ in connection.cancel() }
                }
            }
        }
        healthListener = listener
        listener.start(queue: .main)
    }
    #endif

    #if os(iOS) || DAYMARK_CHECK_HEALTH
    static func sendPhoneUsage(_ capture: PhoneUsageTransfer) async {
        guard let pairing = SyncKeychain.load(),
              let packet = try? pairing.seal(.phoneUsage(capture)), packet.count < HealthTransfer.limit else { return }
        let sender = HealthBackgroundSender(pairing: pairing, packet: packet, timestamp: capture.sent)
        _ = await withTaskCancellationHandler {
            await sender.send()
        } onCancel: {
            Task { @MainActor in sender.finish(false) }
        }
    }

    func publishBackground(_ snapshot: SyncSnapshot) async {
        guard let pairing = secret ?? SyncKeychain.load(),
              let packet = try? pairing.seal(.snapshot(snapshot)), packet.count < HealthTransfer.limit else { return }
        let sender = HealthBackgroundSender(pairing: pairing, packet: packet, timestamp: snapshot.updated)
        let sent = await withTaskCancellationHandler {
            await sender.send()
        } onCancel: {
            Task { @MainActor in sender.finish(false) }
        }
        if sent {
            lastSent = snapshot.updated
            recordMacSync()
            status = "Mac received a background Health update"
        }
    }
    #endif

    private func acceptSnapshot(_ snapshot: SyncSnapshot) {
        if lastReceived.map({ snapshot.updated > $0 }) ?? true {
            lastReceived = snapshot.updated
            status = "Health summary received"
            onSnapshot?(snapshot)
        }
    }

    private func deliverWorkspace() {
        guard let workspace, let peer, let session, let secret, session.connectedPeers.contains(peer) else { return }
        do {
            let message = try secret.seal(.workspace(workspace))
            guard message.count < 8_000_000 else {
                status = "Workspace is too large to sync"
                return
            }
            try session.send(message, toPeers: [peer], with: .reliable)
        } catch { status = "Couldn’t send workspace data" }
    }

    private func deliverPending() {
        guard let pending, let peer, let session, let secret,
              session.connectedPeers.contains(peer) else { return }
        do {
            try session.send(secret.seal(.snapshot(pending)), toPeers: [peer], with: .reliable)
            lastAttempted = pending.updated
            status = "Sending health summary"
        } catch {
            status = "Couldn’t send. Try Send now."
        }
    }

    private func received(_ data: Data, from peer: MCPeerID, on session: MCSession) {
        guard self.session === session, data.count < 8_000_000,
              let packet = try? secret?.open(data) else { return }
        switch packet {
        case .snapshot(let snapshot):
            guard advertiser != nil, snapshot.days.count <= 366, snapshot.hours.count <= 25,
                  snapshot.updated.timeIntervalSinceNow < 300 else { return }
            acceptSnapshot(snapshot)
            if let receipt = try? secret?.seal(.receipt(snapshot.updated)) {
                try? session.send(receipt, toPeers: [peer], with: .reliable)
            }
        case .workspace(let value):
            guard self.peer == peer, value.sent.timeIntervalSinceNow < 300,
                  receivedWorkspaceAt.map({ value.sent > $0 }) ?? true else { return }
            receivedWorkspaceAt = value.sent
            recordMacSync()
            status = "Workspace synced"
            onWorkspace?(value)
        case .phoneUsage(let capture):
            guard advertiser != nil, self.peer == peer,
                  abs(capture.sent.timeIntervalSinceNow) < 300, capture.events.count <= 2_400 else { return }
            onPhoneUsage?(capture)
        case .invitation:
            return
        case .receipt(let updated):
            guard browser != nil, self.peer == peer, updated == lastAttempted else { return }
            lastSent = updated
            recordMacSync()
            status = "Mac is up to date"
        }
    }

    private func invite(_ peer: MCPeerID) {
        guard let browser, let session, candidate == peer, self.peer == nil,
              let context = try? secret?.seal(.invitation(.now)) else { return }
        browser.invitePeer(peer, to: session, withContext: context, timeout: 12)
    }
}

private enum HealthTransfer {
    static let service = "_daymark-health._tcp"
    static let limit = 1_000_000

    static func read(_ connection: NWConnection, completion: @escaping @Sendable (Data?) -> Void) {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { header, _, _, error in
            guard error == nil, let header, header.count == 4 else { completion(nil); return }
            let count = header.reduce(0) { ($0 << 8) | Int($1) }
            guard count > 0, count < limit else { completion(nil); return }
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { body, _, _, error in
                completion(error == nil && body?.count == count ? body : nil)
            }
        }
    }

    static func write(_ data: Data, to connection: NWConnection, completion: @escaping @Sendable (Bool) -> Void) {
        var frame = withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) }
        frame.append(data)
        connection.send(content: frame, completion: .contentProcessed { completion($0 == nil) })
    }
}

#if os(iOS) || DAYMARK_CHECK_HEALTH
@MainActor
private final class HealthBackgroundSender {
    private let pairing: PairingCode
    private let packet: Data
    private let timestamp: Date
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var continuation: CheckedContinuation<Bool, Never>?
    private var timeout: Task<Void, Never>?

    init(pairing: PairingCode, packet: Data, timestamp: Date) {
        self.pairing = pairing
        self.packet = packet
        self.timestamp = timestamp
    }

    func send() async -> Bool {
        guard !Task.isCancelled else { return false }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            let browser = NWBrowser(for: .bonjour(type: HealthTransfer.service, domain: nil), using: .tcp)
            self.browser = browser
            browser.stateUpdateHandler = { [weak self] state in
                if case .failed = state { Task { @MainActor in self?.finish(false) } }
            }
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                Task { @MainActor in
                    guard let self, self.connection == nil, self.continuation != nil,
                          let endpoint = results.first(where: {
                              if case .service(let name, _, _, _) = $0.endpoint { return name == self.pairing.discoveryID }
                              return false
                          })?.endpoint else { return }
                    self.connect(endpoint)
                }
            }
            browser.start(queue: .main)
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                self?.finish(false)
            }
        }
    }

    private func connect(_ endpoint: NWEndpoint) {
        let connection = NWConnection(to: endpoint, using: .tcp)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .ready: self.transmit(connection)
                case .failed, .cancelled: self.finish(false)
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }

    private func transmit(_ connection: NWConnection) {
        HealthTransfer.write(packet, to: connection) { [weak self] written in
            guard written else { Task { @MainActor in self?.finish(false) }; return }
            HealthTransfer.read(connection) { [weak self] data in
                Task { @MainActor in
                    guard let self, let data, let reply = try? self.pairing.open(data),
                          case .receipt(let date) = reply else { self?.finish(false); return }
                    self.finish(date == self.timestamp)
                }
            }
        }
    }

    func finish(_ sent: Bool) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        timeout = nil
        browser?.cancel()
        connection?.cancel()
        browser = nil
        connection = nil
        continuation.resume(returning: sent)
    }
}
#endif

extension NearbySync: MCNearbyServiceAdvertiserDelegate {
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID,
                                withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        Task { @MainActor in
            guard self.advertiser === advertiser, let session = self.session,
                  let context, context.count < 1024, let packet = try? self.secret?.open(context),
                  case .invitation(let date) = packet, abs(date.timeIntervalSinceNow) < 60 else {
                invitationHandler(false, nil)
                return
            }
            invitationHandler(true, session)
        }
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: any Error) {
        Task { @MainActor in
            guard self.advertiser === advertiser else { return }
            self.status = "Couldn’t start discovery. Check Local Network permissions."
        }
    }
}

extension NearbySync: MCNearbyServiceBrowserDelegate {
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        let identifier = info?["pair"]
        Task { @MainActor in
            guard self.browser === browser, identifier == self.secret?.discoveryID, self.candidate == nil else { return }
            self.candidate = peerID
            self.invite(peerID)
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        Task { @MainActor in
            if self.browser === browser, self.candidate == peerID { self.candidate = nil }
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: any Error) {
        Task { @MainActor in
            guard self.browser === browser else { return }
            self.status = "Couldn’t find devices. Check Local Network permissions."
        }
    }
}

extension NearbySync: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in
            guard self.session === session else { return }
            switch state {
            case .connected:
                self.peer = peerID
                self.status = self.browser == nil ? "iPhone connected" : "Mac connected"
                if let onConnect = self.onConnect { onConnect() } else { self.deliverWorkspace() }
                self.deliverPending()
                self.deliverPhoneUsage()
            case .notConnected:
                if self.peer == peerID { self.peer = nil }
                self.status = self.browser == nil ? "Waiting for your iPhone" : "Waiting for your Mac"
                try? await Task.sleep(for: .seconds(3))
                if self.session === session, self.candidate == peerID { self.invite(peerID) }
            default: break
            }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        Task { @MainActor in self.received(data, from: peerID, on: session) }
    }

    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {
        stream.close()
    }

    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {
        progress.cancel()
    }

    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID,
                             at localURL: URL?, withError error: (any Error)?) {}
}
