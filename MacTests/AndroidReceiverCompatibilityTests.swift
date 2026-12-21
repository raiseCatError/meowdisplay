import AppKit
import XCTest

/// What today's Mac sends a released Android 2.0 receiver, recorded from a real `MacSender`:
/// the reply to a first connection's hello (`replyToHello`, as the live hello path calls it,
/// before the session is admitted), the receiver accepting the invitation (the real
/// `sessionInviteResponse` path), the admission, Allow Input asked for, granted and revoked, the
/// Mac locking and unlocking, Video Off and On (the app's handler stood in by
/// `setVideoEnabled`, which it ends in), Audio Off and On, and a Max Frame Rate request: the
/// requests 2.0 sends that the sender answers itself. Then what 2.0 asks of Remote Finder (Files
/// switch off, the owner asked and allowing read-only: the folder list, a folder's listing and a
/// file downloaded, over a temporary folder of the test's own with fixed dates; then the owner
/// revoking, 2.0 asking again, the owner declining, a listing after that) and its clipboard join
/// (answered by a `ClipboardHub` of the test's own, with this Mac's clipboard sharing at its
/// default, off). The receiver's hello is exactly what Android 2.0.0 sends
/// (`ReceiverMessages.hello` in its core; the CI harness checks that against the tag).
///
/// The checked-in file `fixtures/receiver-protocol/mac-to-android-2.0.json` is the contract: a
/// change to what the Mac sends this receiver fails here until the file is regenerated, and a
/// changed file makes CI run the released Android 2.0 parser over every message
/// (scripts/ci/released-android/, the `android` job). Values that depend on the machine or the
/// moment (this Mac's network interface, displays, user name, encoder limits, clocks) are
/// replaced by fixed stand-ins of the same type before the comparison, so the file holds no
/// personal data and matches on every Mac.
///
/// To regenerate after a deliberate change:
/// `TEST_RUNNER_MEOW_WRITE_FIXTURES=1 xcodebuild test … -only-testing:OpenSidecarMacTests/AndroidReceiverCompatibilityTests`
final class AndroidReceiverCompatibilityTests: XCTestCase {
    static let fixtureURL = URL(fileURLWithPath: #filePath)
        .resolvingSymlinksInPath()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("fixtures/receiver-protocol/mac-to-android-2.0.json")

    /// Android 2.0.0's install ID in its own tests (SessionProtocolTest).
    static let androidID = "11111111-2222-3333-4444-555555555555"

    /// `ReceiverMessages.hello(HelloFields(1080, 2400, 2.75, androidID, maxFPS = 120,
    /// windowWorkspace = 1, remoteEndpoints = true))` in Android 2.0.0, as its app builds it.
    static var androidHello: [String: Any] {
        ["type": "hello", "pixelsWide": 1080, "pixelsHigh": 2400, "scale": 2.75, "device": "Android",
         "id": androidID, "pv": 22, "pp": 13, "ws": 1, "chunks": 1, "remoteEndpoints": 1,
         "trayEnabled": true, "keyboardButtonEnabled": true, "maxFPS": 120,
         "codecs": ["h264"], "transports": ["tcp"]]
    }

    /// Settings that shape what the Mac sends, at their defaults for the recording (and put back after).
    private static let settingKeys = [WindowStreamingPolicy.defaultsKey, PrivacyShieldPolicy.localKey,
                                      PrivacyShieldPolicy.remoteKey, RemoteFilesPolicy.enabledKey]
    /// The clipboard hub's own settings and pasteboard, never this Mac's.
    private let clipboardSuite = "meowdisplay-android-compat-\(UUID().uuidString)"
    private var savedSettings: [String: Any] = [:]

    private var keychain: TemporaryTestKeychain?
    private var sender: MacSender?
    private let privacyGate = MacPrivacyGate(.unlocked)
    private let sent = RecordedFrames()

    override func setUpWithError() throws {
        try super.setUpWithError()
        UserDefaults.standard.removeObject(forKey: InputPolicy.defaultsKey)   // master on (the default)
        for key in Self.settingKeys {
            if let value = UserDefaults.standard.object(forKey: key) { savedSettings[key] = value }
            UserDefaults.standard.removeObject(forKey: key)
        }
        LoginSessionConsole.shared.set(onConsole: true)
        let keychain = try TemporaryTestKeychain(prefix: "meowdisplay-android-compat-tests")
        self.keychain = keychain
        let identity = try keychain.makeIdentity()
        let tls = TLSSessionConfig(identity: SendableSecIdentity(value: identity.identity),
                                   pinnedPeerSPKI: identity.spki, peerID: Self.androidID)
        // Never dialed: the endpoint only satisfies the initializer.
        sender = MacSender(transport: .tcp(.hostPort(host: "127.0.0.1", port: 9), tls: tls),
                           name: "Android 2.0 Receiver", mode: .mirror)
        sender?.privacyGate = privacyGate
    }

    override func tearDown() {
        sender = nil
        UserDefaults(suiteName: clipboardSuite)?.removePersistentDomain(forName: clipboardSuite)
        NSPasteboard(name: NSPasteboard.Name(clipboardSuite)).releaseGlobally()
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory
            .appendingPathComponent(clipboardSuite, isDirectory: true))
        keychain?.delete()
        keychain = nil
        for key in Self.settingKeys {
            if let value = savedSettings[key] {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        super.tearDown()
    }

    /// The folder Remote Finder offers in the recording, never one of this Mac's: a file and a folder
    /// with fixed dates, so a listing reads the same on every Mac.
    static let sharedFolderName = "Shared With Android"
    static let noteText = "Hello from the Mac\n"
    static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
    /// The recording's clipboard copies: one inline, one over `ClipboardWire.inlineBytes` (a blob,
    /// in two `data` parts).
    static let smallCopy = "Copied on the Mac"
    static let largeCopy = String(repeating: "MeowDisplay clipboard range ", count: 1_000)

    private func makeSharedFolder() throws -> (root: URL, home: URL) {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(clipboardSuite, isDirectory: true)
            .appendingPathComponent("home", isDirectory: true)
        let root = home.appendingPathComponent(Self.sharedFolderName, isDirectory: true)
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let note = root.appendingPathComponent("notes.txt")
        try Data(Self.noteText.utf8).write(to: note)
        for url in [note, photos, root] {
            try FileManager.default.setAttributes([.creationDate: Self.fixedDate, .modificationDate: Self.fixedDate],
                                                  ofItemAtPath: url.path)
        }
        return (root, home)
    }

    /// Every step's messages, in order, after the stand-ins.
    private func recordSession() async throws -> [[String: Any]] {
        let sender = try XCTUnwrap(sender)
        let shared = try makeSharedFolder()
        try await sender.useRemoteFileRootsForTesting([RemoteFileRoot(id: "shared", path: shared.root.path)], home: shared.home)
        let hello = try JSONSerialization.data(withJSONObject: Self.androidHello)
        var steps: [[String: Any]] = []
        // The Mac's display list is built asynchronously (`sendMirrorDisplayState` asks
        // ScreenCaptureKit), so it lands in whichever step is current: kept apart, recorded last.
        var displayLists: [[String: Any]] = []
        func isDisplayList(_ m: [String: Any]) -> Bool { m["type"] as? String == WireMessage.mirrorDisplayState }
        @discardableResult
        func step(_ name: String) -> [[String: Any]] {
            let raw = sent.take()
            displayLists += raw.filter(isDisplayList)
            let kept = raw.filter { !isDisplayList($0) }
            steps.append(["step": name, "messages": kept.map(Self.standIns)])
            return kept
        }

        // As on CI's runners, which may not record the screen: what the sender sends must not
        // depend on whether capture comes up, or when.
        try await sender.refuseCaptureForTesting()
        // Accepting the invitation reports it, and the Mac running the tests may be asleep or locked.
        try await sender.setDisplaysAsleepForTesting(false)

        // A first connection: the hello is verified, the session not admitted yet.
        let generation = try await sender.helloWithoutAdmissionForTesting(
            helloJSON: hello, pinnedSPKI: Data([0x30, 0x59]), eventSink: RecordingEventSink(), sent: sent.record)
        _ = sent.take()
        try await sender.replyToHelloForTesting(helloJSON: hello, newConnection: false)
        try await sender.settleForTesting()
        let helloReply = step("hello")

        // Android 2.0 accepts the invitation it was sent.
        let invitation = try XCTUnwrap(helloReply.first { $0["type"] as? String == WireMessage.sessionInvite }?["id"] as? String,
                                       "the hello reply invites Android 2.0 to the session")
        try await sender.receiveControlForTesting(try JSONSerialization.data(
            withJSONObject: SessionInvitationResponse(id: invitation, result: .accepted).message))
        try await sender.settleForTesting()
        step("invitation accepted")
        let admitted = try await sender.isAdmittedForTesting(generation: generation)
        XCTAssertTrue(admitted, "the accepted invitation admits the session")

        try await sender.runAdmissionForTesting(generation: generation, first: true, displaysAsleep: false)
        try await sender.settleForTesting()
        step("admitted")

        try await sender.receiveControlForTesting(try JSONSerialization.data(withJSONObject: ["type": "ping", "t": 1_000]))
        try await sender.settleForTesting()
        step("ping")

        sender.notifyInputRequestPending()
        try await sender.settleForTesting()
        step("input requested")

        sender.grantSessionInput(generation: generation)
        try await sender.settleForTesting()
        step("input granted")

        privacyGate.set(.locked)
        sender.macPrivacyChanged(.locked)
        try await sender.settleForTesting()
        step("Mac locked")

        privacyGate.set(.unlocked)
        sender.macPrivacyChanged(.unlocked)
        try await sender.settleForTesting()
        step("Mac unlocked")

        sender.revokeSessionInput()
        try await sender.settleForTesting()
        step("input revoked")

        // Handlers below are main-actor properties; the sender itself is only ever used through its queue.
        nonisolated(unsafe) let target = sender

        // Before Video On: that restarts capture, whose state messages arrive whenever it is up
        // (on a Mac that allows screen recording).
        // Remote Finder, as 2.0 asks (`RemoteFilesWire.request`). Granted below over the test's own
        // folder (`useRemoteFileRootsForTesting`), never this Mac's.
        func files(_ op: String, req: Int, _ body: [String: Any] = [:]) async throws {
            try await sender.receiveControlForTesting(try JSONSerialization.data(
                withJSONObject: body.merging(["type": WireMessage.filesRequest, "op": op, "req": req]) { $1 }))
            // Answered on Remote Finder's own queue: wait for the reply to this request itself.
            await sent.waitFor(WireMessage.files) { $0["req"] as? Int == req }
            try await sender.settleForTesting()
        }
        UserDefaults.standard.set(false, forKey: RemoteFilesPolicy.enabledKey)
        try await files("state", req: 1)
        step("files off")
        UserDefaults.standard.set(true, forKey: RemoteFilesPolicy.enabledKey)
        let consent = ConsentRequests()
        await MainActor.run { target.onFilesConsentRequest = { generation, _ in consent.add(generation) } }
        try await files("state", req: 2)
        step("files asking")
        let firstAsk = await consent.first()
        let asked = try XCTUnwrap(firstAsk, "a state request with Files on asks the owner")

        // The owner allows this session read-only (the prompt's default): the folder list, a
        // folder's listing and a file downloaded as 2.0's transfer queue fetches one.
        sender.resolveFilesConsent(.session(), generation: asked)
        await sent.waitFor(WireMessage.files) { $0["state"] as? String == "ready" }
        try await sender.settleForTesting()
        step("files granted")
        try await files("list", req: 3, ["root": "shared", "path": [String]()])
        step("files list")
        try await files("download", req: 4, ["root": "shared", "path": ["notes.txt"], "purpose": "download"])
        let download = step("files download")
        let x = try XCTUnwrap(download.first { $0["op"] as? String == "download" }?["x"] as? Int, "the download is opened")
        // Its first range: the bytes as `data`, then `read` with the range's digest.
        try await files("read", req: 5, ["x": x, "o": 0, "n": 65_536])
        step("files read")

        // The owner revokes the session's access in Settings; 2.0 asks again and is declined.
        sender.revokeFiles()
        await sent.waitFor(WireMessage.files) { $0["state"] as? String == "revoked" }
        try await sender.settleForTesting()
        step("files revoked")
        try await files("state", req: 6)
        step("files asking again")
        let secondAsk = await consent.second()
        let askedAgain = try XCTUnwrap(secondAsk, "asking again after a revocation asks the owner again")
        sender.resolveFilesConsent(nil, generation: askedAgain)
        await sent.waitFor(WireMessage.files) { $0["state"] as? String == "denied" }
        try await sender.settleForTesting()
        step("files declined")
        try await files("list", req: 7, ["root": "shared", "path": [String]()])
        step("files list declined")

        // The clipboard, as 2.0 joins it (`ClipboardModel`): the app's wiring, to a hub of its own.
        let suite = clipboardSuite
        nonisolated(unsafe) var clipboardHub: ClipboardHub?
        await MainActor.run {
            let hub = ClipboardHub(defaults: UserDefaults(suiteName: suite) ?? .standard,
                                   pasteboard: NSPasteboard(name: NSPasteboard.Name(suite)), origin: "mac",
                                   staging: FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true))
            target.onClipboardMessage = { generation, message in
                hub.handle(ClipboardPeerRef(
                    sessionID: "android-2.0", peerID: Self.androidID, name: "Android 2.0 Receiver", generation: generation,
                    send: { [weak target] m in target?.sendClipboard(m, generation: generation) }), message)
            }
            clipboardHub = hub
        }
        let hub = try XCTUnwrap(clipboardHub)
        func clip(_ message: [String: Any], until done: @escaping ([String: Any]) -> Bool) async throws {
            try await sender.receiveControlForTesting(try JSONSerialization.data(
                withJSONObject: message.merging(["type": ClipboardWire.type]) { $1 }))
            await sent.waitFor(ClipboardWire.type, where: done)
            try await sender.settleForTesting()
        }
        try await clip(["op": "join", "on": true, "dir": "both", "types": "all", "files": true,
                        "max": ClipboardWire.defaultMaxBytes]) { _ in true }
        step("clipboard join")

        // The owner turns clipboard sharing on, with this device always allowed (its stored
        // policy, as Always Allow stores it): no prompt, the real grant path.
        await MainActor.run {
            hub.anySessionHasEffectiveInput = { false }
            _ = ClipboardDevicePolicyStore.setPolicy(ClipboardDevicePolicy(access: .always, direction: .both),
                                                     peerID: Self.androidID, anySessionHasEffectiveInput: false,
                                                     defaults: UserDefaults(suiteName: suite) ?? .standard)
            hub.enabled = true
        }
        await sent.waitFor(ClipboardWire.type) { $0["state"] as? String == "ready" }
        try await sender.settleForTesting()
        step("clipboard ready")

        // A copy on the Mac (on the hub's own pasteboard): small, so its text travels in the event.
        func copyOnMac(_ text: String) async {
            await MainActor.run {
                let pasteboard = NSPasteboard(name: NSPasteboard.Name(suite))
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
                hub.pollNow()
            }
            await sent.waitFor(ClipboardWire.type) { $0["op"] as? String == "event" }
        }
        await copyOnMac(Self.smallCopy)
        try await sender.settleForTesting()
        step("clipboard Mac copy")

        // A large copy: the event names a blob, which 2.0 reads in a range (`ClipBlobWire.read`):
        // `data` parts, then `readEnd` with the range's digest.
        await copyOnMac(Self.largeCopy)
        try await sender.settleForTesting()
        let large = step("clipboard large Mac copy")
        let event = try XCTUnwrap(large.first { $0["op"] as? String == "event" })
        try await clip(["op": "read", "req": 1, "o": try XCTUnwrap(event["o"] as? String), "s": try XCTUnwrap(event["s"] as? Int),
                        "b": 0, "off": 0, "n": Self.largeCopy.utf8.count]) { $0["op"] as? String == "readEnd" }
        step("clipboard read by Android")

        // A large copy on Android 2.0: the Mac asks for its blob, 2.0 answers, the copy lands.
        let androidCopy = Data(String(Self.largeCopy.reversed()).utf8)
        var sync = ClipboardSync(origin: Self.androidID, seq: 0, lamport: 0)
        sync.merge(seen: ["mac": 2])
        let items = [ClipItem(reps: [ClipRep(kind: .text, size: androidCopy.count, hash: ClipHash.of(androidCopy), blob: 0)])]
        let header = try XCTUnwrap(sync.localCopy(contentHash: ClipEvent.contentHash(items: items, files: [])))
        var androidEvent = ClipEvent(header: header, at: 0, items: items, files: []).wire
        androidEvent["at"] = 1_700_000_000_000
        try await clip(androidEvent) { $0["op"] as? String == "read" }
        let reads = step("clipboard Android copy").filter { $0["op"] as? String == "read" }
        for read in reads {
            let offset = try XCTUnwrap(read["off"] as? Int), count = try XCTUnwrap(read["n"] as? Int)
            for answer in ClipBlobWire.answer(req: try XCTUnwrap(read["req"] as? Int), offset: offset,
                                              bytes: androidCopy.subdata(in: offset..<min(androidCopy.count, offset + count))) {
                try await sender.receiveControlForTesting(try JSONSerialization.data(withJSONObject: answer))
            }
        }
        var landed: String?
        for _ in 0..<200 {
            landed = await MainActor.run { NSPasteboard(name: NSPasteboard.Name(suite)).string(forType: .string) }
            if landed == String(decoding: androidCopy, as: UTF8.self) { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(landed, String(decoding: androidCopy, as: UTF8.self), "Android 2.0's copy lands on the Mac's clipboard")
        try await sender.settleForTesting()
        step("clipboard Android copy landed")

        // The app's handler for a receiver's Video Off/On ends in `setVideoEnabled` on its sender.
        let handled = VideoRequests()
        await MainActor.run {
            target.onVideoEnabledRequest = { [weak target] requested, _, _ in
                target?.setVideoEnabled(requested)
                handled.add()
            }
        }
        for enabled in [false, true] {
            let before = handled.count
            try await sender.receiveControlForTesting(
                try JSONSerialization.data(withJSONObject: ["type": "videoRequest", "enabled": enabled]))
            for _ in 0..<200 where handled.count == before { try await Task.sleep(nanoseconds: 10_000_000) }
            try await sender.settleForTesting()
            step(enabled ? "video on" : "video off")
        }

        // Audio Off and On, as 2.0 asks (`ReceiverMessages.audioRequest`): answered by `audioState`.
        for enabled in [false, true] {
            try await sender.receiveControlForTesting(
                try JSONSerialization.data(withJSONObject: ["type": "audioRequest", "enabled": enabled]))
            try await sender.settleForTesting()
            step(enabled ? "audio on" : "audio off")
        }

        // Max Frame Rate 60, as 2.0 asks (`StreamSettingsWire.maxFPSRequest`): answered by `maxFPSState`.
        try await sender.receiveControlForTesting(try JSONSerialization.data(
            withJSONObject: ["type": "maxFPSRequest", "enabled": true, "maxFPS": 60]))
        try await sender.settleForTesting()
        step("max FPS 60")

        // Sent on the hello and on admission. Anything else still arriving is recorded here too.
        for _ in 0..<500 where displayLists.count + sent.count(of: WireMessage.mirrorDisplayState) < 2 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await sender.settleForTesting()
        let late = sent.take()
        steps.append(["step": "display list (asynchronous)",
                      "messages": (displayLists + late.filter(isDisplayList) + late.filter { !isDisplayList($0) }).map(Self.standIns)])
        return steps
    }

    func testTheMacSendsAndroid20WhatTheFixtureRecords() async throws {
        let steps = try await recordSession()
        let recorded: [String: Any] = [
            "comment": "What a real MacSender sends a released Android 2.0 receiver "
                + "(MacTests/AndroidReceiverCompatibilityTests.swift). Machine-dependent values are stand-ins.",
            "hello": Self.androidHello,
            "steps": steps,
        ]
        let data = try JSONSerialization.data(withJSONObject: recorded, options: [.prettyPrinted, .sortedKeys])
        if ProcessInfo.processInfo.environment["MEOW_WRITE_FIXTURES"] == "1" {
            try (data + Data("\n".utf8)).write(to: Self.fixtureURL)
            return
        }
        let fixture = try Data(contentsOf: Self.fixtureURL)
        let expected = try JSONSerialization.jsonObject(with: fixture) as? NSDictionary
        let actual = try JSONSerialization.jsonObject(with: data) as? NSDictionary
        XCTAssertEqual(actual, expected, """
            The Mac now sends Android 2.0 something else. If that is deliberate, regenerate the fixture \
            (see this file's header): CI then runs the released Android 2.0 parser over it. Recorded:
            \(String(decoding: data, as: UTF8.self))
            """)
    }

    /// The fixture must never be empty of what matters: the version handshake that keeps Android
    /// 2.0 working without an update, and the input grant and its revocation.
    func testTheSessionNeverAsksAndroid20ToUpdate() async throws {
        let steps = try await recordSession()
        let messages = steps.flatMap { $0["messages"] as? [[String: Any]] ?? [] }
        let videoOff = steps.first { $0["step"] as? String == "video off" }?["messages"] as? [[String: Any]] ?? []
        XCTAssertTrue(videoOff.contains { $0["type"] as? String == "videoState" && $0["enabled"] as? Bool == false },
                      "Video Off is answered with videoState off")
        func answered(_ step: String, _ type: String) -> [[String: Any]] {
            (steps.first { $0["step"] as? String == step }?["messages"] as? [[String: Any]] ?? [])
                .filter { $0["type"] as? String == type }
        }
        XCTAssertEqual(answered("audio off", "audioState").compactMap { $0["enabled"] as? Bool }, [false])
        XCTAssertEqual(answered("audio on", "audioState").compactMap { $0["enabled"] as? Bool }, [true])
        XCTAssertFalse(answered("max FPS 60", "maxFPSState").isEmpty, "a Max Frame Rate request is answered")
        XCTAssertEqual(answered("files off", WireMessage.files).compactMap { $0["error"] as? String }, ["off"])
        XCTAssertEqual(answered("files asking", WireMessage.files).compactMap { $0["state"] as? String }, ["asking"])
        XCTAssertEqual(answered("files declined", WireMessage.files).compactMap { $0["state"] as? String }, ["denied"])
        XCTAssertEqual(answered("files list declined", WireMessage.files).compactMap { $0["error"] as? String }, ["denied"])
        XCTAssertEqual(answered("files revoked", WireMessage.files).compactMap { $0["state"] as? String }, ["revoked"])
        XCTAssertEqual(answered("files asking again", WireMessage.files).compactMap { $0["state"] as? String }, ["asking"])
        let granted = try XCTUnwrap(answered("files granted", WireMessage.files).first { $0["state"] as? String == "ready" })
        XCTAssertEqual((granted["roots"] as? [[String: Any]])?.compactMap { $0["id"] as? String }, ["shared"],
                       "the granted state lists the test's folder, never this Mac's")
        let entries = answered("files list", WireMessage.files).first?["entries"] as? [[String: Any]] ?? []
        XCTAssertEqual(entries.compactMap { $0["name"] as? String }, ["Photos", "notes.txt"])
        let read = answered("files read", WireMessage.files)
        let data = read.filter { $0["op"] as? String == "data" }.compactMap { ($0["d"] as? String).flatMap { Data(base64Encoded: $0) } }
        XCTAssertEqual(String(decoding: data.reduce(Data(), +), as: UTF8.self), Self.noteText, "the file arrives whole")
        XCTAssertEqual(read.last?["op"] as? String, "read")
        XCTAssertEqual(answered("clipboard join", ClipboardWire.type).compactMap { $0["state"] as? String }, ["off"])
        XCTAssertEqual(answered("clipboard ready", ClipboardWire.type).compactMap { $0["state"] as? String }, ["ready"])
        let smallEvent = try XCTUnwrap(answered("clipboard Mac copy", ClipboardWire.type).first { $0["op"] as? String == "event" })
        let smallRep = try XCTUnwrap(((smallEvent["items"] as? [[String: Any]])?.first?["reps"] as? [[String: Any]])?.first)
        XCTAssertEqual((smallRep["d"] as? String).flatMap { Data(base64Encoded: $0) }, Data(Self.smallCopy.utf8),
                       "a small copy travels in the event")
        let largeEvent = try XCTUnwrap(answered("clipboard large Mac copy", ClipboardWire.type).first { $0["op"] as? String == "event" })
        let largeRep = try XCTUnwrap(((largeEvent["items"] as? [[String: Any]])?.first?["reps"] as? [[String: Any]])?.first)
        XCTAssertNil(largeRep["d"], "a large copy is read by range")
        XCTAssertEqual(largeRep["b"] as? Int, 0)
        let range = answered("clipboard read by Android", ClipboardWire.type)
        let parts = range.filter { $0["op"] as? String == "data" }.compactMap { ($0["d"] as? String).flatMap { Data(base64Encoded: $0) } }
        XCTAssertEqual(parts.reduce(Data(), +), Data(Self.largeCopy.utf8), "the large copy arrives whole")
        XCTAssertEqual(range.last?["op"] as? String, "readEnd")
        XCTAssertEqual(range.last?["sha"] as? String, ClipHash.of(Data(Self.largeCopy.utf8)))
        let macRead = try XCTUnwrap(answered("clipboard Android copy", ClipboardWire.type).first { $0["op"] as? String == "read" })
        XCTAssertEqual(macRead["o"] as? String, Self.androidID, "the Mac reads Android's copy from Android")
        let welcome = try XCTUnwrap(messages.first { $0["type"] as? String == "welcome" })
        XCTAssertLessThanOrEqual(try XCTUnwrap(welcome["min"] as? Int), 22, "Android 2.0 speaks pv 22")
        XCTAssertFalse(messages.contains { $0["type"] as? String == "updateRequired" })
        let input = messages.filter { $0["type"] as? String == WireMessage.allowInputState }
        XCTAssertEqual(input.compactMap { $0["state"] as? String }.suffix(3), ["requesting", "allowed", "off"])
    }

    // MARK: - Stand-ins

    /// Values that depend on this Mac, its settings or this moment, by message type and key:
    /// always replaced (set even where this Mac left them out) by fixed values that Android 2.0
    /// parses the same way. Never this Mac's addresses, names or user in the fixture.
    private static var standInValues: [String: [String: Any]] {
        ["welcome": ["user": "Test User"],
         "pong": ["mt": 2_000.5],
         "sessionInvite": ["id": "00000000-0000-0000-0000-000000000001"],
         "remoteEndpoints": ["ips": ["100.64.0.1", "fd7a:115c:a1e0::1"], "names": ["test-mac.example.ts.net"]],
         "wakeInfo": ["peer": "22222222-3333-4444-5555-666666666666", "mac": "02:00:00:00:00:01",
                      "ipv4": "192.0.2.10", "subnet": "255.255.255.0", "broadcast": "192.0.2.255",
                      "interface": "en0"],
         // The encoder's limits on this Mac decide the tiers and the reason.
         "maxFPSState": ["availableTiers": [1, 5, 10, 24, 30, 60], "reason": "stand-in"]]
    }

    /// Values that depend on the moment, replaced only where the message has them: a clipboard
    /// event's copy time.
    private static var momentValues: [String: [String: Any]] { ["clip": ["at": 1_700_000_000_000]] }

    /// Whole values (lists of this Mac's displays, encoder ceilings) whose contents vary by
    /// machine: kept as their type's empty or zero value.
    private static let machineKeys: Set<String> = [
        "displays", "encoderSafeFPS", "effectiveFPS", "selectedUUID", "activeUUID",
    ]

    static func standIns(_ message: [String: Any]) -> [String: Any] {
        var out = message
        let type = message["type"] as? String ?? ""
        for (key, value) in standInValues[type] ?? [:] { out[key] = value }
        for (key, value) in momentValues[type] ?? [:] where out[key] != nil { out[key] = value }
        for key in machineKeys where out[key] != nil {
            switch out[key] {
            case is [Any]: out[key] = [Any]()
            case is String: out[key] = "stand-in"
            case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID(): out[key] = 0
            default: break
            }
        }
        return out
    }
}

/// The generations Remote Finder asked the owner about.
private final class ConsentRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var generations: [UInt64] = []
    func add(_ generation: UInt64) { lock.withLock { generations.append(generation) } }
    func first() async -> UInt64? {
        for _ in 0..<200 {
            if let first = lock.withLock({ generations.first }) { return first }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }

    /// The generation of the second ask.
    func second() async -> UInt64? {
        for _ in 0..<200 {
            if let second = lock.withLock({ generations.count >= 2 ? generations[1] : nil }) { return second }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }
}

private final class VideoRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var handled = 0
    var count: Int { lock.withLock { handled } }
    func add() { lock.withLock { handled += 1 } }
}

/// Every control frame the sender sent, as parsed JSON, in order.
private final class RecordedFrames: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [[String: Any]] = []

    var record: @Sendable (String) -> Void {
        { [weak self] json in
            guard let self, let data = json.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            self.lock.withLock { self.frames.append(object) }
        }
    }

    /// Waits (2 s at most) until a frame of `type` (and matching `where`) was sent: some answers
    /// come from another queue.
    func waitFor(_ type: String, where matches: @escaping ([String: Any]) -> Bool = { _ in true }) async {
        for _ in 0..<200 {
            if lock.withLock({ frames.contains { $0["type"] as? String == type && matches($0) } }) { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func count(of type: String) -> Int {
        lock.withLock { frames.filter { $0["type"] as? String == type }.count }
    }

    func take() -> [[String: Any]] {
        lock.withLock {
            defer { frames.removeAll() }
            return frames
        }
    }
}
