# Searching the network only when asked: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Search the local network only when the person asks, or has turned on a setting that does.

**Architecture:** `LibraryModel` owns the search: when it starts, how long it lasts, what stays on screen
and the two settings. `LibraryView` and `SettingsView` call it and hold no search logic.
`BonjourDiscoveryProvider` is unchanged.

**Tech Stack:** Swift 6, SwiftUI, Observation, Swift Testing for packages, XCTest for UI tests.

**Spec:** [2026-12-29-search-when-asked-design.md](../specs/2026-12-29-search-when-asked-design.md)

**Status:** written after the code. Tasks 1 to 3 describe what commit `1b25740` contains, and a ticked
step was done there. Tasks 4 and 5 are what is left. Not every test was watched failing before the code
existed; that is known only for the three that guard the review's findings, named in Task 1.

## Global Constraints

- A search lasts 10 s; its first answers get 1.5 s; browsing that failed is tried again after 2 s.
- Both settings are off by default. Keys: `library.searchesAtLaunch`, `library.searchesContinuously`.
- `RemoteDesktopCore` and `BonjourDiscoveryProvider` do not change.
- Tests poll for a condition with a time-out and never sleep for a fixed time.
- Every new string has a zh-Hans value in `Localizable.xcstrings`.

## Review Focus

What the spec implies and no test in `1b25740` exercises, most likely first. Task 4 adds a test for each.

- Access was denied and has since been allowed in iOS Settings: Refresh finds computers again.
- There is no network at all: the search says that nothing was found, and does not stay searching.
- Search Continuously is turned on while a search is running: the search no longer ends after 10 s.
- Search Continuously is turned off before the first answers: the search still gets to finish.
- Refresh and pulling down at the same time: both finish, and no progress indicator is left spinning.

---

### Task 1: The search in `LibraryModel`

**Files:**
- Modify: `Packages/MarionetteKit/Sources/MarionetteKit/LibraryModel.swift`
- Modify: `Packages/MarionetteKit/Sources/MarionetteKit/AppEnvironment.swift` (passes `defaults` on)
- Test: `Packages/MarionetteKit/Tests/MarionetteKitTests/BonjourTests.swift`, `LibraryTests.swift`

**Interfaces:**
- Consumes: `DiscoveryProvider.browse()`, `AppClock.sleep(for:)`
- Produces, on `LibraryModel`:
  - `init(repository:secrets:discovery:clock:owner:defaults: UserDefaults? = nil)`
  - `var searchesAtLaunch: Bool`, `var searchesContinuously: Bool`
  - `DiscoveryState.searched`, beside `.idle`, `.searching` and `.denied`
  - `func startDiscovery()`, `func refreshDiscovery() async`, `func stopDiscovery()`
  - `func appIsInFront(_ isInFront: Bool)`, which replaces `resumeDiscovery()`

- [x] **Step 1: A search ends by itself and keeps what it found.** `startDiscovery()` replaces a running
  search. Tests: `aSearchLeavesTheNetworkAloneAfterAWhileAndKeepsWhatItFound`,
  `aSearchThatFindsNothingEnds`, `lookingAgainKeepsWhatWasFoundUntilTheFirstAnswersAreIn`.
- [x] **Step 2: The two settings.** Tests:
  `searchingAtLaunchStartsOneSearchOnceTheAppIsInFrontAndIsRemembered`,
  `aContinuousSearchStartsWithTheAppAndGoesOnAfterLookingAgain`,
  `aContinuousSearchLooksAgainWhenBrowsingStopsByItself`,
  `turningContinuousSearchOffEndsTheSearchAndIsRemembered`.
- [x] **Step 3: Leaving the app.** Test: `aSearchInterruptedByLeavingTheAppStartsOverOnReturn`.
- [x] **Step 4: The review's three findings.** Each test failed before its fix:
  `aSearchLeftAfterItsFirstAnswersStartsOverOnReturnToo`, `aSearchKeepsWhatItFoundWhenBrowsingFails`,
  `aComputerRenamedSinceTheLastSearchIsListedOnce`.

### Task 2: The library screen

**Files:**
- Modify: `App/Marionette/Library/LibraryView.swift`, `App/Marionette/Resources/Localizable.xcstrings`
- Test: `App/MarionetteUITests/SessionFlowTests.swift`, `ScreenshotTests.swift`

**Interfaces:**
- Consumes: `startDiscovery()`, `refreshDiscovery()`, `appIsInFront(_:)`, `discoveryState` from Task 1
- Produces: accessibility identifiers `refresh`, `search-network`, `add-manually`; the UI test helper
  `XCUIApplication.refreshLibrary()` in `Support.swift`

- [x] **Step 1: Refresh in the toolbar**, disabled while the first answers are on their way. Progress
  shows beside On This Network, not in the toolbar.
- [x] **Step 2: The empty library's two buttons and titles.** Strings: "Search This Network", "Add
  Manually", "No Computers", "No Computers Found". Tests: `testTheLibraryLooksForComputersOnlyWhenAsked`,
  `testASearchThatFindsNothingSaysSo`, `testAddingAComputerFromTheEmptyLibrary`.
- [x] **Step 3: The tip on + waits for found Macs.** Covered by
  `testTheLibraryLooksForComputersOnlyWhenAsked`.
- [x] **Step 4: Tests that relied on the search at launch call `refreshLibrary()` first**, in
  `SessionFlowTests`, `ScreenshotTests`, `LibraryDeleteTests`, `StoreScreenshots` and
  `LiveConnectionTests`.

### Task 3: The settings

**Files:**
- Modify: `App/Marionette/Settings/SettingsView.swift`, `App/Marionette/Resources/Localizable.xcstrings`
- Test: `App/MarionetteUITests/SessionFlowTests.swift`

**Interfaces:**
- Consumes: `searchesAtLaunch`, `searchesContinuously` from Task 1
- Produces: accessibility identifiers `search-continuously`, `search-at-startup`

- [x] **Step 1: A Local Network section** with "Search Continuously", then "Search at Startup", which is
  on and disabled while the first is on. Test: `testSearchingUnaskedIsOffUntilTurnedOn`.
- [x] **Step 2: A launch with Search at Startup on.** Test: `testSearchingAtStartupFindsComputersUnasked`.

### Task 4: Tests for the Review Focus

**Files:**
- Test: `Packages/MarionetteKit/Tests/MarionetteKitTests/BonjourTests.swift`, in
  `BonjourDiscoveryProviderTests`, with its `ScriptedBrowser` and `quickLibrary(_:defaults:)`

**Interfaces:**
- Consumes: Task 1's `LibraryModel`. No product code is expected to change.

- [ ] **Step 1: Add the five tests**

```swift
@Test func aSearchAfterAccessWasAllowedFindsComputers() async throws {
    let browser = ScriptedBrowser(addresses: addresses)
    let library = try await quickLibrary(browser)
    await library.startDiscovery()
    await eventually { browser.browsedTypes.count == 1 }
    browser.send(.permissionDenied)
    try await waitUntil { library.discoveryState == .denied }
    await library.startDiscovery()
    await eventually { browser.browsedTypes.count == 2 }
    browser.advertise("Studio Mac")
    try await waitUntil { library.discoveryState == .searched && library.discovered.map(\.host) == ["Studio-Mac.local"] }
}

@Test func aSearchWithoutANetworkSaysThatNothingWasFound() async throws {
    let browser = ScriptedBrowser(addresses: addresses)
    let library = try await quickLibrary(browser)
    await library.startDiscovery()
    await eventually { browser.browsedTypes.count == 1 }
    browser.send(.failed("there is no network"))
    try await waitUntil { library.discoveryState == .searched }
    #expect(await library.discovered.isEmpty)
}

@Test func turningContinuousSearchOnDuringASearchKeepsItGoing() async throws {
    let browser = ScriptedBrowser(addresses: addresses)
    let library = try await quickLibrary(browser)
    await library.startDiscovery()
    try await waitUntil { browser.browsedTypes.count == 1 && library.discoveryState == .searched }
    await MainActor.run { library.searchesContinuously = true }
    // Six waits of 2 s outlast the 10 s that any other search gets.
    for count in 2...7 {
        browser.send(.failed("the network went away"))
        await eventually { browser.browsedTypes.count == count }
    }
    browser.advertise("Studio Mac")
    try await waitUntil { library.discovered.map(\.host) == ["Studio-Mac.local"] }
    await library.stopDiscovery()
}

@Test func turningContinuousSearchOffBeforeTheFirstAnswersLetsTheSearchFinish() async throws {
    let browser = ScriptedBrowser(addresses: addresses)
    let library = try await quickLibrary(browser)
    await MainActor.run {
        library.searchesContinuously = true
        library.searchesContinuously = false
    }
    #expect(await library.discoveryState == .searching)
    await eventually { browser.browsedTypes.count == 1 }
    browser.advertise("Studio Mac")
    await eventually { browser.isStopped }
    #expect(await library.discoveryState == .searched)
    #expect(await library.discovered.map(\.host) == ["Studio-Mac.local"])
}

@Test func twoRefreshesAtOnceBothEnd() async throws {
    let browser = ScriptedBrowser(addresses: addresses)
    let library = try await quickLibrary(browser)
    async let first: Void = library.refreshDiscovery()
    async let second: Void = library.refreshDiscovery()
    _ = await (first, second)
    #expect(await library.discoveryState == .searched)
    await library.stopDiscovery()
}
```

- [ ] **Step 2: Run them**

Run: `swift test --package-path Packages/MarionetteKit --filter BonjourDiscoveryProviderTests`
Expected: PASS. They passed 6 times out of 6 in a scratch copy of `1b25740`.

- [ ] **Step 3: Commit**, with the message "Test searches that meet a missing network or a changed setting"

### Task 5: Verification

What has been run, on which commit and with what result, is in the pull request.

- [x] **Step 1: The project review** (`.agents/skills/project-review`). Expected: every finding fixed or
  answered in the pull request. Run it again if the code changes.
- [x] **Step 2: All package tests.** Run: `Scripts/test.sh`. Expected: "passed" for every package.
- [x] **Step 3: The string catalogues.** Run: `Scripts/sync-string-catalogs.py` after a build. Expected:
  no changes.
- [ ] **Step 4: The whole UI suite without a failure.** Run: `Scripts/ui-test.sh`, with no other
  simulator open and no heavy work on the Mac. Expected: `** TEST EXECUTE SUCCEEDED **` for the iPhone
  and the iPad. The one full run so far had 9 failures, which passed when run alone.
- [ ] **Step 5: A device.** Remove the app, install it and open it: iOS asks nothing. Tap Search This
  Network, leave the question up for more than 10 s, tap Allow. Expected: Macs appear without a second
  tap.
- [ ] **Step 6: The live test**, on a device with the app removed first:
  `testFreshInstallAsksAboutTheLocalNetworkAtTheFirstSearch`, run as the `live-testing` skill describes.
  Expected: PASS.
- [ ] **Step 7: The zh-Hans strings** checked by a native speaker.
