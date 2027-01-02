# Searching the network only when asked: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Search the local network only when the person asks, or has turned on a setting that does.

**Architecture:** `LibrarySearch` decides: each thing that happens to a search is an event, which it turns
into the new state and a list of effects. `LibraryModel` carries those out and keeps the setting.
`BonjourDiscoveryProvider` reports when iOS lets the app look and who is there, and keeps trying.
`LibraryView` and `SettingsView` call `LibraryModel` and hold no search logic.

**Tech Stack:** Swift 6, SwiftUI, Observation, Swift Testing for packages, XCTest for UI tests.

**Spec:** [2026-12-29-search-when-asked-design.md](../specs/2026-12-29-search-when-asked-design.md)

**Status:** Tasks 1 to 3 were written after the code: they describe what commit `1b25740` contains. Not
every test was watched failing before that code existed; that is known only for the three named in
Task 1, Step 4. Task 4 was done after the pull request's first review, Task 5 after its second,
Task 6 after its third, and Tasks 7 and 8 after its fourth. Task 8 takes out the time limit and Search
Continuously, and with them parts of Tasks 1 to 7, which say what was built at the time. A ticked step is
done; what is left is in Task 9.

## Global Constraints

- A search goes on for as long as the library is on screen. Its first answers get 1.5 s from when iOS lets
  the app look; when it resumes, those that were listed get 10 s. Browsing that fails is tried again after 2 s, then at growing intervals; what iOS refuses,
  every 2 s. A denial counts after 1 s in front.
- Search at Startup is off by default. Key: `library.searchesAtLaunch`.
- `RemoteDesktopCore` does not change.
- Found computers are listed by name, in the order `BonjourMapping` puts them.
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

### Task 4: The Review Focus, and what the pull request's review found

**Files:**
- Modify: `Packages/MarionetteKit/Sources/MarionetteKit/LibraryModel.swift`
- Modify: `Packages/MarionetteKit/Sources/MarionetteKit/Platform.swift` and `BonjourDiscovery.swift` (one
  ordering for both)
- Test: `Packages/MarionetteKit/Tests/MarionetteKitTests/BonjourTests.swift`, in
  `BonjourDiscoveryProviderTests`

**Interfaces:**
- Consumes: Task 1's `LibraryModel`
- Produces: `DiscoveredComputer.isListed(_:before:)`, internal; in the tests, `SteppedClock`, whose waits
  end only when a test calls `pass(_:)`

- [x] **Step 1: The five tests of the Review Focus**, on `SteppedClock`. They pass on `1b25740` too:
  `aSearchAfterAccessWasAllowedFindsComputers`, `aSearchWithoutANetworkSaysThatNothingWasFound`,
  `turningContinuousSearchOnDuringASearchKeepsItGoing`,
  `turningContinuousSearchOffBeforeTheFirstAnswersLetsTheSearchFinish`, `twoRefreshesAtOnceBothEnd`.
- [x] **Step 2: Browsing that fails before the first answers are in loses nothing.** What the running
  search has found is gathered apart from what is on screen, and replaces it after 1.5 s. The test
  failed before the fix: `aSearchKeepsWhatItFoundWhenBrowsingFailsBeforeTheFirstAnswersAreIn`.
- [x] **Step 3: Search Continuously, turned on during a search, shows who is there now.** The test failed
  before the fix: `turningContinuousSearchOnShowsWhoIsThereNow`. Before the first answers the list
  stays as it is: `turningContinuousSearchOnBeforeTheFirstAnswersKeepsWhatIsShown`.
- [x] **Step 4: A computer that answers late is listed by name.** The test failed before the fix:
  `aComputerThatAnswersLateIsListedByName`.
- [x] **Step 5: Run them.** Run:
  `swift test --package-path Packages/MarionetteKit --filter BonjourDiscoveryProviderTests`.
  Expected: PASS.

### Task 5: What the second review found

**Files:**
- Modify: `Packages/MarionetteKit/Sources/MarionetteKit/LibraryModel.swift`, `Scenarios.swift` (scenario
  `first-launch-denied`)
- Modify: `App/Marionette/MarionetteApp.swift`, `App/Marionette/Library/LibraryView.swift`,
  `App/Marionette/Resources/Localizable.xcstrings`
- Test: `BonjourTests.swift`, `App/MarionetteUITests/SessionFlowTests.swift`, `ScreenshotTests.swift`

**Interfaces:**
- Consumes: Task 1's `LibraryModel`, Task 4's `SteppedClock`
- Produces: `LibraryModel.SearchOutcome` (`.found(Int)`, `.denied`) and
  `var onOutcome: ((SearchOutcome) -> Void)?`; `AppLifecycle`, which replaces `SessionLifecycle`, calls
  `appIsInFront(_:)` and sets `onOutcome`; accessibility identifier `open-settings`

- [x] **Step 1: A denial counts once the app has stayed in front for 1 s, and a return to the app tries
  again after one.** Tests, which failed before the fix: `allowingAccessAfterAnEarlyDenialFindsComputers`,
  with the denial before and after leaving, and `eachReturnTriesOnceMoreWhileAccessIsOff`. The denial
  stays on screen during such a try, which Search Continuously must not take for the end of the search:
  `turningContinuousSearchOffDuringATryAfterADenialLetsItFinish`. The end of a search does not cut that
  second short, and leaving the app during it means that the search starts over:
  `aDenialJustBeforeASearchEndsStillCounts`, `aDenialCountsOnlyWhileTheAppStaysInFront`.
- [x] **Step 2: `appIsInFront(_:)` hears about the app, not a window**, from the notifications of
  `UIApplication`. Its lasting test is Task 6, Step 1.
- [x] **Step 3: The outcome of a search.** Tests: `everySearchThePersonStartsHasItsOwnOutcome`,
  `aSearchThatIsToStartOverHasNoOutcomeYet`, `aSearchNobodyAskedForHasNoOutcome`,
  `theFirstComputerToAnswerIsReportedAlsoWhileTheAppIsAway`. `AppLifecycle` announces it, unless a session
  is presented. Strings: "%lld Computers Found", with a singular, and "Searching…".
- [x] **Step 4: A denied search says so where it can be seen.** Tests, both at the largest text size:
  `testADeniedSearchSaysSoWhereItWasStarted` for the empty library, and
  `testADeniedSearchScrollsToWhereItSaysSo` for one with computers and the donation tip, twice in a row.

### Task 6: What the third review found

**Files:**
- Modify: `Packages/MarionetteKit/Sources/MarionetteKit/AppEnvironment.swift` (launch argument),
  `Platform.swift`, `Scenarios.swift` (scenario `numbered-searches`)
- Modify: `App/Marionette/MarionetteApp.swift`, `Docs/testing.md`
- Test: `App/MarionetteUITests/SessionFlowTests.swift`, `LiveConnectionTests.swift`, `LibraryTests.swift`

**Interfaces:**
- Consumes: `AppLifecycle` from Task 5
- Produces: `-MarionetteSecondWindow` (`LaunchOptions.opensSecondWindow`), which opens a second library
  window once the first search has its first answers; `NumberedDiscoveryProvider`, whose searches find
  "Search 1", "Search 2" and so on

- [x] **Step 1: A covered library window starts no search later.** Test:
  `testCoveringALibraryWindowLeavesNoSearchForLaterOnIPad`: search, let a second library window cover
  the first, let the search end, leave the app, come back. It fails with the scene phase of a window in
  place of the app's notifications. Unit tests: `eachNumberedSearchFindsAComputerOfItsOwn`,
  `launchArgumentsAreParsed`.
- [x] **Step 2: The live test answers the question before it waits for the search.**
  `testFreshInstallAsksAboutTheLocalNetworkAtTheFirstSearch` taps Refresh, leaves the question up for
  12 s, allows access, and then waits for Macs. Running it is Task 9, Step 6.

### Task 7: A search waits for the answer, which the fourth review led to

**Files:**
- Modify: `Packages/MarionetteKit/Sources/MarionetteKit/BonjourDiscovery.swift`, `Platform.swift`,
  `LibraryModel.swift`
- Modify: `App/Marionette/Library/LibraryView.swift`; `project.yml` and, generated from it,
  `App/Marionette/Info.plist`
- Test: `Packages/MarionetteKit/Tests/MarionetteKitTests/BonjourTests.swift`, `LibraryTests.swift`

**Interfaces:**
- Consumes: Task 1's `LibraryModel`, Task 4's `SteppedClock`
- Produces: `DiscoveryEvent.started`; `BonjourBrowsing.access() async -> BonjourAccess` (`.allowed`,
  `.refused`, `.unknown`), which waits while iOS asks; on `LibraryModel`, `isWaitingForAccess` and, for
  tests, `isRunning`

- [x] **Step 1: The provider reports the answer.** `access()` runs beside the browser. Allowed or unknown
  becomes `.started`, refused becomes `.permissionDenied`, and a machine that answers counts as allowed.
  Browsing that is refused while iOS asks starts again once it is allowed; browsing that fails meanwhile
  is tried again after 2 s, then at growing intervals, without asking anew. No event is dropped, or a busy
  network could push `.started` out. Tests:
  `thePersonsAnswerIsReportedWhenItComes`, `aMachineThatAnswersShowsThatAccessIsOn`,
  `browsingRefusedWhileTheSystemAsksStartsAgainOnceItIsAllowed`,
  `browsingStartsAgainWhenAMachineAnswersAfterItWasRefused`,
  `browsingThatFailsWhileTheSystemAsksIsTriedAgain`, `aSearchWhoseBrowsingAlwaysFailsEnds`,
  `theStartIsNotLostOnANetworkWithManyMachines`.
- [x] **Step 2: The live `access()`** registers `_marionette._tcp` with `DNSServiceRegister` on
  `kDNSServiceInterfaceIndexLocalOnly`, and ends the registration with its first answer. It shares
  `BonjourOperation` with `resolve(_:)`. The service type is in `NSBonjourServices`.
- [x] **Step 3: The 1.5 s and the 10 s start at `.started`**, also when that follows a denial. Tests, which
  failed with the old timing: `aSearchGetsItsTimeOnceTheSystemAllowsIt` and
  `allowingAccessFindsComputersInWhateverOrderThingsHappen`, which goes through 44 orders of an early refusal,
  Allow, leaving and coming back. It leaves out those in which iOS refuses the registration too and the app
  does not come back after Allow: the Mac was not found then. Task 8 closes that. Also
  `aComputerThatAnswersStartsTheTimeOfASearchToo` and `aDenialThatIsTakenBackAtOnceIsNotShown`. Refresh is
  enabled while `isWaitingForAccess`.
- [x] **Step 4: A denial that is announced again at each return fails a test.**
  `eachReturnTriesOnceMoreWhileAccessIsOff` waits until each denial has counted before it goes on.
- [x] **Step 5: The app with a question that is up for more than 10 s**, in a temporary build in which the
  question about notifications stands in for the one about the local network. Expected: behind the
  question the library shows that it is searching; after Allow the Mac is listed without another tap, and
  the search ends 10 s later, also if the browsing was refused while the question was up; after Don't
  Allow the library says that access is off.

### Task 8: Events end a search, not a time limit

**Files:**
- Create: `Packages/MarionetteKit/Sources/MarionetteKit/LibrarySearch.swift`
- Modify: `LibraryModel.swift`, `BonjourDiscovery.swift`, `Platform.swift`, `SessionStore.swift` and
  `AppEnvironment.swift` beside it
- Modify: `App/Marionette/MarionetteApp.swift`, `App/Marionette/Settings/SettingsView.swift`,
  `App/Marionette/Resources/Localizable.xcstrings`
- Test: `Packages/MarionetteKit/Tests/MarionetteKitTests/LibrarySearchTests.swift` (new),
  `BonjourTests.swift`, `LibraryTests.swift`; `App/MarionetteUITests/SessionFlowTests.swift`

**Interfaces:**
- Consumes: Task 7's `DiscoveryEvent` and `BonjourBrowsing.access()`
- Produces:
  - `LibrarySearch.handle(_ event: Event) -> [Effect]`, `.state`, `.computers`, `.awaitsFirstAnswers` and
    `.isWaitingForAccess`
  - on `LibraryModel`, `applicationDidBecomeActive()`, `applicationWillResignActive()`,
    `window(_ id: UUID, isOnScreen: Bool)` and `sessionCoversLibrary(_ isCovered: Bool)`, in place of
    `appIsInFront(_:)`, `stopDiscovery()`, `isRunning` and `searchesContinuously`
  - `SessionStore.onPresentedChange: ((Bool) -> Void)?`

- [x] **Step 1: `LibrarySearch`.** The events are: asked, became active, resigned active, shown or not,
  covered or not, a `DiscoveryEvent`, and the end of a wait. The effects are: browse, stop
  browsing, start or cancel a wait, announce. `LibrarySearchTests` has a test for each rule in the spec's
  Design, and `whateverHappensTheLibraryEndsUpRight`, which puts 2000 seeded sequences of 30 events
  through it and checks the rules after each event and the result at the end.
- [x] **Step 2: The provider keeps trying.** Neither failure nor refusal ends its stream, one try is under
  way at a time, and machines stay listed while browsing fails. Tests:
  `aRefusalIsReportedAndTriedAgainUntilTheAppMayLook`, `thereIsOneTryAtATime`,
  `machinesAreReportedAgainAfterARefusal`, `machinesStayListedWhileBrowsingFails`.
- [x] **Step 3: `LibraryModel` carries out the effects.** Tests, with the real provider behind it:
  `aSearchGoesOnUntilTheLibraryLeavesTheScreen`, `aSessionOverTheLibraryPausesItsSearch`,
  `everyRefreshEnds`, `aSearchWhoseBrowsingAlwaysFailsSaysThatNothingWasFound`, and
  `allowingAccessFindsComputersWhateverHappensMeanwhile`: each of five things iOS may do while it asks, with
  the app leaving the front or not, and no tap but Allow.
- [x] **Step 4: The app.** Each library window says whether it is on screen. Settings keeps Search at Startup
  alone, and the string "Search Continuously" goes. UI tests: `testASearchPausesInTheBackgroundAndResumes`,
  `testASecondLibraryWindowLeavesTheSearchAloneOnIPad`, `testSearchingUnaskedIsOffUntilTurnedOn`.
- [x] **Step 5: The tests notice broken rules.** In a copy of the package, break one rule of `LibrarySearch`
  or of the provider at a time. Expected: at least one test fails each time.
- [x] **Step 6: The code review's three findings.** A Mac that is slow to answer stays listed when a search
  resumes: `thoseWhoWereThereGetASecondChanceToAnswer`. A refusal is tried again after 2 s although
  browsing that has failed waits for longer: `aRefusalIsTriedAgainSoonAfterManyFailures`. Nothing is
  browsed while the app shows only another window than the library's:
  `aSearchGoesOnForAsLongAsOneOfTheWindowsIsOnScreen`, `aSearchAtLaunchStartsWhenTheLibraryIsThereToBeSeen`.

### Task 9: Verification

What has been run, on which commit and with what result, is in the pull request.

- [ ] **Step 1: The project review** (`.agents/skills/project-review`). Expected: every finding fixed or
  answered in the pull request. Run it again if the code changes. The commits up to `66bfcbe` have no
  `Assisted-by` tag and keep that, by the owner's decision not to rewrite the branch. A branch for the
  original project needs the tag on every commit.
- [ ] **Step 2: All package tests.** Run: `Scripts/test.sh`. Expected: "passed" for every package.
- [ ] **Step 3: The string catalogues.** Run: `Scripts/sync-string-catalogs.py` after a build. Expected:
  no changes.
- [ ] **Step 4: The whole UI suite without a failure.** Run: `Scripts/ui-test.sh`, with no other
  simulator open and no heavy work on the Mac. Expected: `** TEST EXECUTE SUCCEEDED **` for the iPhone
  and the iPad. Run again if the code changes.
- [ ] **Step 5: A device.** Remove the app, install it and open it: iOS asks nothing. Tap Search This
  Network, leave the question up for more than 10 s, tap Allow. Expected: Macs appear without a second
  tap. Note what the library shows behind the question; the spec's Constraints list what is possible.
  Repeat with Don't Allow. Expected: the library says that access is off, and goes on saying so without a
  break and without another question, also when the app is left and comes back. Then allow access in
  Settings. Expected: Macs appear on return.
- [ ] **Step 6: The live test**, on a device with the app removed first:
  `testFreshInstallAsksAboutTheLocalNetworkAtTheFirstSearch`, run as the `live-testing` skill describes.
  Expected: PASS.
- [ ] **Step 7: The zh-Hans strings** checked by a native speaker.
