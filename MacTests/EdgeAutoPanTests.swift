import CoreGraphics
import XCTest

/// Auto-Pan: the shared follow rule (`EdgeAutoPan`), Window mode panes following the relative
/// pointer on the Mac, the setting and its wire form.
final class EdgeAutoPanTests: XCTestCase {
    // MARK: The rule

    func testOneAxisFollowsOnlyInsideTheBandAndStopsAtThePictureEdge() {
        func shift(_ p: Double, content: (Double, Double) = (-500, 1500)) -> Double {
            EdgeAutoPan.contentShift(position: p, visibleLo: 0, visibleHi: 1000, margin: 120,
                                     contentLo: content.0, contentHi: content.1)
        }
        XCTAssertEqual(shift(500), 0, "well inside: nothing moves")
        XCTAssertEqual(shift(880), 0, "on the band's edge: nothing moves")
        XCTAssertEqual(shift(900), -20, accuracy: 1e-9, "inside the right band: the picture moves left just enough")
        XCTAssertEqual(shift(50), 70, accuracy: 1e-9, "inside the left band: the picture moves right")
        XCTAssertEqual(shift(1400), -500, accuracy: 1e-9, "never past the picture's own edge")
        XCTAssertEqual(shift(990, content: (-500, 1000)), 0, "nothing more past that edge: the view stays")
        XCTAssertEqual(shift(990, content: (200, 800)), 0, "a centred smaller picture never moves")
        XCTAssertEqual(shift(990, content: (0, 600)), 0, "an off-centre smaller one never moves away from the centre")
        XCTAssertEqual(shift(10, content: (0, 600)), 110, accuracy: 1e-9, "only toward it")
        XCTAssertEqual(shift(10, content: (0, 100)), 110, accuracy: 1e-9)
        XCTAssertEqual(shift(990, content: (-900, 950)), 0, "panned past its edge by hand: kept")
        XCTAssertEqual(shift(10, content: (-900, 950)), 110, accuracy: 1e-9, "unless following brings it back")
        XCTAssertEqual(EdgeAutoPan.contentShift(position: 95, visibleLo: 0, visibleHi: 100, margin: 120,
                                                contentLo: -100, contentHi: 300), -45, accuracy: 1e-9,
                       "a band wider than half a tiny view is half the view")
        XCTAssertEqual(EdgeAutoPan.contentShift(position: .nan, visibleLo: 0, visibleHi: 100, margin: 10,
                                                contentLo: -100, contentHi: 300), 0)
    }

    func testAFittedPictureWithTheCursorInViewNeverMoves() {
        let visible = CGRect(x: 0, y: 0, width: 1000, height: 600)
        XCTAssertNil(EdgeAutoPan.shift(cursor: CGPoint(x: 995, y: 300), visible: visible,
                                       content: CGRect(x: 100, y: 0, width: 800, height: 600)))
        let move = try? XCTUnwrap(EdgeAutoPan.shift(cursor: CGPoint(x: 995, y: 300), visible: visible,
                                                    content: CGRect(x: -500, y: -300, width: 2000, height: 1200)))
        XCTAssertEqual(move?.dx ?? 0, -67, accuracy: 1e-9)
        XCTAssertEqual(move?.dy ?? 1, 0)
    }

    /// The Overview pane's follow was rewritten onto the shared rule: same views as before.
    func testOverviewFollowingIsUnchangedByTheSharedRule() {
        let displays = [OverviewPaneLayout.Display(id: 1, bounds: WorkspaceRect(x: 0, y: 0, width: 1920, height: 1080)),
                        OverviewPaneLayout.Display(id: 2, bounds: WorkspaceRect(x: 1920, y: -200, width: 2152, height: 1440))]
        let pane = WorkspaceRect(x: 40, y: 30, width: 900, height: 640)
        func reference(_ l: OverviewPaneLayout, _ g: WorkspacePoint) -> WorkspacePoint {
            guard let u = l.union, l.scale > 0 else { return l.center }
            let p = l.panePoint(fromGlobal: g)
            if l.scale <= l.fitScale, pane.contains(p) { return l.center }
            let margin = 0.12 * min(pane.width, pane.height), c = l.center, scale = l.scale
            func follow(_ position: Double, _ lo: Double, _ hi: Double, _ origin: Double, _ extent: Double, _ current: Double) -> Double {
                let delta = position - min(max(position, lo + margin), hi - margin)
                guard delta != 0 else { return current }
                let half = min((hi - lo) / scale / 2, extent / 2)
                let lower = min(origin + half, current), upper = max(origin + extent - half, current)
                return min(max(current + delta / scale, lower), upper)
            }
            return WorkspacePoint(x: follow(p.x, pane.x, pane.maxX, u.x, u.width, c.x),
                                  y: follow(p.y, pane.y, pane.maxY, u.y, u.height, c.y))
        }
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<400 {
            let zoom = Double.random(in: 0.7...8, using: &generator)
            let center = WorkspacePoint(x: Double.random(in: -800...5000, using: &generator),
                                        y: Double.random(in: -900...1600, using: &generator))
            let l = OverviewPaneLayout(displays: displays, pane: pane, zoom: zoom, center: center,
                                       fit: Bool.random(using: &generator) ? .fit : .fill)
            let g = WorkspacePoint(x: Double.random(in: -100...4200, using: &generator),
                                   y: Double.random(in: -300...1300, using: &generator))
            let want = reference(l, g), got = l.following(cursor: g).center
            XCTAssertEqual(got.x, want.x, accuracy: 1e-6 * max(1, abs(want.x)))
            XCTAssertEqual(got.y, want.y, accuracy: 1e-6 * max(1, abs(want.y)))
        }
    }

    func testAPaneFollowsInItsTurnedPicturesSpace() throws {
        for rotation in [WorkspaceRotation.none, WorkspaceRotation(degrees: 90), WorkspaceRotation(degrees: 180),
                         WorkspaceRotation(degrees: 270)] {
            let t = TileContentTransform(tile: WorkspaceRect(x: 100, y: 50, width: 800, height: 600),
                                         source: WorkspaceSize(width: 1600, height: 1000), rotation: rotation, fit: .fit,
                                         zoom: WorkspacePaneZoom(scale: 3, centerX: 0.5, centerY: 0.5))
            let cursor = WorkspacePoint(x: t.tile.maxX - 10, y: t.tile.midY)
            let zoom = try XCTUnwrap(t.following(cursor: cursor), "\(rotation)")
            let moved = TileContentTransform(tile: t.tile, source: t.source, rotation: rotation, fit: .fit, zoom: zoom)
            let g = try XCTUnwrap(t.unclampedSourcePoint(fromCanvas: cursor))
            XCTAssertEqual(moved.canvasPoint(fromSource: g).x, t.tile.maxX - 72, accuracy: 1e-6, "\(rotation): on the band")
            XCTAssertEqual(moved.canvasPoint(fromSource: g).y, cursor.y, accuracy: 1e-6, "\(rotation): one axis only")
            XCTAssertEqual(zoom.scale, 3, "never zooms")
        }
        let fitted = TileContentTransform(tile: WorkspaceRect(x: 0, y: 0, width: 800, height: 600),
                                          source: WorkspaceSize(width: 1600, height: 1000), rotation: .none, fit: .fit)
        XCTAssertNil(fitted.following(cursor: WorkspacePoint(x: 799, y: 300)), "a fitted pane never moves")
    }

    // MARK: Window mode panes on the Mac

    private func zoomedPane(float: Bool = false) -> WorkspaceInputTargeting {
        var t = WorkspaceInputTargeting()
        t.canvas = CGSize(width: 2000, height: 1000)
        t.windowFrames = [10: CGRect(x: 0, y: 0, width: 1000, height: 1000), 11: CGRect(x: 3000, y: 100, width: 1000, height: 500)]
        var a = WorkspaceTileAssignment(tileID: "a", rect: .init(x: 0, y: 0, width: 0.5, height: 1), windowID: 10, windowGeneration: 1,
                                        pid: 100, bundleID: "a", follow: .window, rotation: .none, fit: .fit, assignmentGeneration: 1)
        a.zoom = WorkspacePaneZoom(scale: 2, centerX: 0.5, centerY: 0.5)
        a.isFloat = float
        _ = t.update(assignments: [
            a,
            WorkspaceTileAssignment(tileID: "b", rect: .init(x: 0.5, y: 0, width: 0.5, height: 1), windowID: 11, windowGeneration: 1,
                                    pid: 200, bundleID: "b", follow: .window, rotation: .none, fit: .fit, assignmentGeneration: 2),
        ])
        t.setActive("a")
        t.placePointer(at: WorkspacePoint(x: 0.25, y: 0.5))
        return t
    }

    func testOlderReceiversKeepPanesStill() throws {
        var t = zoomedPane()
        XCTAssertEqual(t.autoPan, .legacy)
        let target = try XCTUnwrap(t.resolveRelative(dx: 700, dy: 0))
        XCTAssertEqual(target.point.x, 750, accuracy: 0.01, "kept on what the pane shows")
        XCTAssertEqual(t.assignment("a")?.zoom.centerX, 0.5)
        XCTAssertTrue(t.takeFollowedTiles().isEmpty)
    }

    func testAZoomedPaneFollowsThePointerPastItsEdge() throws {
        var t = zoomedPane()
        t.autoPan = WorkspaceAutoPanWire(panes: true, overview: true, floats: false)
        let inside = try XCTUnwrap(t.resolveRelative(dx: 300, dy: 0))
        XCTAssertEqual(inside.point.x, 650, accuracy: 0.01, "outside the band: an ordinary move")
        XCTAssertTrue(t.takeFollowedTiles().isEmpty)
        let target = try XCTUnwrap(t.resolveRelative(dx: 400, dy: 0))
        XCTAssertEqual(target.point.x, 850, accuracy: 0.01, "the pointer reaches the part that was hidden")
        XCTAssertEqual(t.pointer.x * 2000, 880, accuracy: 0.01, "and stays on the band")
        let followed = t.takeFollowedTiles()
        XCTAssertEqual(followed["a"]?.asked.centerX, 0.5)
        XCTAssertEqual(followed["a"]?.now.centerX ?? 0, 0.66, accuracy: 1e-9)
        XCTAssertEqual(t.assignment("a")?.zoom.centerX ?? 0, 0.66, accuracy: 1e-9)
        XCTAssertTrue(t.takeFollowedTiles().isEmpty, "taken once")
        let end = try XCTUnwrap(t.resolveRelative(dx: 5000, dy: 0))
        XCTAssertEqual(end.point.x, 1000, accuracy: 0.01, "at the window's edge the view stops")
        XCTAssertEqual(t.assignment("a")?.zoom.centerX ?? 0, 0.75, accuracy: 1e-9)
        XCTAssertEqual(t.assignment("b")?.zoom, .identity, "other panes untouched")
    }

    func testADirectTouchPrecisionMoveNeverMovesAPane() throws {
        var t = zoomedPane()
        t.autoPan = WorkspaceAutoPanWire(panes: true, overview: true, floats: false)
        t.followsRelativeInput = false
        let target = try XCTUnwrap(t.resolveRelative(dx: 700, dy: 0))
        XCTAssertEqual(target.point.x, 750, accuracy: 0.01, "kept on what the pane shows")
        XCTAssertEqual(t.assignment("a")?.zoom.centerX, 0.5)
        XCTAssertTrue(t.takeFollowedTiles().isEmpty)
        t.followsRelativeInput = true
        _ = t.resolveRelative(dx: 100, dy: 0)
        XCTAssertGreaterThan(t.assignment("a")?.zoom.centerX ?? 0, 0.5, "Trackpad's pointer does")
    }

    func testFloatsFollowOnlyWithTheirOwnSwitch() throws {
        var t = zoomedPane(float: true)
        t.autoPan = WorkspaceAutoPanWire(panes: true, overview: true, floats: false)
        _ = t.resolveRelative(dx: 700, dy: 0)
        XCTAssertEqual(t.assignment("a")?.zoom.centerX, 0.5)
        t.autoPan = WorkspaceAutoPanWire(panes: false, overview: false, floats: true)
        _ = t.resolveRelative(dx: 100, dy: 0)
        XCTAssertGreaterThan(t.assignment("a")?.zoom.centerX ?? 0, 0.5)
    }

    func testFreeAnglesAndFittedPanesStayStillAndATurnedDesktopNeverReachesTheNextDisplay() throws {
        var t = zoomedPane()
        t.autoPan = WorkspaceAutoPanWire(panes: true, overview: true, floats: true)
        var a = try XCTUnwrap(t.assignment("a"))
        a.rotation = WorkspaceRotation(degrees: 45)
        _ = t.update(assignments: [a])
        t.setActive("a")
        _ = t.resolveRelative(dx: 3000, dy: 3000)
        XCTAssertEqual(t.assignment("a")?.zoom.centerX, 0.5, "a free angle: no follow (empty corners)")

        a.rotation = .none
        a.zoom = .identity
        _ = t.update(assignments: [a])
        t.setActive("a")
        _ = t.resolveRelative(dx: 3000, dy: 0)
        XCTAssertTrue(t.takeFollowedTiles().isEmpty, "Fit at 1x shows everything: nothing to follow")

        // Fill at 1x crops a wide window in a square pane: it follows.
        var d = WorkspaceInputTargeting()
        d.canvas = CGSize(width: 1000, height: 1000)
        let key = WorkspaceSource.displayKey(7)
        d.windowFrames = [key: CGRect(x: 0, y: 0, width: 2000, height: 1000)]
        var desk = WorkspaceTileAssignment(tileID: "d", rect: .init(x: 0, y: 0, width: 1, height: 1), windowID: key,
                                           windowGeneration: 1, pid: 0, bundleID: "", follow: .window,
                                           rotation: WorkspaceRotation(degrees: 180), fit: .fill, assignmentGeneration: 1)
        desk.displayID = 7
        _ = d.update(assignments: [desk])
        d.setActive("d")
        d.autoPan = WorkspaceAutoPanWire(panes: true, overview: true, floats: true)
        d.placePointer(at: WorkspacePoint(x: 0.5, y: 0.5))
        let left = try XCTUnwrap(d.resolveRelative(dx: -5000, dy: 0))
        XCTAssertLessThan(left.point.x, 2000, "turned 180°, the pane's left edge is the display's right edge: never past it")
        XCTAssertGreaterThan(left.point.x, 1999)
        XCTAssertFalse(d.takeFollowedTiles().isEmpty, "Fill at 1x follows")
    }

    // MARK: Setting and wire

    func testTheSettingIsOnByDefaultAndReadsLeniently() throws {
        XCTAssertEqual(ReceiverControlPreferences().autoPan, .standard)
        XCTAssertEqual(AutoPanPreference.standard.mode, .on)
        for surface in AutoPanSurface.allCases {
            XCTAssertTrue(AutoPanPreference.standard.allows(surface))
            XCTAssertFalse(AutoPanPreference(mode: .off).allows(surface))
        }
        let custom = AutoPanPreference(mode: .custom, custom: [.mirror, .floats])
        XCTAssertEqual(AutoPanSurface.allCases.filter(custom.allows), [.mirror, .floats])
        XCTAssertEqual(try JSONDecoder().decode(AutoPanPreference.self, from: JSONEncoder().encode(custom)), custom)
        let newer = try JSONDecoder().decode(AutoPanPreference.self,
                                             from: Data(#"{"mode":"smart","custom":["mirror","hologram"]}"#.utf8))
        XCTAssertEqual(newer.mode, .on, "an unknown mode reads as On")
        XCTAssertEqual(newer.custom, [.mirror], "an unknown view is dropped")
        XCTAssertEqual(try JSONDecoder().decode(AutoPanPreference.self, from: Data("{}".utf8)), .standard)
    }

    func testSavedPreferencesWithoutAutoPanReadAsOnAndKeepEverythingElse() throws {
        var saved = ReceiverControlPreferences.initial(isPad: false)
        saved.hapticsEnabled = false
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        object["autoPan"] = nil
        let loaded = try JSONDecoder().decode(ReceiverControlPreferences.self,
                                              from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(loaded.autoPan, .standard)
        XCTAssertFalse(loaded.hapticsEnabled)
        var off = saved
        off.autoPan = AutoPanPreference(mode: .custom, custom: [.overview])
        let back = try JSONDecoder().decode(ReceiverControlPreferences.self, from: JSONEncoder().encode(off))
        XCTAssertEqual(back.autoPan, off.autoPan)
        object["autoPan"] = "garbage"
        let broken = try JSONDecoder().decode(ReceiverControlPreferences.self,
                                              from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(broken.autoPan, .standard, "a damaged value never resets the other preferences")
        XCTAssertFalse(broken.hapticsEnabled)
    }

    func testTheWorkspaceRequestCarriesWhatToFollow() {
        XCTAssertEqual(WorkspaceAutoPanWire(wire: nil), .legacy, "an older receiver: the Overview pane only")
        XCTAssertEqual(WorkspaceAutoPanWire(wire: "yes"), .legacy)
        XCTAssertEqual(WorkspaceAutoPanWire(wire: ["panes": true]), WorkspaceAutoPanWire(panes: true, overview: false, floats: false))
        let custom = WorkspaceAutoPanWire(AutoPanPreference(mode: .custom, custom: [.overview, .floats]))
        XCTAssertEqual(WorkspaceAutoPanWire(wire: custom.wire), custom)
        XCTAssertEqual(WorkspaceAutoPanWire(AutoPanPreference(mode: .off)), WorkspaceAutoPanWire(panes: false, overview: false, floats: false))
        let layout = WorkspaceLayout()
        let request = WorkspaceRequests.workspace(layout, frames: WorkspaceGeometry.frames(for: layout, in: WorkspaceSize(width: 100, height: 100)),
                                                  host: "h", focus: nil, generation: { _ in nil }, autoPan: custom)
        XCTAssertEqual(WorkspaceAutoPanWire(wire: request[WorkspaceAutoPanWire.key]), custom)
        XCTAssertNil(WorkspaceRequests.workspace(layout, frames: WorkspaceGeometry.frames(for: layout, in: WorkspaceSize(width: 100, height: 100)),
                                                 host: "h", focus: nil, generation: { _ in nil })[WorkspaceAutoPanWire.key])
    }

    func testTheReceiverReadsAFollowedViewOnlyForTheViewItAskedFor() throws {
        let event = WorkspaceEvent.parse(type: WireMessage.workspaceState, ["tiles": [
            ["id": "a", "window": 1, "gen": 1, "state": "live", "rotation": 90, "fit": "fill",
             "zoom": [2.0, 0.7, 0.5], "asked": [2.0, 0.5, 0.5], "view": 7],
            ["id": "b", "window": 2, "gen": 1, "state": "live", "zoom": [2.0, 0.7, 0.5]],
        ]])
        guard case .state(let s)? = event else { return XCTFail("not parsed") }
        let followed = try XCTUnwrap(s.tiles[0].followed)
        XCTAssertEqual(followed.zoom, WorkspacePaneZoom(scale: 2, centerX: 0.7, centerY: 0.5))
        XCTAssertEqual(followed.viewEpoch, 7, "the request it answers")
        XCTAssertNil(s.tiles[1].followed, "no `asked`: the pane shows what was asked for")
        var tile = WorkspaceTile(id: "a", source: nil)
        tile.zoom = WorkspacePaneZoom(scale: 2, centerX: 0.5, centerY: 0.5)
        tile.rotation = WorkspaceRotation(degrees: 90)
        tile.fit = .fill
        XCTAssertTrue(followed.applies(to: tile))
        tile.zoom = WorkspacePaneZoom(scale: 2.5, centerX: 0.5, centerY: 0.5)
        XCTAssertFalse(followed.applies(to: tile), "a newer pinch here wins")
        tile.zoom = WorkspacePaneZoom(scale: 2, centerX: 0.5, centerY: 0.5)
        tile.fit = .fit
        XCTAssertFalse(followed.applies(to: tile))
    }
}

/// What's New: shown once after an update, never after a fresh install or a new build of the
/// same release.
final class WhatsNewTests: XCTestCase {
    func testReleaseKeysIgnoreBuildsAndPatchesAndDevBuildsShowTheNewest() {
        XCTAssertEqual(WhatsNewPolicy.releaseKey(marketingVersion: "2.2.0"), "2.2")
        XCTAssertEqual(WhatsNewPolicy.releaseKey(marketingVersion: "2.2.3"), "2.2")
        XCTAssertEqual(WhatsNewPolicy.releaseKey(marketingVersion: "2.10"), "2.10")
        XCTAssertEqual(WhatsNewPolicy.releaseKey(marketingVersion: "0.0.0"), WhatsNewCatalog.latest?.version)
        XCTAssertEqual(WhatsNewPolicy.releaseKey(marketingVersion: nil), WhatsNewCatalog.latest?.version)
        XCTAssertTrue(WhatsNewPolicy.isVersion("2.9", olderThan: "2.10"))
        XCTAssertFalse(WhatsNewPolicy.isVersion("2.2", olderThan: "2.2"))
    }

    func testTheDecision() {
        let notes: (String) -> Bool = { $0 == "2.2" || $0 == "2.4" }
        XCTAssertEqual(WhatsNewPolicy.decide(current: "2.2", lastSeen: nil, usedBefore: false, hasNotes: notes),
                       .markSeen("2.2"), "a fresh install: onboarding, not What's New")
        XCTAssertEqual(WhatsNewPolicy.decide(current: "2.2", lastSeen: nil, usedBefore: true, hasNotes: notes),
                       .show("2.2"), "an update from a version before What's New")
        XCTAssertEqual(WhatsNewPolicy.decide(current: "2.2", lastSeen: "2.2", usedBefore: true, hasNotes: notes),
                       .none, "seen: a new build of the same release shows nothing")
        XCTAssertEqual(WhatsNewPolicy.decide(current: "2.3", lastSeen: "2.2", usedBefore: true, hasNotes: notes),
                       .markSeen("2.3"), "a release without notes is passed over")
        XCTAssertEqual(WhatsNewPolicy.decide(current: "2.4", lastSeen: "2.3", usedBefore: true, hasNotes: notes), .show("2.4"))
        XCTAssertEqual(WhatsNewPolicy.decide(current: "2.2", lastSeen: "2.4", usedBefore: true, hasNotes: notes),
                       .none, "an older build after a newer one")
        XCTAssertEqual(WhatsNewPolicy.decide(current: nil, lastSeen: nil, usedBefore: true, hasNotes: notes), .none)
    }

    func testTheStoreRemembersAndNeverStepsBack() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "WhatsNewTests-\(UUID().uuidString)"))
        let store = WhatsNewStore(defaults: defaults)
        XCTAssertNil(store.evaluate(marketingVersion: "2.2.0", usedBefore: false))
        XCTAssertEqual(store.lastSeen, "2.2", "a fresh install is marked at once")
        defaults.removeObject(forKey: WhatsNewStore.lastSeenKey)
        XCTAssertEqual(store.evaluate(marketingVersion: "2.2.0", usedBefore: true), "2.2")
        XCTAssertNil(store.lastSeen, "shown, not yet seen: it comes back until dismissed")
        XCTAssertEqual(store.evaluate(marketingVersion: "2.2.0", usedBefore: true), "2.2")
        store.markSeen("2.2")
        XCTAssertNil(store.evaluate(marketingVersion: "2.2.1", usedBefore: true))
        store.markSeen("2.1")
        XCTAssertEqual(store.lastSeen, "2.2")
    }

    func testEveryReleaseHasNotesForEveryPlatform() {
        XCTAssertFalse(WhatsNewCatalog.releases.isEmpty)
        for release in WhatsNewCatalog.releases {
            XCTAssertEqual(Set(release.items.map(\.id)).count, release.items.count, "unique ids in \(release.version)")
            for platform in WhatsNewPlatform.allCases {
                let items = release.items(for: platform)
                XCTAssertFalse(items.isEmpty, "\(release.version) on \(platform)")
                XCTAssertLessThanOrEqual(items.count, 7, "brief")
            }
            XCTAssertEqual(WhatsNewPolicy.releaseKey(marketingVersion: release.version), release.version)
        }
    }

    /// The release being made has notes: 2.3's first candidate had none, so an update would have
    /// shown nothing and Settings ▸ What's New the notes of 2.2.
    func testTheReleaseBeingMadeHasNotes() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("version.txt")
        let version = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let key = try XCTUnwrap(WhatsNewPolicy.releaseKey(marketingVersion: version))
        XCTAssertNotNil(WhatsNewCatalog.release(key), "add \(key) to WhatsNewCatalog.releases")
    }

    func testAnUpdateTo23ShowsItsOwnNotes() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "WhatsNewTests-\(UUID().uuidString)"))
        let store = WhatsNewStore(defaults: defaults)
        store.markSeen("2.2")
        XCTAssertEqual(store.evaluate(marketingVersion: "2.3.0", usedBefore: true), "2.3")
        store.markSeen("2.3")
        XCTAssertNil(store.evaluate(marketingVersion: "2.3.1", usedBefore: true))
    }

    /// Brief: a few highlights, a short "Also New" list, one sentence each.
    func testTheAnnouncementsStayBrief() {
        for release in WhatsNewCatalog.releases {
            for platform in WhatsNewPlatform.allCases {
                let name = "\(release.version) on \(platform)"
                XCTAssertTrue((2...4).contains(release.highlights(for: platform).count), "\(name) highlights")
                XCTAssertLessThanOrEqual(release.more(for: platform).count, 4, "\(name) also new")
                for item in release.items(for: platform) {
                    XCTAssertLessThanOrEqual(item.detail.count, 130, "\(item.id) is one short sentence")
                    XCTAssertFalse(item.title.isEmpty)
                }
            }
        }
    }

    /// What is off by default says so, and platform limits are named.
    func testTheNotesOf23SayWhatIsOptional() throws {
        let release = try XCTUnwrap(WhatsNewCatalog.release("2.3"))
        let byID = Dictionary(uniqueKeysWithValues: release.items.map { ($0.id, $0) })
        for optional in ["builtInTailscale", "liquidGlass", "experimental"] {
            XCTAssertTrue(byID[optional]?.detail.contains("Optional") == true, optional)
        }
        for glass in ["liquidGlass", "devicesMac"] {
            XCTAssertTrue(byID[glass]?.detail.contains("iOS or iPadOS 26 or later") == true, glass)
        }
        XCTAssertFalse(release.items(for: .mac).contains { $0.id == "liquidGlass" })
        XCTAssertFalse(release.items(for: .phone).contains { ["restart", "experimental"].contains($0.id) })
    }

    /// Beta stays labelled, and optional features say so.
    func testTheNotesOf22StayHonest() throws {
        let release = try XCTUnwrap(WhatsNewCatalog.release("2.2"))
        let byID = Dictionary(uniqueKeysWithValues: release.items.map { ($0.id, $0) })
        for beta in ["overview", "arrange", "arrangeMac"] {
            XCTAssertTrue(byID[beta]?.title.contains("Beta") == true, "\(beta) keeps its Beta label")
        }
        XCTAssertTrue(byID["calculator"]?.detail.contains("Optional") == true, "the calculator is off by default")
        XCTAssertTrue(byID["lidClosed"]?.detail.contains("Optional") == true)
        XCTAssertNil(byID["thunderbolt"], "only a label changed for Thunderbolt: not a feature")
        XCTAssertNil(byID["desktopSize"], "renamed Display Scaling")
    }

    private func inputs(pending: Bool = true, attention: Bool = false, other: Bool = false, home: Bool = true,
                        demo: Bool = false, cover: Bool = true) -> WhatsNewPresentation.Inputs {
        .init(pending: pending, attentionNeeded: attention, otherPresentation: other, onHome: home, inDemo: demo,
              mayCoverSession: cover)
    }

    /// Auto-Connect: the session starts behind the notes and never closes them.
    func testAnAutomaticConnectionNeverClosesOrHidesTheNotes() {
        XCTAssertTrue(WhatsNewPresentation.mayPresent(inputs()), "Home at launch")
        XCTAssertTrue(WhatsNewPresentation.mayPresent(inputs(home: false)),
                      "a session Auto-Connect started at launch: shown over it")
        XCTAssertFalse(WhatsNewPresentation.mustStepAside(attentionNeeded: false), "connected: stays up")
    }

    /// A pairing, an invitation, an approval or an update puts the notes away unread; they
    /// come back on Home, not over the session that followed.
    func testSomethingThatNeedsThePersonPutsTheNotesAwayUntilHome() {
        XCTAssertTrue(WhatsNewPresentation.mustStepAside(attentionNeeded: true))
        XCTAssertFalse(WhatsNewPresentation.mayPresent(inputs(attention: true)))
        XCTAssertFalse(WhatsNewPresentation.mayPresent(inputs(home: false, cover: false)), "after it: not over a session")
        XCTAssertTrue(WhatsNewPresentation.mayPresent(inputs(home: true, cover: false)), "back on Home")
    }

    func testOtherScreensAndTheDemoGoFirst() {
        XCTAssertFalse(WhatsNewPresentation.mayPresent(inputs(other: true)), "Settings, onboarding, a session prompt")
        XCTAssertFalse(WhatsNewPresentation.mayPresent(inputs(home: false, demo: true)))
        XCTAssertFalse(WhatsNewPresentation.mayPresent(inputs(pending: false)))
    }

    /// Unread until the person closes it: an interruption or quitting first keeps it waiting;
    /// a downgrade and upgrade again never brings back what was read.
    func testOnlyClosingItMarksItReadAndADowngradeNeverBringsItBack() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "WhatsNewTests-\(UUID().uuidString)"))
        let store = WhatsNewStore(defaults: defaults)
        XCTAssertEqual(store.evaluate(marketingVersion: "2.2.0", usedBefore: true), "2.2")
        // Interrupted or quit before closing: nothing was written, so the next launch shows it.
        XCTAssertEqual(store.evaluate(marketingVersion: "2.2.0", usedBefore: true), "2.2")
        store.markSeen("2.2")                                   // Continue
        XCTAssertNil(store.evaluate(marketingVersion: "2.2.0", usedBefore: true), "relaunch")
        XCTAssertNil(store.evaluate(marketingVersion: "2.1.0", usedBefore: true), "downgrade")
        XCTAssertEqual(store.lastSeen, "2.2", "the downgrade didn't step the mark back")
        XCTAssertNil(store.evaluate(marketingVersion: "2.2.0", usedBefore: true), "and upgrading again")
        store.markSeen(try XCTUnwrap(WhatsNewCatalog.latest).version)
        XCTAssertNil(store.evaluate(marketingVersion: "0.0.0", usedBefore: true), "another QA build of the newest")
    }
}

/// Auto-Pan for a finger or mouse (`EdgeAutoScroll`): scrolls only while held in an edge band
/// it moved toward, never for a tap or a press that stays put.
final class EdgeAutoScrollTests: XCTestCase {
    private let view = CGRect(x: 0, y: 0, width: 1000, height: 600)   // band: 72 pt

    private func scroll(_ points: [CGPoint]) -> EdgeAutoScroll {
        var s = EdgeAutoScroll()
        points.forEach { s.note($0) }
        return s
    }

    func testATapOrAStillPressAtTheEdgeNeverScrolls() {
        XCTAssertNil(EdgeAutoScroll().velocity(in: view))
        XCTAssertNil(scroll([CGPoint(x: 995, y: 300)]).velocity(in: view))
        // Wobble inside the tap slop.
        XCTAssertNil(scroll([CGPoint(x: 990, y: 300), CGPoint(x: 996, y: 304), CGPoint(x: 992, y: 298)]).velocity(in: view))
    }

    func testADragIntoTheRightBandMovesThePictureLeft() {
        let v = scroll([CGPoint(x: 500, y: 300), CGPoint(x: 990, y: 300)]).velocity(in: view)
        XCTAssertNotNil(v)
        XCTAssertLessThan(v!.dx, 0)
        XCTAssertEqual(v!.dy, 0)
    }

    func testEveryEdgeScrollsTowardWhatLiesPastIt() {
        XCTAssertGreaterThan(scroll([CGPoint(x: 500, y: 300), CGPoint(x: 5, y: 300)]).velocity(in: view)!.dx, 0)
        XCTAssertGreaterThan(scroll([CGPoint(x: 500, y: 300), CGPoint(x: 500, y: 5)]).velocity(in: view)!.dy, 0)
        XCTAssertLessThan(scroll([CGPoint(x: 500, y: 300), CGPoint(x: 500, y: 595)]).velocity(in: view)!.dy, 0)
        // A corner: both axes.
        let corner = scroll([CGPoint(x: 500, y: 300), CGPoint(x: 995, y: 595)]).velocity(in: view)!
        XCTAssertLessThan(corner.dx, 0)
        XCTAssertLessThan(corner.dy, 0)
    }

    func testDeeperIsFasterWithAFloorJustInside() {
        let shallow = scroll([CGPoint(x: 500, y: 300), CGPoint(x: 1000 - 71, y: 300)]).velocity(in: view)!.dx
        let deep = scroll([CGPoint(x: 500, y: 300), CGPoint(x: 999, y: 300)]).velocity(in: view)!.dx
        XCTAssertLessThan(deep, shallow)   // both negative: deeper moves faster
        let full = -EdgeAutoScroll.fullSpeed * 600
        XCTAssertEqual(shallow, full * EdgeAutoScroll.minimumShare, accuracy: 1e-6)
        XCTAssertGreaterThanOrEqual(deep, full - 1e-6)
    }

    func testOutsideTheBandOrMovingInwardDoesNotScroll() {
        XCTAssertNil(scroll([CGPoint(x: 100, y: 300), CGPoint(x: 900, y: 300)]).velocity(in: view))
        // Starts at the right edge and drags inward, still inside the band: no scroll right.
        XCTAssertNil(scroll([CGPoint(x: 998, y: 300), CGPoint(x: 940, y: 300)]).velocity(in: view))
        // Back out of the band after scrolling: stops.
        XCTAssertNil(scroll([CGPoint(x: 500, y: 300), CGPoint(x: 995, y: 300), CGPoint(x: 800, y: 300)]).velocity(in: view))
    }

    func testEndingForgetsTheGesture() {
        var s = scroll([CGPoint(x: 500, y: 300), CGPoint(x: 995, y: 300)])
        XCTAssertNotNil(s.velocity(in: view))
        s.end()
        XCTAssertFalse(s.isTracking)
        XCTAssertNil(s.velocity(in: view))
        s.note(CGPoint(x: 995, y: 300))
        XCTAssertNil(s.velocity(in: view))   // a new press at the edge is a new gesture
    }

    func testAPointOffTheViewOrAnEmptyViewIsIgnored() {
        XCTAssertNil(scroll([CGPoint(x: 500, y: 300), CGPoint(x: 1200, y: 300)]).velocity(in: view))
        XCTAssertNil(scroll([CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 0)]).velocity(in: .zero))
    }
}

extension EdgeAutoScrollTests {
    func testTheSafeAreaMarginPastTheVisibleEdgeIsFullSpeed() {
        let screen = CGRect(x: 0, y: 0, width: 1040, height: 600)
        let s = scroll([CGPoint(x: 500, y: 300), CGPoint(x: 1030, y: 300)])
        XCTAssertNil(s.velocity(in: view))   // past the view, no wider area given
        let v = s.velocity(in: view, within: screen)!
        XCTAssertEqual(v.dx, -EdgeAutoScroll.fullSpeed * 600, accuracy: 1e-6)
    }
}
