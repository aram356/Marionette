# Low Data Quality Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A third Standard mode quality, Low Data, that receives at most half of Adaptive's data while the screen scrolls.

**Architecture:** `RemoteDesktopCore` gains a `QualityPreset` case. In `AppleScreenSharing`, a value type without I/O, `UpdatePacer`, says when the next update request may go, and `ARDEngine` sends it in place of having the Mac push updates. `MarionetteKit` stores and names the choice, and the app lists it.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing, XCTest for UI tests. No new dependency.

**Spec:** [Docs/superpowers/specs/2026-12-29-low-data-quality-design.md](../specs/2026-12-29-low-data-quality-design.md)

## Global Constraints

- Low Data uses `Encoding.standardAdaptive` at the picture's full size. An incremental request goes no sooner than 125 ms after the request before it. The request for the whole picture that goes with an arming is sent at once.
- Automatic updates in Low Data: interval 0 over the pixel at 0, 0 (width 1, height 1), sent before the request for the whole picture.
- No update begins within 2 s of a request: send it again. While an update is arriving, nothing is repeated, even if updates are armed again in the middle of it.
- At most one request waits to be sent. Every arming, the background, leaving Low Data and the end of the session cancel it.
- Texts, exactly: "Low Data" and "Low Data applies in Standard mode." Each new string has a zh-Hans value, which a native speaker should check.
- High Performance and plain VNC keep the qualities they offer today, in a session and in the settings of a computer known to be a plain VNC server.
- Adaptive and Full send the same messages as before this change.
- `RemoteDesktopCore` changes by adding; every exhaustive `switch` in `Packages/`, `App/` and `Tools/` handles the new case.
- Code, comments and tests follow `Docs/coding-guide.md`: timing constants live in `SessionTiming` with the measurement behind them, and tests poll with `until`, never sleep.
- Every commit ends with the `Assisted-by` lines that "Attribution" in [CONTRIBUTING.md](../../../CONTRIBUTING.md) asks for: one for each AI model that worked on it, by its real name, and no `Co-authored-by`. The commands below show only the subject.

## Review Focus

1. The app goes to the background in Low Data and comes back, even within 125 ms or with a broken picture arriving meanwhile: nothing is requested until the return, and the pace starts afresh then. (Task 3)
2. The Mac's resolution changes, or the person picks another display: the new picture appears, still at Low Data's pace. (Task 3)
3. A request is never answered, or its answer takes longer than 2 s on a slow connection, even while the layout or the quality changes: the picture goes on, and requests do not pile up. (Tasks 2 and 3)
4. The Mac sends updates nobody asked for, as it does to sharpen the picture: requests stay 125 ms apart. (Task 2)
5. A computer saved with Low Data connects in High Performance, where nothing changes, or turns out to speak plain VNC, where it connects at Adaptive, the menu marks Adaptive, and its settings stop offering Low Data. (Tasks 3, 1 and 4)

## Files

| File | Change |
|---|---|
| `Packages/RemoteDesktopCore/Sources/RemoteDesktopCore/Capabilities.swift` | `QualityPreset.lowData` |
| `Packages/MarionetteKit/Sources/MarionetteKit/ComputerConfiguration.swift` | `Quality.lowData`, `Quality.preset`; which qualities a computer is offered, and which is shown |
| `Packages/MarionetteKit/Sources/MarionetteKit/Presentation.swift` | names of the qualities |
| `Packages/MarionetteKit/Sources/MarionetteKit/SessionModel.swift` | the session's quality from the computer's, and what is shown when it is not offered |
| `Packages/RemoteDesktopCore/Sources/RemoteDesktopSimulated/SimulationScenario.swift`, `SimulatedCapabilities.swift` | the qualities each scenario offers |
| `Packages/SwiftVNCClient/Sources/VNCBackend/VNCBackend.swift` | Low Data means Adaptive |
| `Packages/AppleScreenSharing/Sources/AppleScreenSharing/UpdatePacer.swift` | new: when the next request may go |
| `Packages/AppleScreenSharing/Sources/AppleScreenSharing/ARDEngine.swift` | sends the requests |
| `Packages/AppleScreenSharing/Sources/AppleScreenSharing/ARDSessionCore.swift` | two times and a clock in `SessionTiming`; the request that waits, cancelled when the session ends |
| `Packages/AppleScreenSharing/Sources/AppleScreenSharing/AppleScreenSharingBackend.swift` | `ARDQuality` offers the preset |
| `App/Marionette/Editor/ComputerEditorView.swift`, `Session/SessionTools.swift`, `MarionetteCommands.swift` | the picker and the two menus |
| `App/Marionette/Resources/Localizable.xcstrings`, `Packages/MarionetteKit/Sources/MarionetteKit/Resources/Localizable.xcstrings` | the new texts, and the qualities' names moved from the first to the second |
| `Tools/marionettectl/Sources/marionettectl/Session.swift`, `main.swift` | `--quality low`, changing the quality from a script, and how much of the display each frame changes |
| `Docs/protocol/apple-screen-sharing.md` | what the measurements showed |
| `README.md` | Standard mode's qualities |

---

### Task 1: The choice, its names and where it does not apply

**Files:**
- Modify: `Capabilities.swift`, `ComputerConfiguration.swift`, `Presentation.swift`, `SessionModel.swift`, `SimulationScenario.swift`, `SimulatedCapabilities.swift`, `VNCBackend.swift`, `ARDEngine.swift` (`setQuality`, `start`), `Session.swift` and `main.swift` of `marionettectl` (paths above)
- Test: `Packages/MarionetteKit/Tests/MarionetteKitTests/PresentationTests.swift`, `LibraryTests.swift`, `SessionModelTests.swift`; `Packages/SwiftVNCClient/Tests/VNCBackendTests/VNCBackendTests.swift`

**Interfaces:**
- Produces:
  - `QualityPreset.lowData`, last in the enum
  - `ComputerConfiguration.Quality.lowData`, raw value `"lowData"`, last in the enum
  - `ComputerConfiguration.Quality.preset: QualityPreset`
  - `QualityPreset.title: String`: "Adaptive Quality", "Full Quality", "Low Data"
  - `ComputerConfiguration.Quality.title: String`: "Adaptive", "Full", "Low Data"
  - `ComputerConfiguration.offeredQualities: [Quality]`, what the settings list: all of them, or Adaptive and Full when `isKnownVNCServer`
  - `ComputerConfiguration.effectiveQuality: Quality`, what the settings show as chosen: `quality`, or Adaptive where that is not offered
  - `ComputerConfiguration.mayIgnoreLowData: Bool`: `effectiveQuality` is Low Data and `effectiveMode` is not Standard
  - `SimulationScenario.qualityPresets: [QualityPreset]`, all of them unless a scenario says otherwise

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

@Test func aKnownVNCServerIsNotOfferedLowData() {
    var computer = ComputerConfiguration(host: "a.local", backendID: BackendID.vnc)
    computer.quality = .lowData
    #expect(computer.offeredQualities == [.adaptive, .full])
    #expect(computer.effectiveQuality == .adaptive)
    #expect(!computer.mayIgnoreLowData)
    computer.backendID = BackendID.appleScreenSharing
    #expect(computer.offeredQualities == [.adaptive, .full, .lowData])
    #expect(computer.effectiveQuality == .lowData, "the user's own choice is kept for when it turns out to be a Mac")
    #expect(computer.mayIgnoreLowData)
    computer.tunnel.isEnabled = true
    #expect(computer.effectiveQuality == .lowData)
    #expect(!computer.mayIgnoreLowData, "a tunnel allows Standard mode only, which has it")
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
// aComputerThatTurnsOutToBeAMacUsesItsLowData: a computer with .lowData and backendID "vnc", scenario "standard"
#expect(model.quality == .lowData)
```

`VNCBackendTests.swift`: add `(.lowData, [Int32(-24)])` to the arguments of `theChosenQualityIsWhatTheServerIsAskedFor`.

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --package-path Packages/MarionetteKit --filter "eachQualityHasAName|aComputersLowDataChoiceIsKept|aKnownVNCServerIsNotOffered|aSessionStartsAtTheComputersQuality|aQualityTheSessionDoesNotOffer|aComputerThatTurnsOutToBeAMac"`
Expected: the build fails with "type 'QualityPreset' has no member 'lowData'".

- [ ] **Step 3: Add the cases, the mapping and the names**

- `SessionModel.init` takes `computer.quality.preset`, not the quality shown in the settings: every connection first asks a computer last found to be a VNC server whether it is a Mac, and if it is, the kept choice applies.
- `SessionModel.setFeatures(_:)`: when the new presets are not empty and do not contain `quality`, `quality` becomes `.adaptive`. Empty presets (High Performance) leave it, so that a later fall back to Standard still uses it.
- `SimulationScenario.genericVNC`, which the `vnc` scenario starts from, sets `qualityPresets` to `[.adaptive, .full]`. `SimulatedQuality` gets its presets from the scenario instead of listing all of them.
- `VNCQualityControl.quality(for: .lowData)` is `.automatic`.
- `ARDEngine` treats `.lowData` as `.adaptive` in this task: `start()` and `setQuality(_:)` send `Encoding.standardAdaptive` for it. `ARDQuality.supportedPresets` stays as it is until Task 3.
- `marionettectl`: `--quality low` and its line in `usage`, and a `--script` step `quality:adaptive`, `quality:full` or `quality:low`, which calls `setPreset` in the running session. In Standard mode, `--trace` prints a line for each frame with the display it is of and the share of that display its damage covers.

- [ ] **Step 4: Run the packages' tests, and build the tool**

Run, at the same time: `swift test --package-path Packages/MarionetteKit`, `swift test --package-path Packages/SwiftVNCClient`, `swift test --package-path Packages/RemoteDesktopCore`, `swift build --package-path Tools/marionettectl`
Expected: every test passes, and the tool builds without a warning about a switch.

- [ ] **Step 5: Commit, with the `Assisted-by` lines**

```bash
git add Packages Tools
git commit -m "Add Low Data to the qualities a computer can have"
```

---

### Task 2: When the next request may go

**Files:**
- Create: `Packages/AppleScreenSharing/Sources/AppleScreenSharing/UpdatePacer.swift`
- Modify: `ARDSessionCore.swift` (`SessionTiming`, `PointerNudgeClock`)
- Test: `Packages/AppleScreenSharing/Tests/AppleScreenSharingTests/UpdatePacerTests.swift` (new); `TestSupport.swift` and `InputAndDragTests.swift` for the clock's new name

**Interfaces:**
- Produces:

```swift
/// When the next update request goes, while the viewer asks for each one itself. Every arming starts a new one.
struct UpdatePacer: Sendable {
    /// `isReceiving` says whether an update has begun and not yet ended.
    init(interval: Duration, answerLimit: Duration, isReceiving: Bool)
    /// When the next request goes: once one is due after an update, or to repeat one that nothing
    /// answers. `nil` while an update is arriving and none is due.
    private(set) var next: ContinuousClock.Instant?
    /// Whether `next` repeats a request that nothing has answered.
    private(set) var isRepeat: Bool
    mutating func requestSent(at now: ContinuousClock.Instant)
    mutating func updateBegan()
    /// An update ended, asked for or not.
    mutating func updateEnded(at now: ContinuousClock.Instant)
}
```

  and in `SessionTiming`: `lowDataRequestInterval = .milliseconds(125)`, with the measurement behind it; `updateAnswerLimit = .seconds(2)`; and `updateClock = SessionClock()`. `SessionClock` is `PointerNudgeClock` renamed, since it now times two things; `SteppedTime.nudgeClock` in the tests becomes `clock`.

- [ ] **Step 1: Write the failing tests**

```swift
@Suite struct UpdatePacerTests {
    private let start = ContinuousClock.now
    private func at(_ milliseconds: Int) -> ContinuousClock.Instant { start + .milliseconds(milliseconds) }
    private func pacer() -> UpdatePacer {
        var pacer = UpdatePacer(interval: .milliseconds(125), answerLimit: .seconds(2), isReceiving: false)
        pacer.requestSent(at: at(0))
        return pacer
    }

    @Test func aRequestWaitsForTheIntervalSinceTheLast() {
        var pacer = pacer()
        pacer.updateEnded(at: at(20))
        #expect(pacer.next == at(125))
        #expect(!pacer.isRepeat)
    }

    @Test func aRequestGoesAtOnceAfterAPause() {
        var pacer = pacer()
        pacer.updateEnded(at: at(1000))
        #expect(pacer.next == at(1000))
    }

    /// A Mac sends the strips that sharpen a picture without being asked.
    @Test func updatesNobodyAskedForBringNoExtraRequests() {
        var pacer = pacer()
        for strip in 0...14 {
            pacer.updateBegan()
            pacer.updateEnded(at: at(20 + strip))
            #expect(pacer.next == at(125))
        }
        pacer.requestSent(at: at(125))
        pacer.updateEnded(at: at(126))
        #expect(pacer.next == at(250))
    }

    @Test func aRequestNothingAnswersIsRepeated() {
        var pacer = pacer()
        #expect(pacer.next == at(2000))
        #expect(pacer.isRepeat)
        pacer.requestSent(at: at(2000))
        #expect(pacer.next == at(4000))
    }

    /// On a slow connection the first picture can take longer than the limit.
    @Test func aRequestIsNotRepeatedWhileAnUpdateArrives() {
        var pacer = pacer()
        pacer.updateBegan()
        #expect(pacer.next == nil)
        pacer.updateEnded(at: at(9000))
        #expect(pacer.next == at(9000))
        pacer.updateBegan()
        #expect(pacer.next == at(9000), "one that is due does not wait for the end of an update")
        pacer.requestSent(at: at(9000))
        #expect(pacer.next == nil)
    }

    /// A layout, a broken picture or a change of quality can come in the middle of an update.
    @Test(arguments: [(20, 125), (10_000, 10_000)])
    func aPacerStartedDuringAnUpdateWaitsForItsEnd(end: Int, next: Int) {
        var pacer = UpdatePacer(interval: .milliseconds(125), answerLimit: .seconds(2), isReceiving: true)
        pacer.requestSent(at: at(0))
        #expect(pacer.next == nil)
        pacer.updateEnded(at: at(end))
        #expect(pacer.next == at(next))
        #expect(!pacer.isRepeat)
    }
}
```

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --package-path Packages/AppleScreenSharing --filter UpdatePacerTests`
Expected: the build fails with "cannot find 'UpdatePacer' in scope".

- [ ] **Step 3: Implement `UpdatePacer`, add the two times and the clock, and rename `PointerNudgeClock`**

- [ ] **Step 4: Run them again**

Run: `swift test --package-path Packages/AppleScreenSharing --filter "UpdatePacerTests|InputAndDragTests"`
Expected: the six new tests pass, and those that step the pointer's clock still do.

- [ ] **Step 5: Commit, with the `Assisted-by` lines**

```bash
git add Packages/AppleScreenSharing
git commit -m "Work out when Low Data's next update request may go"
```

---

### Task 3: Low Data in a session

**Files:**
- Modify: `ARDEngine.swift` (`handle(_ event:)`, `writeAdaptive`, `armUpdates`, `setQuality`), `ARDSessionCore.swift` (`Shared`, `finish(_:)`), `AppleScreenSharingBackend.swift` (`ARDQuality.supportedPresets`)
- Test: `Packages/AppleScreenSharing/Tests/AppleScreenSharingTests/ScriptedMac.swift`, `ScriptedMacTests.swift`

**Interfaces:**
- Consumes: `QualityPreset.lowData` from Task 1; `UpdatePacer`, the two times and `updateClock` from Task 2
- Produces:
  - `ARDQuality.supportedPresets == [.adaptive, .full, .lowData]`
  - `ARDSessionCore.Shared.updateRequest: Task<Void, Never>?`, the one request that waits to be sent
  - in `--trace`, a line for each of Low Data's requests, those for the whole picture included. It says what was asked, how many milliseconds after the last one, rounded down, by `updateClock`, and whether an update was arriving
  - in `--trace`, the position of each display in the `layout:` line: "3840 × 2160 at 0, 0"
  - in the scripted Mac: `func sendLayout(width: Int, height: Int)`, after which its screen has that size; `func sendBrokenAdaptivePicture()`; `func openUpdate()`, which begins an update and leaves it open, and `func closeUpdate()`, which ends it with a `lastRect` rectangle. While it is open, pointer positions, layouts and broken pictures go into it, and everything else the Mac sends, its answers included, waits for the end

- [ ] **Step 1: Write the failing tests**

All in `ScriptedMacTests.swift`, on the scripted Mac's 64 × 48 screen, with `request(transport, quality: .lowData)`. `messages` are the recorded `.updateRequest` and `.autoUpdate`, as in `updatesAreArmedForTheWholeScreenAndOffWhileSuspended`. `whole` is `.updateRequest(incremental: false, x: 0, y: 0, width: 64, height: 48)`, `next` the same with `incremental: true`, `pixel` is `.autoUpdate(interval: 0, width: 1, height: 1)`, `all` the same over 64 × 48, and `off` is `.autoUpdate(interval: .max, width: 64, height: 48)`.

`updateClock` is a `SteppedTime`, so nothing is sent until the test moves the time. Each test compares the whole list of `messages`. Where nothing should have been sent, the list ends with a later message that must come, and a request that should not have gone shows up before it. Waiting for a bell would not prove that none was sent.

The two tests that open an update need one check more. A request repeated during the update looks like the one that is due at its end, so the lists are the same with and without the fault. These tests therefore send a pointer position into the open update, after the arming where there is one. Once it has arrived, `updateRequest` must be `nil`: nothing waits to be sent.

| Test | What happens | `messages` |
|---|---|---|
| `lowDataAsksForThePictureAndArmsOnePixel` | the first frame, which is 64 × 48; the first encodings are `Encoding.standardAdaptive` | `[pixel, whole]` |
| `lowDataAsksAgainAfterEachUpdate` | 125 ms pass; a `repaint`; 125 ms pass | `[pixel, whole, next, next]` |
| `anUnansweredRequestIsRepeatedAndALateAnswerBringsOneMore` | 125 ms pass; 2 s pass, twice; a `repaint`, which is the late answer; 125 ms pass; 2 s pass | `[pixel, whole]`, then one `next` for each of the five |
| `anUpdateStillArrivingIsNotAskedForAgain` | 125 ms pass; `openUpdate()`; nothing waits; 10 s pass; `closeUpdate()`; 2 s pass | `[pixel, whole, next, next, next]`: none during the 10 s |
| `armingDuringAnUpdateWaitsForItsEnd`, for the same layout sent again, for `sendBrokenAdaptivePicture()`, for `setPreset(.lowData)` from Adaptive, and for the background and back | `openUpdate()`; Low Data is armed inside it, in that way; nothing waits; 10 s pass; `closeUpdate()`; 2 s pass; `suspend()` | `[pixel, whole]`, or `[whole, all]` from Adaptive; `[off]` for the background; then `[pixel, whole, next, next, off]` |
| `armingAgainEndsTheWaitOfBefore`, for the background and back, for Adaptive and back, and for the same layout sent again | at 40 ms it leaves, at 100 ms Low Data is armed again, and its picture comes; at 125 ms a `repaint` has brought no request; at 225 ms one goes; `suspend()` | `[pixel, whole]`, then `[off]`, `[whole, all]` or nothing, then `[pixel, whole, next, off]` |
| `lowDataAsksForNothingInTheBackground` | `suspend()`; a `repaint` and a pointer position the test waits for; 10 s pass; `resume()` | `[pixel, whole, off, pixel, whole]` |
| `aPictureBrokenInTheBackgroundIsAskedForOnReturn` | `suspend()`; `sendBrokenAdaptivePicture()`, and the last encodings are `Encoding.standardFull`; 10 s pass; `resume()`, and its picture comes; 125 ms pass | `[pixel, whole, off, off, pixel, whole, next]` |
| `aBrokenAdaptivePictureKeepsLowDatasPace` | `sendBrokenAdaptivePicture()`, and the last encodings are `Encoding.standardFull`; the new picture; 125 ms pass | `[pixel, whole, pixel, whole, next]` |
| `leavingLowDataHandsThePaceBackToTheMac`, for `.adaptive` and `.full` | `setPreset`; a `repaint`; 10 s pass; `suspend()`; still one connection | `[pixel, whole, whole, all, off]` |
| `choosingLowDataInARunningSessionTakesOverThePace` | from Adaptive, `setPreset(.lowData)`; its picture; 125 ms pass | `[whole, all, pixel, whole, next]` |
| `aNewLayoutKeepsLowDatasPace` | `sendLayout(width: 96, height: 64)`; its picture; 125 ms pass | `[pixel, whole, pixel]`, then a request for the whole 96 × 64 and an incremental one of that size |
| `theTraceSaysHowLongAfterTheLastEachRequestWent`, which also collects what `diagnostics` gets | 125 ms pass; 2 s pass; 40.9 ms pass; the same layout sent again, and a pointer position the test waits for | `[pixel, whole, next, next, pixel, whole]` |
| `endingTheSessionLeavesNoRequestWaiting` | `updateRequest` is not `nil`; a `repaint`; `disconnect()` | `updateRequest` is `nil` |

The lines that `theTraceSaysHowLongAfterTheLastEachRequestWent` expects, beside one that begins "layout: 64 × 48 at 0, 0":

```text
Low Data: asked for the whole picture, while an update arrives
Low Data: asked for changes, 125 ms after the last request
Low Data: asked again, 2000 ms after the last request
Low Data: asked for the whole picture, 40 ms after the last request, while an update arrives
```

`highPerformanceIgnoresLowData`, in `ScriptedHighPerformanceTests`: a session with `quality` `.lowData` arms the whole screen and never `pixel`.

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --package-path Packages/AppleScreenSharing --filter "ScriptedMacTests|highPerformanceIgnoresLowData"`
Expected: the build fails because `Shared` has no `updateRequest`. With that property added and never set, the new tests fail, `lowDataAsksForThePictureAndArmsOnePixel` because the whole screen is armed. `highPerformanceIgnoresLowData` and the tests from before pass.

- [ ] **Step 3: Implement it in `ARDEngine`**

- **`armUpdates(requestingWholePicture:)`** begins by cancelling `updateRequest` and dropping the pacer, whatever the quality. In Standard mode, in Low Data and in front, it then arms interval 0 for 1 × 1, requests as today, and starts a new `UpdatePacer` with that request, giving it `isReceivingUpdate`. Adaptive, Full and High Performance keep today's order, the request first. High Performance has to be told apart here because a session keeps the computer's quality in that mode too. In the background, updates are turned off as today, and there is no pacer.
- **`isReceivingUpdate`**, a property of the engine, is set at every `.updateBegan` and cleared at every `.updateEnded`, in every quality and in the background too. It outlives the pacers. A layout and a broken picture are handled in the middle of an update, and a change of quality or a return can fall into one; a pacer that did not know would repeat its request after 2 s while the update is still arriving.
- **`.updateBegan` and `.updateEnded`** also tell the pacer, the latter after `publishDamage()`. Whenever `next` changes, `updateRequest` is cancelled and, unless the session has ended, replaced by a task that sleeps until `next` by `updateClock`. That one task serves both the paced request and the repeat.
- **When the task wakes**, back on the engine, it sends nothing if it was cancelled, if the session is in the background, or if the pacer's `next` is `nil` or later than now. Otherwise it sends the incremental request for the current layout, notes it for `--trace`, and tells the pacer.
- **The trace** goes through `ARDSessionCore.note`. The engine keeps the time of Low Data's last request itself, since a pacer ends at every arming and a request sent too soon after one has to show too.
- **`finish(_:)`** cancels `updateRequest` and sets it to `nil` where it does the same for `pointerNudge`; every end of a session passes there.
- **`setQuality(_:)`:** send the encodings (`standardAdaptive` for Low Data). To or from Low Data, call `armUpdates(requestingWholePicture: true)`; between Adaptive and Full, send what is sent today.
- **`writeAdaptive(_:to:)`:** on a failure in Low Data, keep `quality`, send `Encoding.standardFull` and call `armUpdates(requestingWholePicture: true)`. In front that asks for the whole picture and starts the pace afresh. In the background it asks for nothing, and `resume()` asks for the whole picture as it always does. Adaptive's own recovery stays as it is: it sends its request in the background too, which this plan leaves alone.

- [ ] **Step 4: Run the package's tests**

Run: `swift test --package-path Packages/AppleScreenSharing`
Expected: all pass, `updatesAreArmedForTheWholeScreenAndOffWhileSuspended` and `adaptiveQualityIsAskedForAndDecoded` unchanged.

- [ ] **Step 5: Commit, with the `Assisted-by` lines**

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
- Consumes: both `title` properties, `offeredQualities`, `effectiveQuality` and `mayIgnoreLowData` from Task 1

- [ ] **Step 1: Write the failing UI tests**

```swift
@MainActor
func testLowDataCanBeChosenInAStandardSession() {
    let app = XCUIApplication.marionette(scenario: "standard", autoConnect: true)
    XCTAssertTrue(app.waitForRemoteDisplay(containing: "Standard"))
    app.tool("Quality").tap()
    app.buttons["Low Data"].waitToExist().tap()
    app.tool("Quality").tap()
    XCTAssertTrue(app.buttons["Low Data"].waitToExist().isSelected)
}

/// The demo library's Build Server was last found to be a plain VNC server.
@MainActor
func testAPlainVNCServerIsNotOfferedLowData() {
    let app = XCUIApplication.marionette()
    app.buttons["computer-Build Server"].waitToExist().press(forDuration: 1.0)
    app.buttons["Edit"].waitToExist().tap()
    app.element("address").waitToExist()
    let display = app.staticTexts["Display"]
    for _ in 0..<4 where !display.isHittable { app.swipeUp() }
    display.waitToExist().tap()
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Quality")).firstMatch.waitToExist().tap()
    app.buttons["Full"].waitToExist()
    XCTAssertFalse(app.buttons["Low Data"].exists)
}
```

`marionette(…)` launches the app. Quality is not among the tools the toolbar starts with, so it is in the More menu, which `tool(_:)` opens.

`testTheEditorSaysWhereLowDataApplies`, also `@MainActor`: in the editor of a computer in Automatic mode, open Display and choose Low Data; "Low Data applies in Standard mode." exists. Change the mode to Standard; it does not.

- [ ] **Step 2: Run them to see them fail**

Run: `Scripts/ui-test.sh ipad -only-testing:MarionetteUITests/SessionFlowTests/testLowDataCanBeChosenInAStandardSession -only-testing:MarionetteUITests/SessionFlowTests/testTheEditorSaysWhereLowDataApplies -only-testing:MarionetteUITests/SessionFlowTests/testAPlainVNCServerIsNotOfferedLowData`
Expected: the first two fail because "Low Data" does not exist, the first of them with the Quality menu open. The third passes already; it is there for the picker of Step 3. A failure to find "Quality" is a fault in the test: correct that before going on.

- [ ] **Step 3: Use the names, and add the footer**

The picker lists `configuration.offeredQualities` by `title`. It shows `effectiveQuality` and writes `quality`, the way `displayBinding` does for the picker above it. Both menus use `QualityPreset.title` in place of their own two texts. The footer of the Display section shows the sentence while `mayIgnoreLowData`, in place of the one about Fit This Device.

Then bring the String Catalogs in line. The script reads what the compiler extracted, so build first:

```bash
xcodebuild build -project Marionette.xcodeproj -scheme Marionette \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath DerivedData
Scripts/sync-string-catalogs.py
```

Expected: `MarionetteKit`'s catalog gains the qualities' names and the app's gains the sentence. The script lists "Adaptive", "Full", "Adaptive Quality" and "Full Quality" as stale in the app's catalog, kept for their translations: copy their zh-Hans values to the new entries and delete the old ones. Add zh-Hans values for the new texts.

- [ ] **Step 4: Run the UI suite on both devices**

Run: `Scripts/ui-test.sh`
Expected: every test passes on the iPhone and the iPad. The script needs the iOS 27.0 simulator runtime; without it, report the suite as not run.

- [ ] **Step 5: Look at it**

Take screenshots of the editor with the footer and of the open Quality menu, on iPhone, iPad and iPhone Duo, in light and dark. Expected: "Low Data" and the footer are not cut off, and nothing moves when the footer appears apart from what is below it.

- [ ] **Step 6: Commit, with the `Assisted-by` lines**

```bash
git add App Packages/MarionetteKit
git commit -m "Offer Low Data in a computer's settings and the Quality menu"
```

---

### Task 5: Against a Mac, and what was learned

Read the `live-testing` and `protocol-research` skills first.

**Files:**
- Modify: `Packages/AppleScreenSharing/Tests/AppleScreenSharingTests/LiveTests.swift`, `Docs/protocol/apple-screen-sharing.md`, `README.md`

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
| Standing still, 10 s, right after the scrolling | the text where the scrolling left it, with nothing on the screen moving |
| Still, in a run of its own | 40 lines of the same text |

Keep both computers awake for each run with `caffeinate -d -u -t <seconds>`, and leave out a run in which the session reports `remoteScreenLocked`, the window was covered, or the viewer's load (`sysctl vm.loadavg`) was above its number of cores. Count the bytes `marionettectl` receives with `nettop -P -x -L <samples> -s 1 -J time,bytes_in -p <pid>`. Take the shapes and the complete pictures from what `--trace` prints; a complete picture is a frame whose damage covers at least three quarters of the display. Ping the router ten times a second meanwhile, to tell a pause of the network from one of the Mac.

- Three runs each of Adaptive and Low Data, in turn. Expected: scrolling in Low Data takes at most half of Adaptive's mean, no wait for a complete picture is longer than 1 s unless Adaptive has one as long in the run beside it, and at least 8 of the 10 shapes arrive.
- One run that starts in Adaptive and changes with `quality:low` before the first step. Expected: scrolling takes as little as in the Low Data runs.
- One still run: a `snap:` in Low Data, one in Adaptive and one in Full, each 4 s after the change. Expected: inside the window, Low Data is within 1 dB of Adaptive, both against Full.

If any of this fails, stop and go back to the design with the figures.

- [ ] **Step 4: Measure it on a slow connection**

The same app and the same rules for leaving out a run, with only the scrolling and the standing still. `marionettectl` slows the connection to 4 Mbit/s and adds 100 ms each way:

Run: `.agents/skills/live-testing/scripts/one-session.sh Scripts/with-test-host.sh <script>`, where the script starts the app on the Mac and runs `marionettectl session "$MARIONETTE_TEST_HOST" --mode standard --quality low --tcp-bandwidth 4000 --tcp-delay 100 --trace --seconds 60 --timeout 90`, and `--quality adaptive` in every second run.

Three runs each of Low Data and Adaptive, in turn. Write down for each: the bytes received, the times and number of requests and of repeated ones, the complete pictures a second and the longest wait for one, and how long the screen takes to settle. It has settled at the last update that is followed by 2 s without one, counted from when the scrolling stops. Expected in every Low Data run, beside the Adaptive run that follows it:

- at least as many complete pictures a second as Adaptive
- no wait for one longer than 2 s, unless Adaptive has one as long
- settled within 4 s, unless Adaptive takes as long
- in the trace, at least 125 ms before each "asked for changes", and at least 2000 ms before each "asked again", which never says "while an update arrives". Judge this by the milliseconds in the line, not by the time in front of it, which goes in steps of 10 ms. A request for the whole picture may go at any time

If any of this fails, stop and go back to the design with the figures. This step is required. If no Mac can be reached for it, Low Data is not finished.

- [ ] **Step 5: Measure it with two displays**

Standard mode shows all of a Mac's displays side by side unless the person picks one. On a Mac with two physical displays, run `marionettectl` as in Step 3 with `--physical all`. The app opens a window on each display, and both scroll at once for 36 s. The pointer step comes before that. Two runs each of Adaptive and Low Data, in turn.

Write down where the `layout:` line puts each display, and whether one of them covers pixel 0, 0, which is the one Low Data arms. Count complete pictures for each display: a frame that changes at least three quarters of that display. Expected:

- scrolling in Low Data takes at most half of Adaptive's mean
- on each display, no wait for a complete picture longer than 1 s, unless Adaptive has one as long in the run beside it
- at least 8 of the 10 pointer shapes arrive

If any of this fails, stop and go back to the design with the figures. The same goes for an arrangement in which no display covers pixel 0, 0 and the shapes stop coming. A smaller display to the left of the main one and lower than it may be such an arrangement; try it only if the Mac's owner agrees to arrange the displays that way.

Without a Mac that has two displays, report this step as not tested, in the pull request and in the protocol reference.

- [ ] **Step 6: Use it**

In the app, on an iPad or its simulator, against the same Mac in Low Data: type a paragraph, drag a window, select text, scroll a long page, change to Adaptive and back, leave the app for a minute and return. Expected: nothing stays out of date on the screen. Write down how the motion feels. Do the same over a phone's cellular connection if the Mac can be reached that way; if not, report it as not tested. It adds to Step 4 and does not replace it.

- [ ] **Step 7: Write down the protocol facts**

In the protocol reference, each with the machine and macOS version it was seen on:
- "Update arming": the interval is ignored for Adaptive pictures. Turned off, the Mac answers requests, but most cursor shapes do not come. Armed for one pixel, the shapes come, and so do the strips that refine the picture, unasked; complete pictures come one for each request. Arming a smaller area replaces the larger one.
- "Adaptive quality": with updates off altogether, full-size scrolling at 125 ms between requests took as much as automatic updates; with one pixel armed, about 60 % less.
- A new section, "Scaling (`SetServerScaling`, `0x08`)": at 0.5, a layout of half the pixels and pictures of that size follow, the layout within about 0.1 s; at 1, the whole size comes back.

- [ ] **Step 8: Name it in the README**

Under "Features", Standard mode becomes: "*Standard*: Full, Adaptive or Low Data quality, any of the Mac's physical displays, and curtain mode." The line about VNC servers stays.

- [ ] **Step 9: Run everything**

Run: `Scripts/test.sh`, then the `project-review` skill on the finished branch.
Expected: every package passes, and what the review reports is resolved.

- [ ] **Step 10: Commit, with the `Assisted-by` lines**

```bash
git add Packages/AppleScreenSharing Docs/protocol README.md
git commit -m "Check Low Data against a Mac and record what it showed"
```
