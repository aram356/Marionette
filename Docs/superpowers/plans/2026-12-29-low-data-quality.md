# Low Data Quality Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A third Standard mode quality, Low Data, that receives at most half of Adaptive's data while the screen scrolls.

**Architecture:** `RemoteDesktopCore` gains a `QualityPreset` case. In `AppleScreenSharing`, a value type without I/O, `UpdatePacer`, says when the next update request may go, and `ARDEngine` sends it in place of having the Mac push updates. `MarionetteKit` stores and names the choice, and the app lists it.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing, XCTest for UI tests. No new dependency.

**Spec:** [Docs/superpowers/specs/2026-12-29-low-data-quality-design.md](../specs/2026-12-29-low-data-quality-design.md)

## Global Constraints

- Low Data uses `Encoding.standardAdaptive` at the picture's full size, with at least 125 ms between requests.
- Automatic updates in Low Data: interval 0 over the pixel at 0, 0 (width 1, height 1), sent before the request for the whole picture.
- 2 s without an update after a request: send it again.
- Texts, exactly: "Low Data" and "Low Data applies in Standard mode." Each new string has a zh-Hans value, which a native speaker should check.
- High Performance and plain VNC keep the qualities they offer today.
- Adaptive and Full send the same messages as before this change.
- `RemoteDesktopCore` changes by adding; every exhaustive `switch` in `Packages/`, `App/` and `Tools/` handles the new case.
- Code, comments and tests follow `Docs/coding-guide.md`: timing constants live in `SessionTiming` with the measurement behind them, and tests poll with `until`, never sleep.

## Review Focus

1. The app goes to the background in Low Data and comes back: nothing is requested meanwhile, and the picture resumes. (Task 3)
2. The Mac's resolution changes, or the person picks another display: the new picture appears, still at Low Data's pace. (Task 3)
3. A request is never answered: the picture goes on instead of freezing. (Task 3)
4. The Mac sends updates nobody asked for, as it does to sharpen the picture: requests stay 125 ms apart. (Task 2)
5. A computer saved with Low Data turns out to speak plain VNC: it connects at Adaptive, and the menu marks Adaptive. (Task 1)

## Files

| File | Change |
|---|---|
| `Packages/RemoteDesktopCore/Sources/RemoteDesktopCore/Capabilities.swift` | `QualityPreset.lowData` |
| `Packages/MarionetteKit/Sources/MarionetteKit/ComputerConfiguration.swift` | `Quality.lowData`, `Quality.preset` |
| `Packages/MarionetteKit/Sources/MarionetteKit/Presentation.swift` | names of the qualities |
| `Packages/MarionetteKit/Sources/MarionetteKit/SessionModel.swift` | the session's quality from the computer's, and what is shown when it is not offered |
| `Packages/SwiftVNCClient/Sources/VNCBackend/VNCBackend.swift` | Low Data means Adaptive |
| `Packages/AppleScreenSharing/Sources/AppleScreenSharing/UpdatePacer.swift` | new: when the next request may go |
| `Packages/AppleScreenSharing/Sources/AppleScreenSharing/ARDEngine.swift` | sends the requests |
| `Packages/AppleScreenSharing/Sources/AppleScreenSharing/ARDSessionCore.swift` | two times in `SessionTiming` |
| `Packages/AppleScreenSharing/Sources/AppleScreenSharing/AppleScreenSharingBackend.swift` | `ARDQuality` offers the preset |
| `App/Marionette/Editor/ComputerEditorView.swift`, `Session/SessionTools.swift`, `MarionetteCommands.swift` | the picker and the two menus |
| `Tools/marionettectl/Sources/marionettectl/Session.swift`, `main.swift` | `--quality low`, changing the quality from a script, and how much of the display each frame changes |
| `Docs/protocol/apple-screen-sharing.md` | what the measurements showed |

---

### Task 1: The choice, its names and where it does not apply

**Files:**
- Modify: `Capabilities.swift`, `ComputerConfiguration.swift`, `Presentation.swift`, `SessionModel.swift`, `VNCBackend.swift`, `ARDEngine.swift` (`setQuality`, `start`), `Session.swift` and `main.swift` of `marionettectl` (paths above)
- Test: `Packages/MarionetteKit/Tests/MarionetteKitTests/PresentationTests.swift`, `LibraryTests.swift`, `SessionModelTests.swift`; `Packages/SwiftVNCClient/Tests/VNCBackendTests/VNCBackendTests.swift`

**Interfaces:**
- Produces:
  - `QualityPreset.lowData`, last in the enum
  - `ComputerConfiguration.Quality.lowData`, raw value `"lowData"`, last in the enum
  - `ComputerConfiguration.Quality.preset: QualityPreset`
  - `QualityPreset.title: String`: "Adaptive Quality", "Full Quality", "Low Data"
  - `ComputerConfiguration.Quality.title: String`: "Adaptive", "Full", "Low Data"

- [ ] **Step 1: Write the failing tests**

`PresentationTests.swift`:

```swift
@Test func eachQualityHasAName() {
    #expect(QualityPreset.allCases.map(\.title) == ["Adaptive Quality", "Full Quality", "Low Data"])
    #expect(ComputerConfiguration.Quality.allCases.map(\.title) == ["Adaptive", "Full", "Low Data"])
    #expect(ComputerConfiguration.Quality.allCases.map(\.preset) == [.adaptive, .full, .lowData])
}
```

`LibraryTests.swift`:

```swift
@Test func aComputersLowDataChoiceIsKept() throws {
    var computer = ComputerConfiguration(host: "192.0.2.1")
    computer.quality = .lowData
    let read = try JSONDecoder().decode(ComputerConfiguration.self, from: JSONEncoder().encode(computer))
    #expect(read.quality == .lowData)
}
```

`SessionModelTests.swift`, connecting the way that file's other tests do, once with the simulated `standard` scenario and once with `vnc`:

```swift
// aSessionStartsAtTheComputersQuality: a computer with .lowData, scenario "standard"
#expect(model.quality == .lowData)
// aQualityTheSessionDoesNotOfferIsShownAsAdaptive: the same computer, scenario "vnc"
#expect(model.features.qualityPresets == [.adaptive, .full])
#expect(model.quality == .adaptive)
#expect(model.computer.quality == .lowData)
```

`VNCBackendTests.swift`: add `(.lowData, [Int32(-24)])` to the arguments of `theChosenQualityIsWhatTheServerIsAskedFor`.

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --package-path Packages/MarionetteKit --filter "eachQualityHasAName|aComputersLowDataChoiceIsKept|aSessionStartsAtTheComputersQuality|aQualityTheSessionDoesNotOffer"`
Expected: the build fails with "type 'QualityPreset' has no member 'lowData'".

- [ ] **Step 3: Add the cases, the mapping and the names**

- `SessionModel.init` takes `computer.quality.preset`.
- `SessionModel.setFeatures(_:)`: when the new presets are not empty and do not contain `quality`, `quality` becomes `.adaptive`. Empty presets (High Performance) leave it, so that a later fall back to Standard still uses it.
- The simulated back end offers `[.adaptive, .full]` in the `vnc` scenario and all presets in the other Standard ones.
- `VNCQualityControl.quality(for: .lowData)` is `.automatic`.
- `ARDEngine` treats `.lowData` as `.adaptive` in this task: `start()` and `setQuality(_:)` send `Encoding.standardAdaptive` for it. `ARDQuality.supportedPresets` stays as it is until Task 3.
- `marionettectl`: `--quality low` and its line in `usage`, and a `--script` step `quality:adaptive`, `quality:full` or `quality:low`, which calls `setPreset` in the running session. In Standard mode, `--trace` prints a line for each frame with the share of the display its damage covers.

- [ ] **Step 4: Run the packages' tests, and build the tool**

Run, at the same time: `swift test --package-path Packages/MarionetteKit`, `swift test --package-path Packages/SwiftVNCClient`, `swift test --package-path Packages/RemoteDesktopCore`, `swift build --package-path Tools/marionettectl`
Expected: every test passes, and the tool builds without a warning about a switch.

- [ ] **Step 5: Commit**

```bash
git add Packages Tools
git commit -m "Add Low Data to the qualities a computer can have"
```

---

### Task 2: When the next request may go

**Files:**
- Create: `Packages/AppleScreenSharing/Sources/AppleScreenSharing/UpdatePacer.swift`
- Modify: `ARDSessionCore.swift` (`SessionTiming`)
- Test: `Packages/AppleScreenSharing/Tests/AppleScreenSharingTests/UpdatePacerTests.swift` (new)

**Interfaces:**
- Produces:

```swift
/// When the next update request may go, while the viewer asks for each one itself.
struct UpdatePacer: Sendable {
    init(interval: Duration, answerLimit: Duration)
    mutating func requestSent(at now: ContinuousClock.Instant)
    /// An update ended, asked for or not: when the next request is due, or `nil` if one is waiting to go already.
    mutating func updateEnded(at now: ContinuousClock.Instant) -> ContinuousClock.Instant?
    /// Whether nothing has come for the limit since the last request.
    func isOverdue(at now: ContinuousClock.Instant) -> Bool
}
```

  and in `SessionTiming`: `lowDataRequestInterval = .milliseconds(125)` and `updateAnswerLimit = .seconds(2)`, the first with the measurement behind it.

- [ ] **Step 1: Write the failing tests**

```swift
@Suite struct UpdatePacerTests {
    private let start = ContinuousClock.now
    private func pacer() -> UpdatePacer {
        var pacer = UpdatePacer(interval: .milliseconds(125), answerLimit: .seconds(2))
        pacer.requestSent(at: start)
        return pacer
    }

    @Test func aRequestWaitsForTheIntervalSinceTheLast() {
        var pacer = pacer()
        #expect(pacer.updateEnded(at: start + .milliseconds(20)) == start + .milliseconds(125))
    }

    @Test func aRequestGoesAtOnceAfterAPause() {
        var pacer = pacer()
        #expect(pacer.updateEnded(at: start + .seconds(1)) == start + .seconds(1))
    }

    /// A Mac sends the strips that sharpen a picture without being asked.
    @Test func updatesNobodyAskedForBringNoExtraRequests() {
        var pacer = pacer()
        _ = pacer.updateEnded(at: start + .milliseconds(20))
        for strip in 1...14 { #expect(pacer.updateEnded(at: start + .milliseconds(20 + strip)) == nil) }
        pacer.requestSent(at: start + .milliseconds(125))
        #expect(pacer.updateEnded(at: start + .milliseconds(126)) == start + .milliseconds(250))
    }

    @Test func onlyAnUnansweredRequestIsOverdue() {
        var pacer = pacer()
        #expect(!pacer.isOverdue(at: start + .milliseconds(1999)))
        #expect(pacer.isOverdue(at: start + .seconds(2)))
        _ = pacer.updateEnded(at: start + .seconds(1))
        #expect(!pacer.isOverdue(at: start + .seconds(5)))
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --package-path Packages/AppleScreenSharing --filter UpdatePacerTests`
Expected: the build fails with "cannot find 'UpdatePacer' in scope".

- [ ] **Step 3: Implement `UpdatePacer` and add the two times**

- [ ] **Step 4: Run them again**

Run: `swift test --package-path Packages/AppleScreenSharing --filter UpdatePacerTests`
Expected: the four tests pass.

- [ ] **Step 5: Commit**

```bash
git add Packages/AppleScreenSharing
git commit -m "Work out when Low Data's next update request may go"
```

---

### Task 3: Low Data in a session

**Files:**
- Modify: `ARDEngine.swift` (`handle(_ event:)`, `writeAdaptive`, `armUpdates`, `setQuality`), `AppleScreenSharingBackend.swift` (`ARDQuality.supportedPresets`)
- Test: `Packages/AppleScreenSharing/Tests/AppleScreenSharingTests/ScriptedMac.swift`, `ScriptedMacTests.swift`

**Interfaces:**
- Consumes: `QualityPreset.lowData` from Task 1; `UpdatePacer` and the two times from Task 2
- Produces: `ARDQuality.supportedPresets == [.adaptive, .full, .lowData]`; in the scripted Mac, `func sendLayout(width: Int, height: Int)`, after which its screen has that size, and `func sendBrokenAdaptivePicture()`

- [ ] **Step 1: Write the failing tests**

All in `ScriptedMacTests.swift`, on the scripted Mac's 64 × 48 screen, with `request(transport, quality: .lowData)`. `messages` are the recorded `.updateRequest` and `.autoUpdate`, as in `updatesAreArmedForTheWholeScreenAndOffWhileSuspended`. `whole` is `.updateRequest(incremental: false, x: 0, y: 0, width: 64, height: 48)`, `next` the same with `incremental: true`, and `pixel` is `.autoUpdate(interval: 0, width: 1, height: 1)`. All but `anUnansweredRequestIsSentAgain` set `updateAnswerLimit` to a minute, so that no repeated request comes between.

| Test | Asserts |
|---|---|
| `lowDataAsksForThePictureAndArmsOnePixel` | `messages.prefix(2) == [pixel, whole]`; the first encodings are `Encoding.standardAdaptive`; the first frame is 64 × 48 |
| `lowDataAsksAgainAfterEachUpdate` | after the first picture `messages.last == next`; after a `repaint` there is one `next` more |
| `anUnansweredRequestIsSentAgain` (`updateAnswerLimit` 50 ms) | with nothing repainted, the number of `next` grows by at least 2 |
| `lowDataAsksForNothingInTheBackground` | after `suspend()`, the last message is `.autoUpdate(interval: .max, width: 64, height: 48)`, and a `repaint` followed by a bell the test waits for brings no request; the two messages after `resume()` are `[pixel, whole]` |
| `leavingLowDataHandsThePaceBackToTheMac`, for `.adaptive` and `.full` | after `setPreset`, `messages.suffix(2) == [whole, .autoUpdate(interval: 0, width: 64, height: 48)]`, and a `repaint` brings no request; still one connection |
| `choosingLowDataInARunningSessionTakesOverThePace` | from Adaptive, `messages` gains `[pixel, whole]`, then `next` after the picture |
| `aNewLayoutKeepsLowDatasPace` | after `sendLayout(width: 96, height: 64)`, `pixel` and a request for the whole 96 × 64 follow, then an incremental one of that size |
| `aBrokenAdaptivePictureKeepsLowDatasPace` | after `sendBrokenAdaptivePicture()`, the last encodings are `Encoding.standardFull`, `messages` gains `whole` and then `next`, and no `.autoUpdate` covers the whole screen |

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --package-path Packages/AppleScreenSharing --filter ScriptedMacTests`
Expected: the new tests fail, `lowDataAsksForThePictureAndArmsOnePixel` because the whole screen is armed. The others pass.

- [ ] **Step 3: Implement it in `ARDEngine`**

- **`armUpdates(requestingWholePicture:)`:** in Low Data and in front, arm interval 0 for 1 × 1, then request as today and tell the pacer. Adaptive and Full keep today's order, the request first. In the background, turn updates off as today.
- **`.updateEnded`:** after `publishDamage()`, ask the pacer and send the next incremental request when it is due. After each request, a task waits for `updateAnswerLimit` and sends it again if it is overdue. Both check first that the session is still in front, in Low Data and on the same layout.
- **`setQuality(_:)`:** send the encodings (`standardAdaptive` for Low Data). To or from Low Data, call `armUpdates(requestingWholePicture: true)`; between Adaptive and Full, send what is sent today.
- **`writeAdaptive(_:to:)`:** on a failure, keep `quality` when it is `.lowData`, send `Encoding.standardFull`, and tell the pacer of the request.

- [ ] **Step 4: Run the package's tests**

Run: `swift test --package-path Packages/AppleScreenSharing`
Expected: all pass, `updatesAreArmedForTheWholeScreenAndOffWhileSuspended` and `adaptiveQualityIsAskedForAndDecoded` unchanged.

- [ ] **Step 5: Commit**

```bash
git add Packages/AppleScreenSharing
git commit -m "Ask for each picture in Low Data instead of taking every one"
```

---

### Task 4: The picker and the menus

Read the `ui-review` skill first.

**Files:**
- Modify: `App/Marionette/Editor/ComputerEditorView.swift:256`, `App/Marionette/Session/SessionTools.swift:165`, `App/Marionette/MarionetteCommands.swift:158`, the String Catalogs of the app and `MarionetteKit`
- Test: `App/MarionetteUITests/SessionFlowTests.swift`

**Interfaces:**
- Consumes: both `title` properties from Task 1

- [ ] **Step 1: Write the failing UI tests**

```swift
func testLowDataCanBeChosenInAStandardSession() {
    let app = XCUIApplication.marionette(scenario: "standard", autoConnect: true)
    app.launch()
    XCTAssertTrue(app.waitForRemoteDisplay(containing: "Standard"))
    app.buttons["Quality"].waitToExist().tap()
    app.buttons["Low Data"].waitToExist().tap()
    app.buttons["Quality"].waitToExist().tap()
    XCTAssertTrue(app.buttons["Low Data"].waitToExist().isSelected)
}
```

`testTheEditorSaysWhereLowDataApplies`: in the editor of a computer in Automatic mode, open Display and choose Low Data; "Low Data applies in Standard mode." exists. Change the mode to Standard; it does not.

- [ ] **Step 2: Run them to see them fail**

Run: `Scripts/ui-test.sh ipad -only-testing:MarionetteUITests/SessionFlowTests/testLowDataCanBeChosenInAStandardSession -only-testing:MarionetteUITests/SessionFlowTests/testTheEditorSaysWhereLowDataApplies`
Expected: both fail because "Low Data" does not exist.

- [ ] **Step 3: Use the names, and add the footer**

The picker lists `ComputerConfiguration.Quality.allCases` by `title`; both menus use `QualityPreset.title` in place of their own two texts. The footer of the Display section shows the sentence while `quality == .lowData` and `effectiveMode != .standard`, in place of the one about Fit This Device. Then run `Scripts/sync-string-catalogs.py`, add the zh-Hans values, and remove the app's entries that are no longer used.

- [ ] **Step 4: Run the UI suite on both devices**

Run: `Scripts/ui-test.sh`
Expected: every test passes on the iPhone and the iPad. The script needs the iOS 27.0 simulator runtime; without it, report the suite as not run.

- [ ] **Step 5: Look at it**

Take screenshots of the editor with the footer and of the open Quality menu, on iPhone, iPad and iPhone Duo, in light and dark. Expected: "Low Data" and the footer are not cut off, and nothing moves when the footer appears apart from what is below it.

- [ ] **Step 6: Commit**

```bash
git add App Packages/MarionetteKit
git commit -m "Offer Low Data in a computer's settings and the Quality menu"
```

---

### Task 5: Against a Mac, and what was learned

Read the `live-testing` and `protocol-research` skills first.

**Files:**
- Modify: `Packages/AppleScreenSharing/Tests/AppleScreenSharingTests/LiveTests.swift`, `Docs/protocol/apple-screen-sharing.md`

**Interfaces:**
- Consumes: everything above; `marionettectl session <mac> --mode standard --quality low`, and its script steps `quality:` and `snap:`

- [ ] **Step 1: Extend the live test**

`adaptiveQualityShowsTheSamePictureAsFullQuality` expects the presets `[.adaptive, .full, .lowData]`, and ends with Low Data, compared with the same exact picture and at the same bound as Adaptive's second time:

```swift
try await quality.setPreset(.lowData)
let light = try #require(await Self.settledFrame(from: frames, quiet: .seconds(3), limit: .seconds(45)))
let similarity = Self.similarity(Self.colours(of: light), exact)
#expect(similarity > 30, "Low Data against Full: \(similarity) dB")
try await quality.setPreset(.adaptive)
#expect(await Self.settledFrame(from: frames, quiet: .seconds(3), limit: .seconds(45)) != nil)
```

- [ ] **Step 2: Run it**

Run: `.agents/skills/live-testing/scripts/one-session.sh Scripts/with-test-host.sh Scripts/test.sh --live`
Expected: the live tests pass, the extended one among them.

- [ ] **Step 3: Repeat the measurement**

On a Mac with a 4K or larger Retina screen. Write a small AppKit app for it, kept outside the repository, whose window fills the screen and which quits by itself after these steps. It writes down when each step begins, when its window is covered (`occlusionState`), and when its 60 Hz timer is more than 100 ms late:

| Step | What the window shows |
|---|---|
| Pointer | the arrow over its left half and the crosshair over its right; the script moves between them ten times, 450 ms apart |
| Scrolling, 36 s | 2600 lines of 14 pt text, moving 900 points a second |
| Animation, 6 s | 160 coloured circles drifting over a gradient that changes, at 60 pictures a second |
| Still, in a run of its own | 40 lines of the same text |

Keep both computers awake for each run with `caffeinate -d -u -t <seconds>`, and leave out a run in which the session reports `remoteScreenLocked`, the window was covered, or the viewer's load (`sysctl vm.loadavg`) was above its number of cores. Count the bytes `marionettectl` receives with `nettop -P -x -L <samples> -s 1 -J time,bytes_in -p <pid>`. Take the shapes and the complete pictures from what `--trace` prints; a complete picture is a frame whose damage covers at least three quarters of the display. Ping the router ten times a second meanwhile, to tell a pause of the network from one of the Mac.

- Three runs each of Adaptive and Low Data, in turn. Expected: scrolling in Low Data takes at most half of Adaptive's mean, no wait for a complete picture is longer than 1 s unless Adaptive has one as long in the run beside it, and at least 8 of the 10 shapes arrive.
- One run that starts in Adaptive and changes with `quality:low` before the first step. Expected: scrolling takes as little as in the Low Data runs.
- One still run: a `snap:` in Low Data, one in Adaptive and one in Full, each 4 s after the change. Expected: inside the window, Low Data is within 1 dB of Adaptive, both against Full.

If any of this fails, stop and go back to the design with the figures.

- [ ] **Step 4: Use it**

In the app, on an iPad or its simulator, against the same Mac in Low Data: type a paragraph, drag a window, select text, scroll a long page, change to Adaptive and back, leave the app for a minute and return. Expected: nothing stays out of date on the screen. Write down how the motion feels. Do the same over a phone's cellular connection if the Mac can be reached that way; if not, report it as not tested.

- [ ] **Step 5: Write down the protocol facts**

In the protocol reference, each with the machine and macOS version it was seen on:
- "Update arming": the interval is ignored for Adaptive pictures. Turned off, the Mac answers requests, but most cursor shapes do not come. Armed for one pixel, the shapes come, and so do the strips that refine the picture, unasked; complete pictures come one for each request. Arming a smaller area replaces the larger one.
- "Adaptive quality": with updates off altogether, full-size scrolling at 125 ms between requests took as much as automatic updates; with one pixel armed, about 60 % less.
- A new section, "Scaling (`SetServerScaling`, `0x08`)": at 0.5, a layout of half the pixels and pictures of that size follow, the layout within about 0.1 s; at 1, the whole size comes back.

- [ ] **Step 6: Run everything**

Run: `Scripts/test.sh`, then the `project-review` skill on the finished branch.
Expected: every package passes, and what the review reports is resolved.

- [ ] **Step 7: Commit**

```bash
git add Packages/AppleScreenSharing Docs/protocol
git commit -m "Check Low Data against a Mac and record what it showed"
```
