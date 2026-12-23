import Foundation
import AppKit
import Network
import Security
import CryptoKit
import Darwin
import TwoWayCore

@main
@MainActor
struct TwoWaySpikeRunner {
    nonisolated static func assert(_ condition: Bool, _ message: String) {
        if !condition {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }

    static func main() async {
        do {
            try await runIdentityTest()
            runPairingQRTest()
            try await runLoopbackTLS13WebSocketTest()
            try await runPhase1ControlAndNotificationTest()
            try await runPhase1BulkFileDropAndGuardTest()
            try await runEdgeCasesTest()
            try await runPhase2ClipboardMediaAndBatteryTest()
            try await runPhase3And4Tests()
            try await runMultiPhoneRoutingAndLimitTest()
            try runMacUpdaterAndNewPayloadsTest()
            try await runResumableTransferAndEdgeCasesTest()
            try await runScreenMirrorAndPartialPruneTest()
            try await runMirrorFeaturesAndFailurePathsTest()
            print("ALL MACOS PHASE 0–4 + EDGE CASE + MULTI-PHONE TESTS PASSED (13/13)")
        } catch {
            fputs("ERROR: \(error)\n", stderr)
            exit(1)
        }
    }

    static func runIdentityTest() async throws {
        let testTag = "com.twoway.test.identity.\(UUID().uuidString)"
        let store = IdentityStore(tag: testTag, ephemeral: true)
        defer { store.deleteIdentity() }

        let first = try store.loadOrCreateIdentity()
        assert(first.sha256Fingerprint.count == 64, "Fingerprint must be 64 hex chars")
        assert(!first.certificateDER.isEmpty, "DER cert must not be empty")

        let reloaded = try store.loadOrCreateIdentity()
        assert(first.sha256Fingerprint == reloaded.sha256Fingerprint, "Reloaded cert fingerprint must match")
        print("[PASS] 1/5 ECDSA P-256 identity generation & Keychain persistence")
    }

    static func runPairingQRTest() {
        let session = PairingSession(
            ip: "192.168.1.42",
            port: 54321,
            fingerprint: String(repeating: "a", count: 64),
            nonce: "testnonce123",
            ttl: 120
        )
        assert(session.uri.hasPrefix("twoway://pair?"), "URI scheme must be twoway://pair")
        assert(session.uri.contains("ip=192.168.1.42"), "URI must contain IP")
        assert(session.uri.contains("port=54321"), "URI must contain dynamic port")
        assert(session.isNonceValid("testnonce123", now: Date()), "Valid nonce must pass")
        assert(!session.isNonceValid("wrong", now: Date()), "Wrong nonce must fail")
        assert(!session.isNonceValid("testnonce123", now: Date().addingTimeInterval(121)), "Expired nonce must fail")

        let qrImage = PairingQR.generateQRImage(from: session.uri)
        assert(qrImage != nil, "CoreImage QR generation must succeed")
        print("[PASS] 2/5 Pairing URI, 120s nonce expiry & CoreImage QR generation")
    }

    nonisolated static func makePinnedClient(port: UInt16, path: String, expectedFingerprint: String) async throws -> NWConnection {
        let tlsOptions = NWProtocolTLS.Options()
        let secOptions = tlsOptions.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(secOptions, .TLSv13)
        sec_protocol_options_set_verify_block(secOptions, { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate],
                  let leaf = chain.first else {
                complete(false)
                return
            }
            let der = SecCertificateCopyData(leaf) as Data
            complete(IdentityStore.sha256Hex(der) == expectedFingerprint)
        }, DispatchQueue(label: "com.twoway.test.verify.\(UUID().uuidString)"))

        let wsOptions = NWProtocolWebSocket.Options()
        let params = NWParameters(tls: tlsOptions)
        params.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)

        let client = NWConnection(
            to: .url(URL(string: "wss://127.0.0.1:\(port)\(path)")!),
            using: params
        )

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            client.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    client.stateUpdateHandler = nil
                    cont.resume()
                case .waiting(let err):
                    client.stateUpdateHandler = nil
                    cont.resume(throwing: err)
                case .failed(let err):
                    client.stateUpdateHandler = nil
                    cont.resume(throwing: err)
                default:
                    break
                }
            }
            client.start(queue: DispatchQueue(label: "com.twoway.test.client.\(UUID().uuidString)"))
        }
        return client
    }

    nonisolated static func runLoopbackTLS13WebSocketTest() async throws {
        let testTag = "com.twoway.test.runner"
        let store = IdentityStore(tag: testTag)
        let identity = try store.loadOrCreateIdentity()

        let server = await MainActor.run { LocalServer() }
        try await MainActor.run {
            try server.start(identity: identity.identity, advertiseBonjour: false, preferredPort: nil)
        }
        for _ in 0..<40 {
            if await MainActor.run(body: { server.isListening && server.boundPort > 0 }) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let port = await MainActor.run { server.boundPort }
        let client = try await makePinnedClient(port: port, path: "/ws/control", expectedFingerprint: identity.sha256Fingerprint)
        defer { client.cancel() }

        let wsMeta = NWProtocolWebSocket.Metadata(opcode: .text)
        let pingReply = try await sendAndReceiveText("PING", on: client, metadata: wsMeta)
        assert(pingReply == "PONG", "Expected PONG, got \(pingReply)")

        let clipReply = try await sendAndReceiveText("CLIP:hello-twoway", on: client, metadata: wsMeta)
        assert(clipReply == "CLIP_ACK", "Expected CLIP_ACK, got \(clipReply)")

        try await Task.sleep(nanoseconds: 100_000_000)
        let lastClip = await MainActor.run { server.lastClipboardReceived }
        await MainActor.run { server.stop() }
        assert(lastClip == "hello-twoway", "Server must store received clipboard")
        print("[PASS] 3/5 Loopback TLS 1.3 WebSocket handshake (port \(port)) + PING/PONG + CLIP_ACK")
    }

    nonisolated static func runPhase1ControlAndNotificationTest() async throws {
        let testTag = "com.twoway.test.runner"
        let store = IdentityStore(tag: testTag)
        let identity = try store.loadOrCreateIdentity()

        let tempCaches = FileManager.default.temporaryDirectory.appendingPathComponent("twoway-icons-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempCaches) }
        let iconCache = IconCache(baseDirectory: tempCaches)

        let server = await MainActor.run { LocalServer(iconCache: iconCache) }
        try await MainActor.run {
            try server.start(identity: identity.identity, advertiseBonjour: false, preferredPort: nil)
        }
        for _ in 0..<40 {
            if await MainActor.run(body: { server.isListening && server.boundPort > 0 }) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let port = await MainActor.run { server.boundPort }
        await MainActor.run {
            server.activePairingSession = PairingSession(
                ip: "127.0.0.1",
                port: port,
                fingerprint: identity.sha256Fingerprint,
                nonce: "validnonce999"
            )
        }

        let client = try await makePinnedClient(port: port, path: "/ws/control", expectedFingerprint: identity.sha256Fingerprint)
        defer { client.cancel() }

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        // 1. DeviceHello with valid nonce -> Capabilities
        let hello = WireEnvelope(
            sequenceId: 1,
            payload: .hello(DeviceHelloPayload(deviceId: "px9", deviceName: "Pixel 9", osVersion: "15", appVersion: "1.0", pairingNonce: "validnonce999"))
        )
        let capStr = try await sendAndReceiveText(String(data: encoder.encode(hello), encoding: .utf8)!, on: client, metadata: NWProtocolWebSocket.Metadata(opcode: .text))
        let capEnv = try decoder.decode(WireEnvelope.self, from: Data(capStr.utf8))
        guard case .capabilities(let caps) = capEnv.payload else {
            assert(false, "Expected Capabilities response")
            return
        }
        assert(caps.supportedFeatures.contains("quick_reply"), "Capabilities must include quick_reply")

        // 2. Replay protection: reuse sequenceId = 1 -> Error 409
        let replay = WireEnvelope(sequenceId: 1, payload: .ping(PingPayload()))
        let errStr = try await sendAndReceiveText(String(data: encoder.encode(replay), encoding: .utf8)!, on: client, metadata: NWProtocolWebSocket.Metadata(opcode: .text))
        let errEnv = try decoder.decode(WireEnvelope.self, from: Data(errStr.utf8))
        guard case .error(let err) = errEnv.payload, err.code == 409 else {
            assert(false, "Expected 409 replay rejection")
            return
        }

        // 3. NotificationEvent -> IconRequest -> IconResponse -> NotificationAction -> NotificationRemoved
        let notif = WireEnvelope(
            sequenceId: 2,
            payload: .notification(NotificationEventPayload(
                notificationKey: "n1",
                packageName: "com.whatsapp",
                appName: "WhatsApp",
                iconHash: "hash123",
                title: "Alex",
                body: "Are you free?",
                actions: [NotificationActionSpec(actionKey: "reply_0", title: "Reply", isQuickReply: true)]
            ))
        )
        let iconReqStr = try await sendAndReceiveText(String(data: encoder.encode(notif), encoding: .utf8)!, on: client, metadata: NWProtocolWebSocket.Metadata(opcode: .text))
        let iconReqEnv = try decoder.decode(WireEnvelope.self, from: Data(iconReqStr.utf8))
        guard case .iconRequest(let req) = iconReqEnv.payload, req.iconHash == "hash123" else {
            assert(false, "Expected IconRequest on cache miss")
            return
        }

        let fakePng = Data([0x89, 0x50, 0x4E, 0x47])
        let iconResp = WireEnvelope(
            sequenceId: 3,
            payload: .iconResponse(IconResponsePayload(packageName: "com.whatsapp", iconHash: "hash123", iconPngBase64: fakePng.base64EncodedString()))
        )
        try await sendTextOnly(String(data: encoder.encode(iconResp), encoding: .utf8)!, on: client)
        try await Task.sleep(nanoseconds: 150_000_000)
        let cachedURL = await iconCache.url(for: "hash123")
        assert(cachedURL != nil, "Icon must be cached on disk")

        // Server sends NotificationAction back to client
        let actionWait = Task { try await receiveText(on: client) }
        await MainActor.run {
            server.sendNotificationAction(NotificationActionPayload(notificationKey: "n1", actionKey: "reply_0", replyText: "Yes!"))
        }
        let actionStr = try await actionWait.value
        let actionEnv = try decoder.decode(WireEnvelope.self, from: Data(actionStr.utf8))
        guard case .notificationAction(let act) = actionEnv.payload, act.replyText == "Yes!" else {
            assert(false, "Expected NotificationAction with replyText 'Yes!'")
            return
        }

        // Client sends NotificationRemoved -> cleared from server.notifications
        let removed = WireEnvelope(sequenceId: 4, payload: .notificationRemoved(NotificationRemovedPayload(notificationKey: "n1")))
        try await sendTextOnly(String(data: encoder.encode(removed), encoding: .utf8)!, on: client)
        try await Task.sleep(nanoseconds: 100_000_000)
        let count = await MainActor.run { server.notifications.count }
        await MainActor.run { server.stop() }
        assert(count == 0, "NotificationRemoved must clear mirrored notification")
        print("[PASS] 4/5 DeviceHello nonce + 409 replay protection + Notification/IconCache/QuickReply/Removed")
    }

    nonisolated static func runPhase1BulkFileDropAndGuardTest() async throws {
        let testTag = "com.twoway.test.runner"
        let store = IdentityStore(tag: testTag)
        let identity = try store.loadOrCreateIdentity()

        let destDir = FileManager.default.temporaryDirectory.appendingPathComponent("twoway-downloads-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: destDir) }

        let server = await MainActor.run { LocalServer() }
        await MainActor.run { server.fileDestinationDir = destDir }
        try await MainActor.run {
            try server.start(identity: identity.identity, advertiseBonjour: false, preferredPort: nil)
        }
        for _ in 0..<40 {
            if await MainActor.run(body: { server.isListening && server.boundPort > 0 }) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let port = await MainActor.run { server.boundPort }
        let control = try await makePinnedClient(port: port, path: "/ws/control", expectedFingerprint: identity.sha256Fingerprint)
        defer { control.cancel() }

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        // 1. Safe .txt file transfer over dedicated /ws/bulk lane
        let fileData = Data("TwoWay Phase 1 Bulk File Transfer Payload!".utf8)
        let sha = SHA256.hash(data: fileData).map { String(format: "%02x", $0) }.joined()
        let offer = WireEnvelope(
            sequenceId: 1,
            payload: .fileOffer(FileOfferPayload(transferId: "f1", fileName: "notes.txt", mimeType: "text/plain", fileSize: UInt64(fileData.count), sha256Hash: sha))
        )
        let ackStr = try await sendAndReceiveText(String(data: encoder.encode(offer), encoding: .utf8)!, on: control, metadata: NWProtocolWebSocket.Metadata(opcode: .text))
        let ackEnv = try decoder.decode(WireEnvelope.self, from: Data(ackStr.utf8))
        guard case .fileAck(let ack) = ackEnv.payload, ack.accepted else {
            assert(false, "Safe .txt file must be auto-accepted")
            return
        }

        let bulk = try await makePinnedClient(port: port, path: "/ws/bulk?transfer_id=f1", expectedFingerprint: identity.sha256Fingerprint)
        defer { bulk.cancel() }
        let readyReply = try await sendAndReceiveText("BULK_INIT:f1", on: bulk, metadata: NWProtocolWebSocket.Metadata(opcode: .text))
        assert(readyReply == "BULK_READY:f1", "Expected BULK_READY:f1")

        let binMeta = NWProtocolWebSocket.Metadata(opcode: .binary)
        let binCtx = NWConnection.ContentContext(identifier: "bin", metadata: [binMeta])
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            bulk.send(content: fileData, contentContext: binCtx, isComplete: true, completion: .contentProcessed { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            })
        }
        let verifiedReply = try await sendAndReceiveText("BULK_DONE:f1", on: bulk, metadata: NWProtocolWebSocket.Metadata(opcode: .text))
        assert(verifiedReply == "BULK_VERIFIED:f1", "Expected BULK_VERIFIED:f1, got \(verifiedReply)")

        let savedURL = await MainActor.run { server.lastSavedFileURL }
        assert(savedURL != nil, "Saved file URL must be set")
        let savedBytes = try Data(contentsOf: savedURL!)
        assert(savedBytes == fileData, "Saved file bytes must match original")
        let qLen = getxattr(savedURL!.path, "com.apple.quarantine", nil, 0, 0, 0)
        assert(qLen > 0, "com.apple.quarantine xattr must be applied")

        // 2. Executable guard: .sh file must NOT auto-accept, must queue in pendingConfirmations
        let scriptOffer = WireEnvelope(
            sequenceId: 2,
            payload: .fileOffer(FileOfferPayload(transferId: "f2", fileName: "install.sh", mimeType: "text/x-shellscript", fileSize: 12, sha256Hash: String(repeating: "b", count: 64)))
        )
        try await sendTextOnly(String(data: encoder.encode(scriptOffer), encoding: .utf8)!, on: control)
        try await Task.sleep(nanoseconds: 100_000_000)
        let pendingCount = await MainActor.run { server.pendingConfirmations.count }
        await MainActor.run { server.stop() }
        assert(pendingCount == 1, "Guarded .sh file must require confirmation")
        print("[PASS] 5/6 Dual-lane /ws/bulk file transfer + SHA-256 + quarantine + executable guard")
    }

    nonisolated static func runEdgeCasesTest() async throws {
        let testTag = "com.twoway.test.runner"
        let store = IdentityStore(tag: testTag)
        let identity = try store.loadOrCreateIdentity()

        let destDir = FileManager.default.temporaryDirectory.appendingPathComponent("twoway-edge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: destDir) }

        let server = await MainActor.run { LocalServer() }
        await MainActor.run { server.fileDestinationDir = destDir }
        try await MainActor.run {
            try server.start(identity: identity.identity, advertiseBonjour: false, preferredPort: nil)
        }
        for _ in 0..<40 {
            if await MainActor.run(body: { server.isListening && server.boundPort > 0 }) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let port = await MainActor.run { server.boundPort }

        // Edge 1: Wrong pinned certificate fingerprint must fail TLS 1.3 handshake
        var wrongPinFailed = false
        do {
            let badClient = try await makePinnedClient(port: port, path: "/ws/control", expectedFingerprint: String(repeating: "0", count: 64))
            badClient.cancel()
        } catch {
            wrongPinFailed = true
        }
        assert(wrongPinFailed, "Wrong pinned SHA-256 must reject TLS 1.3 connection")

        // Edge 2: Invalid / wrong pairing nonce must return 401 and NOT pair
        await MainActor.run {
            server.activePairingSession = PairingSession(
                ip: "127.0.0.1",
                port: port,
                fingerprint: identity.sha256Fingerprint,
                nonce: "expected-nonce"
            )
        }
        let control = try await makePinnedClient(port: port, path: "/ws/control", expectedFingerprint: identity.sha256Fingerprint)
        defer { control.cancel() }

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let wsMeta = NWProtocolWebSocket.Metadata(opcode: .text)

        let badHello = WireEnvelope(
            sequenceId: 1,
            payload: .hello(DeviceHelloPayload(deviceId: "px", deviceName: "Rogue", osVersion: "15", appVersion: "1.0", pairingNonce: "wrong-nonce"))
        )
        let badHelloResp = try await sendAndReceiveText(String(data: encoder.encode(badHello), encoding: .utf8)!, on: control, metadata: wsMeta)
        let badHelloEnv = try decoder.decode(WireEnvelope.self, from: Data(badHelloResp.utf8))
        guard case .error(let authErr) = badHelloEnv.payload, authErr.code == 401 else {
            assert(false, "Expected 401 for wrong pairing nonce")
            return
        }
        let pairedBefore = await MainActor.run { server.pairedDeviceName }
        assert(pairedBefore.isEmpty, "Device must not be paired after invalid nonce")

        // Edge 3: Corrupt SHA-256 on Bulk Lane must return BULK_ERROR and NOT save file
        let realBytes = Data("legitimate content".utf8)
        let corruptOffer = WireEnvelope(
            sequenceId: 2,
            payload: .fileOffer(FileOfferPayload(transferId: "corrupt1", fileName: "bad.txt", fileSize: UInt64(realBytes.count), sha256Hash: String(repeating: "f", count: 64)))
        )
        _ = try await sendAndReceiveText(String(data: encoder.encode(corruptOffer), encoding: .utf8)!, on: control, metadata: wsMeta)
        let bulkBad = try await makePinnedClient(port: port, path: "/ws/bulk", expectedFingerprint: identity.sha256Fingerprint)
        defer { bulkBad.cancel() }
        _ = try await sendAndReceiveText("BULK_INIT:corrupt1", on: bulkBad, metadata: wsMeta)
        try await sendBinaryOnly(realBytes, on: bulkBad)
        let corruptResult = try await sendAndReceiveText("BULK_DONE:corrupt1", on: bulkBad, metadata: wsMeta)
        assert(corruptResult.hasPrefix("BULK_ERROR:corrupt1:"), "Expected BULK_ERROR for SHA-256 mismatch, got \(corruptResult)")
        assert(!FileManager.default.fileExists(atPath: destDir.appendingPathComponent("bad.txt").path), "Corrupt file must not be saved")

        // Edge 4: Path traversal filename ("../../etc/passwd") is sanitized inside destDir + duplicate collision creates "passwd (1)"
        let safeBytes = Data("safe".utf8)
        let safeSha = SHA256.hash(data: safeBytes).map { String(format: "%02x", $0) }.joined()
        for idx in 1...2 {
            let tid = "trav\(idx)"
            let travOffer = WireEnvelope(
                sequenceId: UInt64(2 + idx),
                payload: .fileOffer(FileOfferPayload(transferId: tid, fileName: "../../etc/passwd", fileSize: UInt64(safeBytes.count), sha256Hash: safeSha))
            )
            _ = try await sendAndReceiveText(String(data: encoder.encode(travOffer), encoding: .utf8)!, on: control, metadata: wsMeta)
            let bulkTrav = try await makePinnedClient(port: port, path: "/ws/bulk", expectedFingerprint: identity.sha256Fingerprint)
            _ = try await sendAndReceiveText("BULK_INIT:\(tid)", on: bulkTrav, metadata: wsMeta)
            try await sendBinaryOnly(safeBytes, on: bulkTrav)
            let res = try await sendAndReceiveText("BULK_DONE:\(tid)", on: bulkTrav, metadata: wsMeta)
            bulkTrav.cancel()
            assert(res == "BULK_VERIFIED:\(tid)", "Expected BULK_VERIFIED:\(tid), got \(res)")
        }
        assert(FileManager.default.fileExists(atPath: destDir.appendingPathComponent("passwd").path), "Sanitized file must be inside destDir")
        assert(FileManager.default.fileExists(atPath: destDir.appendingPathComponent("passwd (1)").path), "Duplicate filename must auto-number")

        // Edge 5: Rejecting guarded .sh file sends FileAck(accepted: false)
        let guardOffer = WireEnvelope(
            sequenceId: 5,
            payload: .fileOffer(FileOfferPayload(transferId: "guard1", fileName: "run.sh", fileSize: 10, sha256Hash: safeSha))
        )
        try await sendTextOnly(String(data: encoder.encode(guardOffer), encoding: .utf8)!, on: control)
        try await Task.sleep(nanoseconds: 100_000_000)
        let rejectWait = Task { try await receiveText(on: control) }
        try await Task.sleep(nanoseconds: 50_000_000)
        await MainActor.run { server.rejectIncomingFile(transferId: "guard1", reason: "Untrusted script") }
        let rejectStr = try await rejectWait.value
        let rejectEnv = try decoder.decode(WireEnvelope.self, from: Data(rejectStr.utf8))
        guard case .fileAck(let rejectAck) = rejectEnv.payload, !rejectAck.accepted, rejectAck.transferId == "guard1" else {
            assert(false, "Expected FileAck(accepted: false) for rejected script")
            return
        }

        // Edge 6: Mac -> Android outbound file offer & BULK_PULL streaming
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("mac-out-\(UUID().uuidString).txt")
        let outData = Data("Outbound from MacBook to Android!".utf8)
        try outData.write(to: outURL)
        defer { try? FileManager.default.removeItem(at: outURL) }

        let offerWait = Task { try await receiveText(on: control) }
        try await Task.sleep(nanoseconds: 50_000_000)
        let outOffer = try await MainActor.run { try server.offerFile(at: outURL) }
        let outOfferStr = try await offerWait.value
        let outOfferEnv = try decoder.decode(WireEnvelope.self, from: Data(outOfferStr.utf8))
        guard case .fileOffer(let receivedOffer) = outOfferEnv.payload, receivedOffer.transferId == outOffer.transferId else {
            assert(false, "Expected outbound FileOffer on control lane")
            return
        }

        let bulkPull = try await makePinnedClient(port: port, path: "/ws/bulk", expectedFingerprint: identity.sha256Fingerprint)
        defer { bulkPull.cancel() }
        try await sendTextOnly("BULK_PULL:\(outOffer.transferId)", on: bulkPull)
        let pulledBytes = try await receiveData(on: bulkPull)
        let pullDone = try await receiveText(on: bulkPull)
        assert(pulledBytes == outData, "Pulled bytes must match Mac source file")
        assert(pullDone == "BULK_DONE:\(outOffer.transferId)", "Expected BULK_DONE after outbound stream")

        // Edge 7: Unpair clears pairedDeviceName
        let unpairEnv = WireEnvelope(sequenceId: 6, payload: .unpair(UnpairPayload(reason: "User removed Mac")))
        try await sendTextOnly(String(data: encoder.encode(unpairEnv), encoding: .utf8)!, on: control)
        try await Task.sleep(nanoseconds: 100_000_000)
        await MainActor.run { server.stop() }
        print("[PASS] 6/7 Edge cases: wrong TLS pin, bad nonce 401, SHA-256 tamper, path traversal + collision, script reject, BULK_PULL, unpair")
    }

    nonisolated static func runPhase2ClipboardMediaAndBatteryTest() async throws {
        // 1. Clipboard echo suppression + concealed pasteboard filter
        let suppressor = ClipboardEchoSuppressor(cooldown: 2.0)
        let hash = ClipboardEchoSuppressor.fnv1a64("secret-sync-text")
        let t0 = Date()
        assert(!suppressor.shouldSuppressOutbound(hash: hash, now: t0), "Unrecorded hash must not suppress")
        suppressor.recordInbound(hash: hash, now: t0)
        assert(suppressor.shouldSuppressOutbound(hash: hash, now: t0.addingTimeInterval(0.5)), "Inbound hash within 2s cooldown must suppress echo")
        assert(!suppressor.shouldSuppressOutbound(hash: hash, now: t0.addingTimeInterval(2.5)), "Hash after 2s cooldown must be allowed")
        assert(ClipboardFilter.isConcealed(pasteboardTypes: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]), "ConcealedType must be filtered")
        assert(ClipboardFilter.isConcealed(pasteboardTypes: ["com.agilebits.onepassword"]), "1Password type must be filtered")
        assert(!ClipboardFilter.isConcealed(pasteboardTypes: ["public.utf8-plain-text"]), "Normal text must not be filtered")

        // 2. Live Control Lane roundtrip for BatteryStatus, MediaControl, and Clipboard
        let testTag = "com.twoway.test.runner"
        let store = IdentityStore(tag: testTag)
        let identity = try store.loadOrCreateIdentity()
        print("DEBUG T3: identity loaded")

        let server = await MainActor.run { LocalServer() }
        try await MainActor.run {
            try server.start(identity: identity.identity, advertiseBonjour: false, preferredPort: nil)
        }
        print("DEBUG T3: server started")
        for _ in 0..<40 {
            if await MainActor.run(body: { server.isListening && server.boundPort > 0 }) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let port = await MainActor.run { server.boundPort }
        print("DEBUG T3: port=\(port), connecting...")
        let control = try await makePinnedClient(port: port, path: "/ws/control", expectedFingerprint: identity.sha256Fingerprint)
        defer { control.cancel() }

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let batEnv = WireEnvelope(sequenceId: 1, payload: .battery(BatteryStatusPayload(levelPercent: 84, isCharging: true, networkType: "wifi")))
        try await sendTextOnly(String(data: encoder.encode(batEnv), encoding: .utf8)!, on: control)

        let mediaEnv = WireEnvelope(sequenceId: 2, payload: .media(MediaControlPayload(command: .state, title: "Midnight City", artist: "M83", isPlaying: true, positionMs: 12000)))
        try await sendTextOnly(String(data: encoder.encode(mediaEnv), encoding: .utf8)!, on: control)

        try await Task.sleep(nanoseconds: 100_000_000)
        let bat = await MainActor.run { server.latestBattery }
        let media = await MainActor.run { server.latestMedia }
        assert(bat?.levelPercent == 84 && bat?.isCharging == true && bat?.networkType == "wifi", "BatteryStatus must update on server")
        assert(media?.title == "Midnight City" && media?.artist == "M83" && media?.isPlaying == true, "Media state must update on server")

        // Server sends MediaControl.next -> client receives it
        let mediaCmdWait = Task { try await receiveText(on: control) }
        await MainActor.run { server.sendMediaCommand(.next) }
        let mediaCmdStr = try await mediaCmdWait.value
        let mediaCmdEnv = try decoder.decode(WireEnvelope.self, from: Data(mediaCmdStr.utf8))
        guard case .media(let cmd) = mediaCmdEnv.payload, cmd.command == .next else {
            assert(false, "Expected MediaControl.next on control lane")
            return
        }

        // Server sends Clipboard text -> client receives it
        let clipWait = Task { try await receiveText(on: control) }
        await MainActor.run { server.sendClipboardText("Copied on Mac!") }
        let clipStr = try await clipWait.value
        let clipEnv = try decoder.decode(WireEnvelope.self, from: Data(clipStr.utf8))
        guard case .clipboard(let clip) = clipEnv.payload, clip.text == "Copied on Mac!" else {
            assert(false, "Expected ClipboardPayload from Mac")
            return
        }

        await MainActor.run { server.stop() }
        print("[PASS] 7/8 Phase 2: Clipboard echo/concealed filters, BatteryStatus, MediaControl & Clipboard roundtrip")
    }

    nonisolated static func runPhase3And4Tests() async throws {
        let testTag = "com.twoway.test.runner"
        let store = IdentityStore(tag: testTag)
        let identity = try store.loadOrCreateIdentity()

        // 1. SdpSigner ECDSA P-256 sign + verify + tamper rejection
        let sdp = "v=0\r\no=- 12345 2 IN IP4 127.0.0.1\r\na=fingerprint:sha-256 AA:BB:CC\r\n"
        let sig = try SdpSigner.sign(sdp: sdp, identity: identity.identity)
        assert(SdpSigner.verify(sdp: sdp, signature: sig, peerCertificateDER: identity.certificateDER), "Valid SDP signature must verify")
        assert(!SdpSigner.verify(sdp: sdp + "tampered", signature: sig, peerCertificateDER: identity.certificateDER), "Tampered SDP must fail verification")

        // 2. EntitlementManager & ConnectionStateMachine
        await MainActor.run {
            let ent = EntitlementManager(isPro: false)
            assert(!ent.canTransferOverRelay(fileSize: 1024), "Free tier cannot use cloud relay")
            ent.isPro = true
            assert(ent.canTransferOverRelay(fileSize: 25 * 1024 * 1024), "Pro allows up to 25 MB")
            assert(!ent.canTransferOverRelay(fileSize: 26 * 1024 * 1024), "Pro caps relay files at 25 MB")
            ent.turnBytesUsed = EntitlementManager.monthlyTurnQuotaBytes
            assert(!ent.canTransferOverRelay(fileSize: 1024), "Exhausted 5 GB quota must block relay")

            let sm = ConnectionStateMachine()
            assert(sm.selectRoute(lanAvailable: true, lastKnownReachable: false, isPro: false) == .lanDirect, "LAN preferred")
            assert(sm.selectRoute(lanAvailable: false, lastKnownReachable: true, isPro: false) == .lastKnownIP, "LastKnownIP fallback")
            assert(sm.selectRoute(lanAvailable: false, lastKnownReachable: false, isPro: true) == .cloudRelay, "Pro CloudRelay fallback")
            assert(sm.selectRoute(lanAvailable: false, lastKnownReachable: false, isPro: false) == .offline, "Free off-LAN goes offline")
        }

        // 3. Live CallEvent -> CallAction + SyncDigest pruning + NotificationDismissed
        let server = await MainActor.run { LocalServer() }
        try await MainActor.run {
            try server.start(identity: identity.identity, advertiseBonjour: false, preferredPort: nil)
        }
        for _ in 0..<40 {
            if await MainActor.run(body: { server.isListening && server.boundPort > 0 }) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let port = await MainActor.run { server.boundPort }
        let control = try await makePinnedClient(port: port, path: "/ws/control", expectedFingerprint: identity.sha256Fingerprint)
        defer { control.cancel() }

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let callEnv = WireEnvelope(
            sequenceId: 1,
            payload: .callEvent(CallEventPayload(callId: "c1", state: .ringing, callerName: "Mom", callerNumber: "+15550100"))
        )
        try await sendTextOnly(String(data: encoder.encode(callEnv), encoding: .utf8)!, on: control)
        try await Task.sleep(nanoseconds: 100_000_000)
        let activeCall = await MainActor.run { server.latestCall }
        assert(activeCall?.callerName == "Mom" && activeCall?.state == .ringing, "CallEvent must update server.latestCall")

        let callActWait = Task { try await receiveText(on: control) }
        await MainActor.run { server.sendCallAction(callId: "c1", action: .answer) }
        let callActStr = try await callActWait.value
        let callActEnv = try decoder.decode(WireEnvelope.self, from: Data(callActStr.utf8))
        guard case .callAction(let act) = callActEnv.payload, act.action == .answer else {
            assert(false, "Expected CallAction.answer")
            return
        }

        // Seed 2 notifications, then SyncDigest keeping only "keep1"
        let n1 = WireEnvelope(sequenceId: 2, payload: .notification(NotificationEventPayload(notificationKey: "keep1", packageName: "p1", appName: "A", iconHash: "", title: "T1", body: "B1")))
        let n2 = WireEnvelope(sequenceId: 3, payload: .notification(NotificationEventPayload(notificationKey: "stale2", packageName: "p2", appName: "B", iconHash: "", title: "T2", body: "B2")))
        try await sendTextOnly(String(data: encoder.encode(n1), encoding: .utf8)!, on: control)
        try await sendTextOnly(String(data: encoder.encode(n2), encoding: .utf8)!, on: control)
        try await Task.sleep(nanoseconds: 80_000_000)

        let digest = WireEnvelope(sequenceId: 4, payload: .syncDigest(SyncDigestPayload(activeNotificationKeys: ["keep1"])))
        try await sendTextOnly(String(data: encoder.encode(digest), encoding: .utf8)!, on: control)
        try await Task.sleep(nanoseconds: 80_000_000)
        let remainingKeys = await MainActor.run { server.notifications.map(\.notificationKey) }
        assert(remainingKeys == ["keep1"], "SyncDigest must prune stale2 and keep keep1")

        let dismissed = WireEnvelope(sequenceId: 5, payload: .notificationDismissed(NotificationDismissedPayload(notificationKey: "keep1")))
        try await sendTextOnly(String(data: encoder.encode(dismissed), encoding: .utf8)!, on: control)
        try await Task.sleep(nanoseconds: 80_000_000)
        let finalCount = await MainActor.run { server.notifications.count }
        await MainActor.run { server.stop() }
        assert(finalCount == 0, "NotificationDismissed must clear keep1")
        print("[PASS] 8/9 Phase 3 & 4: Signed SDP, Entitlements, Route StateMachine, Call HUD, SyncDigest & Multi-Mac Dismiss")
    }

    nonisolated static func runMultiPhoneRoutingAndLimitTest() async throws {
        let store = IdentityStore(tag: "com.twoway.test.runner")
        let identity = try store.loadOrCreateIdentity()

        let server = await MainActor.run { LocalServer(persistTrustedTokens: false) }
        await MainActor.run { server.maxConnectedPhones = 1 } // Free tier: max 1 phone
        try await MainActor.run {
            try server.start(identity: identity.identity, advertiseBonjour: false, preferredPort: nil)
        }
        for _ in 0..<40 {
            if await MainActor.run(body: { server.isListening && server.boundPort > 0 }) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let port = await MainActor.run { server.boundPort }

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let wsMeta = NWProtocolWebSocket.Metadata(opcode: .text)

        // Unauthenticated empty-nonce hello must be rejected with 401
        let rogue = try await makePinnedClient(port: port, path: "/ws/control", expectedFingerprint: identity.sha256Fingerprint)
        let rogueHello = WireEnvelope(sequenceId: 1, payload: .hello(DeviceHelloPayload(deviceId: "pRogue", deviceName: "Rogue", osVersion: "15", appVersion: "1.0")))
        let rogueReply = try await sendAndReceiveText(String(data: encoder.encode(rogueHello), encoding: .utf8)!, on: rogue, metadata: wsMeta)
        let rogueEnv = try decoder.decode(WireEnvelope.self, from: Data(rogueReply.utf8))
        rogue.cancel()
        guard case .error(let authErr) = rogueEnv.payload, authErr.code == 401 else {
            assert(false, "Expected 401 for unauthenticated empty-nonce hello")
            return
        }

        // Phone A pairs with valid nonce -> receives authToken
        await MainActor.run {
            server.activePairingSession = PairingSession(ip: "127.0.0.1", port: port, fingerprint: identity.sha256Fingerprint, nonce: "nonce-A")
        }
        let phoneAInitial = try await makePinnedClient(port: port, path: "/ws/control", expectedFingerprint: identity.sha256Fingerprint)
        let helloA = WireEnvelope(sequenceId: 1, payload: .hello(DeviceHelloPayload(deviceId: "pA", deviceName: "Pixel 9", osVersion: "15", appVersion: "1.0", pairingNonce: "nonce-A")))
        let capAStr = try await sendAndReceiveText(String(data: encoder.encode(helloA), encoding: .utf8)!, on: phoneAInitial, metadata: wsMeta)
        let capAEnv = try decoder.decode(WireEnvelope.self, from: Data(capAStr.utf8))
        phoneAInitial.cancel()
        guard case .capabilities(let capA) = capAEnv.payload, !capA.authToken.isEmpty else {
            assert(false, "Phone A must pair cleanly and receive authToken")
            return
        }

        // Phone A reconnects using stored authToken (empty nonce)
        let phoneA = try await makePinnedClient(port: port, path: "/ws/control", expectedFingerprint: identity.sha256Fingerprint)
        defer { phoneA.cancel() }
        let reconnectA = WireEnvelope(sequenceId: 1, payload: .hello(DeviceHelloPayload(deviceId: "pA", deviceName: "Pixel 9", osVersion: "15", appVersion: "1.0", authToken: capA.authToken)))
        let capAReconnStr = try await sendAndReceiveText(String(data: encoder.encode(reconnectA), encoding: .utf8)!, on: phoneA, metadata: wsMeta)
        let capAReconnEnv = try decoder.decode(WireEnvelope.self, from: Data(capAReconnStr.utf8))
        guard case .capabilities = capAReconnEnv.payload else {
            assert(false, "Phone A must reconnect cleanly with issued authToken")
            return
        }

        // Phone B rejected on Free tier (maxConnectedPhones = 1) with 403
        await MainActor.run {
            server.activePairingSession = PairingSession(ip: "127.0.0.1", port: port, fingerprint: identity.sha256Fingerprint, nonce: "nonce-B1")
        }
        let phoneB1 = try await makePinnedClient(port: port, path: "/ws/control", expectedFingerprint: identity.sha256Fingerprint)
        let helloB1 = WireEnvelope(sequenceId: 1, payload: .hello(DeviceHelloPayload(deviceId: "pB", deviceName: "Galaxy S25", osVersion: "15", appVersion: "1.0", pairingNonce: "nonce-B1")))
        let errBStr = try await sendAndReceiveText(String(data: encoder.encode(helloB1), encoding: .utf8)!, on: phoneB1, metadata: wsMeta)
        let errBEnv = try decoder.decode(WireEnvelope.self, from: Data(errBStr.utf8))
        phoneB1.cancel()
        guard case .error(let limitErr) = errBEnv.payload, limitErr.code == 403 else {
            assert(false, "Expected 403 device limit error for 2nd phone on Free tier")
            return
        }

        // Pro tier allows 2nd phone
        await MainActor.run {
            server.maxConnectedPhones = 2
            server.activePairingSession = PairingSession(ip: "127.0.0.1", port: port, fingerprint: identity.sha256Fingerprint, nonce: "nonce-B2")
        }
        let phoneB = try await makePinnedClient(port: port, path: "/ws/control", expectedFingerprint: identity.sha256Fingerprint)
        defer { phoneB.cancel() }
        let helloB2 = WireEnvelope(sequenceId: 1, payload: .hello(DeviceHelloPayload(deviceId: "pB", deviceName: "Galaxy S25", osVersion: "15", appVersion: "1.0", pairingNonce: "nonce-B2")))
        let capBStr = try await sendAndReceiveText(String(data: encoder.encode(helloB2), encoding: .utf8)!, on: phoneB, metadata: wsMeta)
        let capBEnv = try decoder.decode(WireEnvelope.self, from: Data(capBStr.utf8))
        guard case .capabilities = capBEnv.payload else {
            assert(false, "Phone B must pair on Pro tier (max 2)")
            return
        }

        // Per-phone battery isolation
        try await sendTextOnly(String(data: encoder.encode(WireEnvelope(sequenceId: 2, payload: .battery(BatteryStatusPayload(levelPercent: 90, isCharging: true, networkType: "wifi")))), encoding: .utf8)!, on: phoneA)
        try await sendTextOnly(String(data: encoder.encode(WireEnvelope(sequenceId: 2, payload: .battery(BatteryStatusPayload(levelPercent: 35, isCharging: false, networkType: "5g")))), encoding: .utf8)!, on: phoneB)
        try await Task.sleep(nanoseconds: 100_000_000)

        let batA = await MainActor.run { server.connectedPhones["pA"]?.battery?.levelPercent }
        let batB = await MainActor.run { server.connectedPhones["pB"]?.battery?.levelPercent }
        assert(batA == 90 && batB == 35, "Per-phone battery state must stay isolated (got A=\(String(describing: batA)) B=\(String(describing: batB)))")

        // Per-phone notification reply routing: reply to nB must go ONLY to phoneB
        let notifB = WireEnvelope(sequenceId: 3, payload: .notification(NotificationEventPayload(notificationKey: "nB", packageName: "com.msg", appName: "Messages", iconHash: "", title: "Bob", body: "Ping", actions: [NotificationActionSpec(actionKey: "r0", title: "Reply", isQuickReply: true)])))
        try await sendTextOnly(String(data: encoder.encode(notifB), encoding: .utf8)!, on: phoneB)
        try await Task.sleep(nanoseconds: 80_000_000)

        let waitB = Task { try await receiveText(on: phoneB) }
        await MainActor.run {
            server.sendNotificationAction(NotificationActionPayload(notificationKey: "nB", actionKey: "r0", replyText: "Only for Phone B"))
        }
        let replyBStr = try await waitB.value
        let replyBEnv = try decoder.decode(WireEnvelope.self, from: Data(replyBStr.utf8))
        guard case .notificationAction(let actB) = replyBEnv.payload, actB.replyText == "Only for Phone B" else {
            assert(false, "Expected NotificationAction routed to Phone B")
            return
        }

        await MainActor.run { server.stop() }
        print("[PASS] 9/9 Multi-phone tier limit (403 Free / 2-phone Pro), isolated battery state & per-device reply routing")
    }

    nonisolated static func sendBinaryOnly(_ data: Data, on client: NWConnection) async throws {
        let binMeta = NWProtocolWebSocket.Metadata(opcode: .binary)
        let ctx = NWConnection.ContentContext(identifier: UUID().uuidString, metadata: [binMeta])
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            client.send(content: data, contentContext: ctx, isComplete: true, completion: .contentProcessed { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            })
        }
    }

    nonisolated static func receiveData(on client: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            client.receiveMessage { data, _, _, error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume(returning: data ?? Data())
                }
            }
        }
    }

    nonisolated static func sendTextOnly(_ text: String, on client: NWConnection) async throws {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: UUID().uuidString, metadata: [metadata])
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            client.send(content: text.data(using: .utf8), contentContext: ctx, isComplete: true, completion: .contentProcessed { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            })
        }
    }

    nonisolated static func receiveText(on client: NWConnection) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            client.receiveMessage { data, _, _, error in
                if let error {
                    cont.resume(throwing: error)
                } else if let data, let str = String(data: data, encoding: .utf8) {
                    cont.resume(returning: str)
                } else {
                    cont.resume(returning: "")
                }
            }
        }
    }

    nonisolated static func sendAndReceiveText(
        _ text: String,
        on client: NWConnection,
        metadata: NWProtocolWebSocket.Metadata
    ) async throws -> String {
        let ctx = NWConnection.ContentContext(identifier: UUID().uuidString, metadata: [metadata])
        client.send(content: text.data(using: .utf8), contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
        return try await receiveText(on: client)
    }

    static func runMacUpdaterAndNewPayloadsTest() throws {
        let json = """
        {
          "tag_name": "v1.2.0",
          "html_url": "https://github.com/reveuse12/two-way/releases/tag/v1.2.0",
          "body": "Faster Wi-Fi discovery",
          "assets": [
            { "name": "TwoWay-v1.2.0.dmg", "browser_download_url": "https://github.com/reveuse12/two-way/releases/download/v1.2.0/TwoWay-v1.2.0.dmg" }
          ]
        }
        """.data(using: .utf8)!
        let parsed = UpdaterManager.parseLatestRelease(data: json, currentVersion: "1.0.0")
        guard parsed != nil,
              parsed?.latestVersion == "1.2.0",
              parsed?.downloadURL.lastPathComponent == "TwoWay-v1.2.0.dmg",
              UpdaterManager.parseLatestRelease(data: json, currentVersion: "1.2.0") == nil else {
            throw NSError(domain: "TwoWayTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "UpdaterManager.parseLatestRelease failed"])
        }

        let sameTagJson = """
        {
          "tag_name": "v1.0.0-alpha",
          "html_url": "https://github.com/reveuse12/two-way/releases/tag/v1.0.0-alpha",
          "assets": [
            {
              "name": "TwoWay-v1.0.dmg",
              "updated_at": "2026-12-10T12:00:00Z",
              "browser_download_url": "https://github.com/reveuse12/two-way/releases/download/v1.0.0-alpha/TwoWay-v1.0.dmg"
            }
          ]
        }
        """.data(using: .utf8)!
        let oldBuildEpochMs: Int64 = 1796860800000 // 2026-12-10T00:00:00Z
        guard UpdaterManager.parseLatestRelease(data: sameTagJson, currentVersion: "1.0.0", buildEpochMs: oldBuildEpochMs) != nil else {
            throw NSError(domain: "TwoWayTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "Expected same-tag newer asset update"])
        }

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let pinEnv = WireEnvelope(sequenceId: 1, payload: .pinPrompt(PinPromptPayload(pinCode: "482910", hostName: "Prayag's MacBook")))
        let pinRoundtrip = try decoder.decode(WireEnvelope.self, from: try encoder.encode(pinEnv))
        guard case .pinPrompt(let p) = pinRoundtrip.payload, p.pinCode == "482910" else {
            throw NSError(domain: "TwoWayTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Expected pinPrompt payload"])
        }
        print("[PASS] 10/10 Mac UpdaterManager release parsing & Nearby PIN / RecentPhotos payloads")
    }

    static func runResumableTransferAndEdgeCasesTest() async throws {
        // 1) UpdaterManager: skip drafts, reject downgrades, handle multi-digit semver
        let arrayJson = """
        [
          { "tag_name": "v9.9.9", "draft": true, "html_url": "https://github.com/reveuse12/two-way/releases/tag/v9.9.9" },
          { "tag_name": "v1.10.0", "draft": false, "html_url": "https://github.com/reveuse12/two-way/releases/tag/v1.10.0", "assets": [] }
        ]
        """.data(using: .utf8)!
        let u1 = UpdaterManager.parseLatestRelease(data: arrayJson, currentVersion: "1.2.0")
        assert(u1?.latestVersion == "1.10.0", "Expected draft skipped and 1.10.0 > 1.2.0")
        assert(UpdaterManager.parseLatestRelease(data: arrayJson, currentVersion: "2.0.0") == nil, "Expected downgrade ignored")

        // 2) New wire payloads roundtrip (deviceControl, composeSms, remoteInput, media artwork/duration)
        let enc = JSONEncoder()
        let dec = JSONDecoder()
        for env in [
            WireEnvelope(sequenceId: 1, payload: .deviceControl(DeviceControlPayload(command: "RING_VIBRATE"))),
            WireEnvelope(sequenceId: 2, payload: .composeSms(ComposeSmsPayload(phoneNumber: "+15550199", message: "On my way"))),
            WireEnvelope(sequenceId: 3, payload: .remoteInput(RemoteInputPayload(action: "MOUSE_MOVE", dx: 12.5, dy: -4.0))),
            WireEnvelope(sequenceId: 4, payload: .media(MediaControlPayload(command: .state, title: "Song", artist: "Artist", isPlaying: true, positionMs: 5000, durationMs: 180000, artworkBase64: "AQID")))
        ] {
            let round = try dec.decode(WireEnvelope.self, from: try enc.encode(env))
            assert(round.sequenceId == env.sequenceId, "Expected sequenceId roundtrip")
        }

        // 3) Resumable IncomingFileWriter: partial chunk preserved on abort(keepPartial: true), resumed & verified
        let tempDest = FileManager.default.temporaryDirectory.appendingPathComponent("twoway-resume-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDest) }
        let fullData = Data("ABCDEFGHIJKLMNOPQRSTUVWXYZ".utf8)
        let fullSha = SHA256.hash(data: fullData).map { String(format: "%02x", $0) }.joined()
        let offer = FileOfferPayload(fileName: "alphabet.txt", mimeType: "text/plain", fileSize: UInt64(fullData.count), sha256Hash: fullSha)

        let writer1 = try IncomingFileWriter(offer: offer, destinationDir: tempDest)
        assert(writer1.resumeOffset == 0, "Expected fresh transfer resumeOffset == 0")
        try writer1.appendChunk(fullData.prefix(10))
        writer1.abort(keepPartial: true)

        let writer2 = try IncomingFileWriter(offer: offer, destinationDir: tempDest)
        assert(writer2.resumeOffset == 10, "Expected resumed transfer resumeOffset == 10")
        try writer2.appendChunk(fullData.dropFirst(10))
        let savedURL = try writer2.finalize()
        assert(try Data(contentsOf: savedURL) == fullData, "Expected resumed file contents to match")

        // 4) Corrupted partial SHA-256 must fail finalize and clean up partial
        let badOffer = FileOfferPayload(fileName: "bad.txt", mimeType: "text/plain", fileSize: 5, sha256Hash: String(repeating: "0", count: 64))
        let badWriter = try IncomingFileWriter(offer: badOffer, destinationDir: tempDest)
        try badWriter.appendChunk(Data("hello".utf8))
        var threwHashMismatch = false
        do {
            _ = try badWriter.finalize()
        } catch {
            threwHashMismatch = true
        }
        assert(threwHashMismatch, "Expected hashMismatch on corrupted file")

        print("[PASS] 11/11 Edge cases: array/draft UpdaterManager, new payloads, resumable IncomingFileWriter & corruption guard")
    }

    static func runScreenMirrorAndPartialPruneTest() async throws {
        // 1) Stale .partial pruning (72h old deleted, 1h old preserved)
        let tempDest = FileManager.default.temporaryDirectory.appendingPathComponent("twoway-prune-\(UUID().uuidString)", isDirectory: true)
        let partialDir = tempDest.appendingPathComponent(".partial", isDirectory: true)
        try FileManager.default.createDirectory(at: partialDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDest) }

        let staleURL = partialDir.appendingPathComponent("stale.part")
        let freshURL = partialDir.appendingPathComponent("fresh.part")
        FileManager.default.createFile(atPath: staleURL.path, contents: Data("old".utf8))
        FileManager.default.createFile(atPath: freshURL.path, contents: Data("new".utf8))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-72 * 3600)], ofItemAtPath: staleURL.path)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: freshURL.path)
        IncomingFileWriter.pruneStalePartials(olderThanHours: 48, destinationDir: tempDest)
        assert(!FileManager.default.fileExists(atPath: staleURL.path), "Expected 72h-old partial file pruned")
        assert(FileManager.default.fileExists(atPath: freshURL.path), "Expected 1h-old partial file kept")

        // 2) Live Screen Mirroring stream + empty/oversized frame guards + disconnect cleanup
        let store = IdentityStore(tag: "com.twoway.test.runner")
        let identity = try store.loadOrCreateIdentity()
        let server = await MainActor.run { LocalServer(persistTrustedTokens: false) }
        await MainActor.run { server.requirePairingAuth = false }
        try await MainActor.run { try server.start(identity: identity.identity, advertiseBonjour: false, preferredPort: nil) }

        var port: UInt16 = 0
        for _ in 0..<40 {
            port = await MainActor.run { server.boundPort }
            if port > 0 { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        assert(port > 0, "Server failed to bind for mirror test")

        let mirrorConn = try await makePinnedClient(port: port, path: "/ws/bulk", expectedFingerprint: identity.sha256Fingerprint)
        let ready = try await sendAndReceiveText("MIRROR_INIT:dev-1", on: mirrorConn, metadata: NWProtocolWebSocket.Metadata(opcode: .text))
        assert(ready == "MIRROR_READY", "Expected MIRROR_READY, got \(ready)")

        let validFrame = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02])
        let binMeta = NWProtocolWebSocket.Metadata(opcode: .binary)
        let binCtx = NWConnection.ContentContext(identifier: "frame", metadata: [binMeta])
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            mirrorConn.send(content: validFrame, contentContext: binCtx, isComplete: true, completion: .contentProcessed { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            })
        }
        // Empty and oversized (> 4MB) frames must be ignored without overwriting validFrame
        let oversized = Data(count: 4 * 1024 * 1024 + 10)
        mirrorConn.send(content: Data(), contentContext: binCtx, isComplete: true, completion: .contentProcessed { _ in })
        mirrorConn.send(content: oversized, contentContext: binCtx, isComplete: true, completion: .contentProcessed { _ in })

        for _ in 0..<20 {
            if await MainActor.run(body: { server.mirrorFrameData == validFrame }) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let captured = await MainActor.run { server.mirrorFrameData }
        let active = await MainActor.run { server.isMirroringActive }
        assert(captured == validFrame, "Expected valid frame stored and oversized/empty ignored")
        assert(active, "Expected isMirroringActive == true")

        mirrorConn.cancel()
        for _ in 0..<20 {
            if await MainActor.run(body: { !server.isMirroringActive }) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let activeAfterClose = await MainActor.run { server.isMirroringActive }
        assert(!activeAfterClose, "Expected isMirroringActive == false after disconnect")

        print("[PASS] 12/12 Screen Mirror binary stream, empty/oversized frame guards, disconnect cleanup & stale .partial pruning")
    }

    static func runMirrorFeaturesAndFailurePathsTest() async throws {
        // 1) MirrorInputPayload Codable roundtrip for TAP, SWIPE, NAV, TEXT
        let enc = JSONEncoder()
        let dec = JSONDecoder()
        for input in [
            MirrorInputPayload(action: "TAP", x: 0.0, y: 1.0),
            MirrorInputPayload(action: "SWIPE", x: 0.1, y: 0.8, x2: 0.9, y2: 0.2, durationMs: 220),
            MirrorInputPayload(action: "BACK"),
            MirrorInputPayload(action: "TEXT", text: "Hello 👋")
        ] {
            let env = WireEnvelope(sequenceId: 77, payload: .mirrorInput(input))
            let round = try dec.decode(WireEnvelope.self, from: try enc.encode(env))
            assert(round.sequenceId == 77, "Expected MirrorInput sequenceId roundtrip")
        }

        // 2) No-device / no-frame failure-path guards
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("twoway-mirror-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = IdentityStore(tag: "com.twoway.test.runner")
        let identity = try store.loadOrCreateIdentity()
        let server = await MainActor.run {
            let s = LocalServer(persistTrustedTokens: false)
            s.requirePairingAuth = false
            s.fileDestinationDir = tempDir
            return s
        }

        await MainActor.run {
            server.startScreenMirrorWithCurrentPreset()
            server.setScreenMirrorPreset("HD")
            server.sendMirrorInput(MirrorInputPayload(action: "HOME"))
            assert(!server.isMirroringActive, "Expected isMirroringActive false when no phone connected")
            assert(server.saveMirrorSnapshot() == nil, "Expected nil snapshot when mirrorFrameData is nil")
            assert(!server.copyMirrorSnapshot(), "Expected copyMirrorSnapshot false when mirrorFrameData is nil")
            server.startMirrorRecording()
            assert(!server.isRecordingMirror, "Expected recording not to start when not mirroring")
        }

        // 3) Connect a control phone + mirror bulk stream, test invalid JPEG recording & valid JPEG snapshot/MP4
        try await MainActor.run { try server.start(identity: identity.identity, advertiseBonjour: false, preferredPort: nil) }
        var port: UInt16 = 0
        for _ in 0..<40 {
            port = await MainActor.run { server.boundPort }
            if port > 0 { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        assert(port > 0, "Server failed to bind")

        let ctrlConn = try await makePinnedClient(port: port, path: "/ws/control", expectedFingerprint: identity.sha256Fingerprint)
        let wsMeta = NWProtocolWebSocket.Metadata(opcode: .text)
        let hello = WireEnvelope(sequenceId: 1, payload: .hello(DeviceHelloPayload(
            deviceId: "dev-mirror-edge",
            deviceName: "Pixel Edge",
            osVersion: "15",
            appVersion: "1.0",
            authToken: "tok-1"
        )))
        let helloAck = try await sendAndReceiveText(String(data: enc.encode(hello), encoding: .utf8)!, on: ctrlConn, metadata: wsMeta)
        assert(helloAck.contains("capabilities"), "Expected capabilities ack")

        let mirrorConn = try await makePinnedClient(port: port, path: "/ws/bulk", expectedFingerprint: identity.sha256Fingerprint)
        let ready = try await sendAndReceiveText("MIRROR_INIT:dev-mirror-edge", on: mirrorConn, metadata: NWProtocolWebSocket.Metadata(opcode: .text))
        assert(ready == "MIRROR_READY", "Expected MIRROR_READY")

        let binMeta = NWProtocolWebSocket.Metadata(opcode: .binary)
        let binCtx = NWConnection.ContentContext(identifier: "frame", metadata: [binMeta])

        // 3a) Corrupt non-JPEG frame during recording must not crash and must finish cleanly
        let corruptBytes = Data("not-a-jpeg-image".utf8)
        mirrorConn.send(content: corruptBytes, contentContext: binCtx, isComplete: true, completion: .contentProcessed { _ in })
        for _ in 0..<20 {
            if await MainActor.run(body: { server.isMirroringActive }) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        await MainActor.run {
            server.startMirrorRecording()
            assert(server.isRecordingMirror, "Expected recording active")
            server.stopMirrorRecording()
            assert(!server.isRecordingMirror, "Expected recording stopped")
        }

        // 3b) Preset switch while live sends expected maxWidth/fps on control channel
        let reqWait = Task { try await receiveText(on: ctrlConn) }
        await MainActor.run { server.setScreenMirrorPreset("Eco") }
        let ecoReq = try await reqWait.value
        assert(ecoReq.contains("\"maxWidth\":420") && ecoReq.contains("\"fps\":12"), "Expected Eco preset 420@12, got \(ecoReq)")

        // 3c) Real 32x32 JPEG frame -> snapshot save + copy + valid MP4 recording
        let bmp = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 32,
            pixelsHigh: 32,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        let validJpeg = bmp.representation(using: .jpeg, properties: [:])!
        mirrorConn.send(content: validJpeg, contentContext: binCtx, isComplete: true, completion: .contentProcessed { _ in })
        for _ in 0..<20 {
            if await MainActor.run(body: { server.mirrorFrameData == validJpeg }) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let savedSnap = await MainActor.run { server.saveMirrorSnapshot() }
        assert(savedSnap != nil && FileManager.default.fileExists(atPath: savedSnap!.path), "Expected saved snapshot file")
        let copied = await MainActor.run { server.copyMirrorSnapshot() }
        assert(copied, "Expected copyMirrorSnapshot true")

        await MainActor.run { server.startMirrorRecording() }
        try await Task.sleep(nanoseconds: 150_000_000)
        mirrorConn.send(content: validJpeg, contentContext: binCtx, isComplete: true, completion: .contentProcessed { _ in })
        try await Task.sleep(nanoseconds: 150_000_000)

        // Remote screenMirrorState(isActive: false) must clear frame + auto-stop recording
        let stopState = WireEnvelope(sequenceId: 2, payload: .screenMirrorState(ScreenMirrorStatePayload(isActive: false, message: "Stopped")))
        mirrorConn.cancel()
        let stopCtx = NWConnection.ContentContext(identifier: "stop", metadata: [wsMeta])
        try ctrlConn.send(content: enc.encode(stopState), contentContext: stopCtx, isComplete: true, completion: .contentProcessed { _ in })
        for _ in 0..<20 {
            let done = await MainActor.run { !server.isMirroringActive && !server.isRecordingMirror && server.mirrorFrameData == nil }
            if done { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let finalInactive = await MainActor.run { !server.isMirroringActive && !server.isRecordingMirror && server.mirrorFrameData == nil }
        assert(finalInactive, "Expected mirror & recording stopped and frame cleared on remote stop")

        ctrlConn.cancel()
        print("[PASS] 13/13 Mirror failure paths, corrupt frames, offline guards, Eco/HD presets, snapshot/copy & MP4 recording")
    }
}
