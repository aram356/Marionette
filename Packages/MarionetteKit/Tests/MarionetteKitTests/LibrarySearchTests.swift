// Copyright © 2026 Turing Software, LLC
// SPDX-License-Identifier: Apache-2.0

import Testing
@testable import MarionetteKit

/// Does what ``LibraryModel`` does with the effects, without browsing or waiting for anything.
private struct Library {
    private(set) var search = LibrarySearch()
    private(set) var isBrowsing = false
    /// How often browsing began.
    private(set) var browses = 0
    private(set) var waits: Set<LibrarySearch.Wait> = []
    /// How often a wait began.
    private(set) var starts = 0
    private(set) var announced: [LibraryModel.SearchOutcome] = []

    init(isShown: Bool = true) {
        if isShown { handle(.shown(true)) }
    }

    var state: LibraryModel.DiscoveryState { search.state }
    var names: [String] { search.computers.map(\.name) }

    mutating func handle(_ events: LibrarySearch.Event...) {
        for event in events {
            if case .timeIsUp(let wait) = event { waits.remove(wait) }
            for effect in search.handle(event) {
                switch effect {
                case .browse: (isBrowsing, browses) = (true, browses + 1)
                case .stopBrowsing: isBrowsing = false
                case .start(let wait): (starts, _) = (starts + 1, waits.insert(wait))
                case .cancel(let wait): waits.remove(wait)
                case .announce(let outcome): announced.append(outcome)
                }
            }
        }
    }

    mutating func hear(_ names: String...) {
        handle(.discovery(.results(names.map(mac))))
    }
}

private func mac(_ name: String) -> DiscoveredComputer {
    DiscoveredComputer(name: name, host: "\(name.lowercased()).local", port: 5900, backendID: BackendID.appleScreenSharing)
}

private let inFront = LibrarySearch.Event.becameActive(searchesAtLaunch: false)

@Suite struct LibrarySearchTests {
    /// A search that has found these, and whose first answers are in.
    private func settled(_ names: String...) -> Library {
        var library = Library()
        library.handle(inFront, .asked, .discovery(.started), .discovery(.results(names.map(mac))), .timeIsUp(.firstAnswers))
        return library
    }

    @Test func aSearchGoesOnAndFollowsWhoComesAndGoes() {
        var library = Library()
        library.handle(inFront)
        #expect(library.state == .idle && !library.isBrowsing)
        library.handle(.asked)
        #expect(library.state == .searching && library.isBrowsing && library.waits.isEmpty, "nothing is timed before the app may look")
        library.handle(.discovery(.started))
        #expect(library.waits == [.firstAnswers])
        library.hear("A")
        library.handle(.timeIsUp(.firstAnswers))
        #expect(library.state == .searched && library.names == ["A"])
        library.hear("A", "B")
        #expect(library.names == ["A", "B"])
        library.hear("B")
        #expect(library.names == ["B"])
        #expect(library.isBrowsing && library.browses == 1 && library.waits.isEmpty, "nothing is left that could end it")
    }

    @Test(arguments: [LibrarySearch.Event.covered(true), .shown(false)])
    func nothingGoesOnWhileNobodyCanSeeTheLibrary(leaves: LibrarySearch.Event) {
        let returns = leaves == .shown(false) ? LibrarySearch.Event.shown(true) : .covered(false)
        var library = settled("A", "B")
        library.handle(leaves)
        #expect(!library.isBrowsing && library.waits.isEmpty)
        library.handle(returns)
        #expect(library.isBrowsing && library.browses == 2)
        // What was there stays until it has had its time to answer, and nothing else shows.
        #expect(library.state == .searched && library.names == ["A", "B"])
        #expect(library.waits == [.answersAgain] && library.starts == 2)
        // Nobody has answered yet, and the system has not said that the app may look.
        library.hear()
        #expect(library.names == ["A", "B"])
        library.handle(.discovery(.started))
        library.hear("B")
        #expect(library.state == .searched && library.names == ["A", "B"])
        #expect(library.waits == [.answersAgain] && library.starts == 2, "their time has been running since the library is back")
        library.handle(.timeIsUp(.answersAgain))
        #expect(library.names == ["B"])
    }

    /// Nobody asked for a new look, so a Mac that is slow to say where it is must not go and come back.
    @Test func thoseWhoWereThereGetASecondChanceToAnswer() {
        let second = NetworkBonjourBrowser().resolveTimeout + BonjourDiscoveryProvider().retryDelay(1)
        #expect(LibrarySearch.Wait.answersAgain.duration > second)
        // With nobody listed there is nobody to wait for.
        var library = settled()
        library.handle(.covered(true), .covered(false), .discovery(.started))
        #expect(library.waits == [.firstAnswers])
    }

    @Test func thoseWhoWereThereDoNotStayForASystemThatNeverAnswers() {
        var library = settled("A")
        library.handle(.covered(true), .covered(false), .timeIsUp(.answersAgain))
        #expect(library.names.isEmpty && library.state == .searched)
    }

    /// The browser is silent on a network without machines, so nothing else takes them off the list.
    @Test func thoseWhoLeftDuringAFailureLeaveTheList() {
        var library = settled("A", "B")
        library.handle(.discovery(.started))
        #expect(library.names == ["A", "B"] && library.state == .searched && library.waits == [.answersAgain])
        library.hear("B")
        // It fails again and again.
        library.handle(.discovery(.started), .discovery(.started))
        #expect(library.names == ["A", "B"] && library.starts == 2, "that does not put the end off")
        library.handle(.timeIsUp(.answersAgain))
        #expect(library.names.isEmpty && library.state == .searched)
        library.hear("B")
        #expect(library.names == ["B"])
        #expect(library.announced == [.found(2)], "one that comes or goes is not announced")
    }

    @Test func aFirstSearchThatFailsAgainAndAgainEnds() {
        var library = Library()
        library.handle(inFront, .asked, .discovery(.started), .discovery(.started))
        #expect(library.waits == [.firstAnswers] && library.starts == 1)
    }

    @Test func aSearchResumesOnlyWhenNothingIsInTheWay() {
        var library = settled("A")
        library.handle(.covered(true), .resignedActive, .shown(false), .shown(true), inFront)
        #expect(!library.isBrowsing, "the session is still there")
        library.handle(.resignedActive, .shown(false), .covered(false))
        #expect(!library.isBrowsing, "the session ended in the background")
        library.handle(inFront)
        #expect(!library.isBrowsing, "the app is in front with another window")
        library.handle(.shown(true))
        #expect(library.isBrowsing && library.browses == 2)
    }

    @Test func aSearchAskedForBehindASessionWaitsForTheLibrary() {
        var library = Library()
        library.handle(inFront, .covered(true), .asked)
        #expect(!library.isBrowsing && !library.search.awaitsFirstAnswers)
        library.handle(.covered(false))
        #expect(library.isBrowsing && library.state == .searching)
    }

    /// Control Center, the app switcher and the system's questions.
    @Test func leavingTheFrontForAMomentChangesNothing() {
        var library = settled("A")
        library.handle(.resignedActive)
        #expect(library.isBrowsing)
        library.hear("A", "B")
        #expect(library.names == ["A", "B"])
        library.handle(inFront)
        #expect(library.browses == 1)
    }

    @Test func comingBackStartsNoSearchThatWasNotAskedFor() {
        var library = Library()
        library.handle(inFront, .covered(true), .covered(false), .resignedActive, .shown(false), .shown(true), .becameActive(searchesAtLaunch: true))
        #expect(library.browses == 0 && library.state == .idle, "the setting is for the next launch")
    }

    @Test func aSearchAtLaunchStartsOnceTheAppIsInFrontAndIsNotAnnounced() {
        var library = Library()
        library.handle(.becameActive(searchesAtLaunch: true))
        #expect(library.state == .searching && library.browses == 1)
        library.handle(.discovery(.started), .timeIsUp(.firstAnswers))
        library.hear("A")
        library.handle(.resignedActive, .becameActive(searchesAtLaunch: true))
        #expect(library.browses == 1)
        #expect(library.announced.isEmpty)
        // Refresh is the person's.
        library.handle(.asked, .discovery(.started))
        library.hear("A")
        library.handle(.timeIsUp(.firstAnswers))
        #expect(library.announced == [.found(1)])
    }

    /// The app can open a session as it is launched, or come up with another window than the library's.
    @Test(arguments: [false, true]) func aSearchAtLaunchStartsWhenTheLibraryIsThereToBeSeen(isShown: Bool) {
        var library = Library(isShown: isShown)
        library.handle(.covered(isShown), .becameActive(searchesAtLaunch: true))
        #expect(!library.isBrowsing)
        library.handle(.covered(false), .shown(true))
        #expect(library.isBrowsing && library.browses == 1 && library.state == .searching)
    }

    @Test func lookingAgainKeepsWhatWasFoundUntilTheFirstAnswersAreIn() {
        var library = settled("A", "C")
        library.handle(.asked)
        #expect(library.state == .searching && library.names == ["A", "C"] && library.browses == 2)
        library.handle(.discovery(.started))
        #expect(library.waits == [.firstAnswers], "the person waits for them")
        library.hear("B")
        #expect(library.names == ["A", "B", "C"], "in order, however late one answers")
        library.handle(.timeIsUp(.firstAnswers))
        #expect(library.names == ["B"])
    }

    @Test func aComputerThatWasRenamedOrHasMovedIsListedOnce() {
        var (renamed, moved) = (mac("A"), mac("A"))
        renamed.name = "Z"
        moved.port = 5901
        for now in [renamed, moved] {
            var library = settled("A", "B")
            library.handle(.asked, .discovery(.started), .discovery(.results([now])))
            #expect(library.search.computers == [now, mac("B")].sorted { $0.name < $1.name })
        }
    }

    // MARK: Access

    @Test func aSearchWaitsForTheAnswerHoweverLongItTakes() {
        var library = Library()
        library.handle(inFront, .asked)
        #expect(library.search.isWaitingForAccess)
        // The question may take the app out of front, or not.
        library.handle(.resignedActive, inFront)
        #expect(library.browses == 1 && library.state == .searching && library.waits.isEmpty)
        library.handle(.discovery(.started))
        #expect(!library.search.isWaitingForAccess && library.search.awaitsFirstAnswers)
        library.handle(.timeIsUp(.firstAnswers))
        #expect(!library.search.awaitsFirstAnswers)
    }

    @Test func aDenialCountsOnceTheAppHasStayedInFront() {
        var library = settled("A")
        library.handle(.discovery(.permissionDenied))
        #expect(library.state == .searched && library.names == ["A"] && library.waits == [.question])
        // The question comes up.
        library.handle(.resignedActive)
        #expect(library.waits.isEmpty)
        library.handle(.discovery(.permissionDenied))
        library.hear()
        #expect(library.waits.isEmpty && library.names == ["A"], "it is still up")
        library.handle(inFront)
        #expect(library.browses == 2, "it has been answered")
        library.handle(.discovery(.permissionDenied), .timeIsUp(.question))
        #expect(library.state == .denied && library.names.isEmpty)
        #expect(library.announced == [.found(1), .denied])
    }

    /// The end of that wait would say that nobody is there.
    @Test func aRefusalEndsTheWaitForAnswers() {
        for var library in [settled("A"), settled()] {
            library.handle(.covered(true), .covered(false), .discovery(.started), .discovery(.permissionDenied))
            #expect(library.waits == [.question])
        }
    }

    @Test func aDenialThatIsTakenBackAtOnceIsNotShown() {
        var library = Library()
        library.handle(inFront, .asked, .discovery(.permissionDenied), .discovery(.started))
        #expect(library.waits == [.firstAnswers])
        library.handle(.timeIsUp(.firstAnswers))
        #expect(library.announced == [.found(0)])

        var found = settled("A", "B")
        found.handle(.discovery(.permissionDenied), .discovery(.started))
        found.hear()
        found.hear("B")
        #expect(found.names == ["A", "B"], "they all have to answer anew, and get the time for it")
        found.handle(.timeIsUp(.answersAgain))
        #expect(found.names == ["B"])
    }

    /// While access is off the provider tries every 2 s. The system may confirm the registration all the
    /// same, and refuse only the browsing.
    @Test(arguments: [false, true]) func aTryThatIsRefusedAgainChangesNothing(isConfirmedFirst: Bool) {
        var library = Library()
        library.handle(inFront, .asked, .discovery(.permissionDenied), .timeIsUp(.question))
        for event in [nil, .covered(true), .covered(false), .resignedActive, inFront, nil] as [LibrarySearch.Event?] {
            if let event { library.handle(event) }
            guard library.isBrowsing else { continue }
            if isConfirmedFirst { library.handle(.discovery(.started)) }
            #expect(library.state == .denied)
            library.handle(.discovery(.permissionDenied))
            #expect(library.state == .denied && library.waits.isEmpty)
        }
        #expect(library.announced == [.denied])
    }

    @Test func accessThatIsAllowedLaterShowsWithTheFirstComputerOrWhenItsTimeIsUp() {
        var library = Library()
        library.handle(inFront, .asked, .discovery(.permissionDenied), .timeIsUp(.question))
        var empty = library
        library.handle(.discovery(.started))
        library.hear("A")
        #expect(library.state == .searching && library.names == ["A"])
        library.handle(.timeIsUp(.firstAnswers))
        #expect(library.state == .searched && library.announced == [.denied, .found(1)])

        empty.handle(.discovery(.started))
        empty.hear()
        #expect(empty.state == .denied)
        empty.handle(.timeIsUp(.firstAnswers))
        #expect(empty.state == .searched && empty.announced == [.denied, .found(0)])
    }

    @Test func aSearchAfterADenialShowsThatSomethingHappens() {
        var library = Library()
        library.handle(inFront)
        for count in 1...2 {
            library.handle(.asked)
            #expect(library.state == .searching)
            library.handle(.discovery(.permissionDenied), .timeIsUp(.question))
            #expect(library.state == .denied)
            #expect(library.announced == Array(repeating: .denied, count: count), "each search has its own outcome")
        }
    }

    // MARK: Announcements

    @Test func onlyWhatMakesTheOutcomeUntrueIsAnnouncedAfterIt() {
        var library = settled()
        library.hear("A")
        library.hear("A", "B")
        library.hear()
        library.hear("B")
        #expect(library.announced == [.found(0), .found(1)])
        library.handle(.covered(true), .covered(false), .discovery(.started), .timeIsUp(.answersAgain))
        #expect(library.announced.count == 2, "a search that resumes is not a new one")
        // One that had found nothing has news once its first answers have had their time.
        var empty = settled()
        empty.handle(.covered(true), .covered(false), .discovery(.started))
        empty.hear("A")
        empty.hear("A", "B")
        #expect(empty.announced == [.found(0)])
        empty.handle(.timeIsUp(.firstAnswers))
        #expect(empty.announced == [.found(0), .found(2)])
    }

    @Test(arguments: [LibrarySearch.Event.covered(true), .resignedActive])
    func whatIsFoundWhileThePersonIsAwayIsAnnouncedAfterwards(leaves: LibrarySearch.Event) {
        let returns = leaves == .resignedActive ? inFront : .covered(false)
        var library = Library()
        library.handle(inFront, .asked, .discovery(.started), leaves)
        if library.isBrowsing { library.handle(.timeIsUp(.firstAnswers)) }
        #expect(library.announced.isEmpty)
        library.handle(returns)
        // Paused, it has to look again first.
        if library.browses == 2 { library.handle(.discovery(.started), .timeIsUp(.firstAnswers)) }
        #expect(library.announced == [.found(0)])
    }

    // MARK: Everything at once

    /// A device with the library on it, where things happen in any order and the network answers when it
    /// likes. It hands the search what the provider would.
    private struct World {
        enum Access: CaseIterable { case asked, askedAndRefusedMeanwhile, askedAndConfirmedMeanwhile, refused, allowed }

        var library = Library()
        var access: Access
        var macs: Set<String> = []
        var (isActive, isShown, isCovered) = (false, true, false)
        var hasAsked = false
        /// What the browsing that goes on has passed on.
        var (isStarted, told) = (false, Set<String>?.none)

        init(access: Access) {
            self.access = access
        }

        var isOnScreen: Bool { isShown && !isCovered }

        mutating func handle(_ event: LibrarySearch.Event) {
            let browses = library.browses
            library.handle(event)
            if library.browses != browses { (isStarted, told) = (false, nil) }
        }

        /// The provider's next word, if it has one.
        mutating func answer() {
            guard library.isBrowsing else { return }
            switch access {
            case .asked:
                break
            case .askedAndConfirmedMeanwhile, .allowed:
                if !isStarted {
                    isStarted = true
                    handle(.discovery(.started))
                } else if access == .allowed, told != macs {
                    told = macs
                    handle(.discovery(.results(macs.sorted().map(mac))))
                }
            case .askedAndRefusedMeanwhile, .refused:
                (isStarted, told) = (false, nil)
                handle(.discovery(.permissionDenied))
            }
        }

        mutating func letTimePass() {
            for _ in 0..<4 {
                answer()
                for wait in LibrarySearch.Wait.allCases where library.waits.contains(wait) { handle(.timeIsUp(wait)) }
            }
        }
    }

    @Test(arguments: 0..<8 as Range<UInt64>) func whateverHappensTheLibraryEndsUpRight(seed: UInt64) {
        var random = SeededGenerator(seed: seed)
        for _ in 0..<250 {
            var world = World(access: World.Access.allCases.randomElement(using: &random)!)
            var log: [String] = []
            func trace() -> Comment { Comment(rawValue: log.joined(separator: "\n")) }
            for _ in 0..<30 {
                let announced = world.library.announced.count
                let wasDenied = world.library.state == .denied
                let step = Int.random(in: 0..<13, using: &random)
                switch step {
                case 0:
                    world.hasAsked = true
                    world.handle(.asked)
                case 1:
                    world.isActive = true
                    world.handle(inFront)
                case 2:
                    world.isActive = false
                    world.handle(.resignedActive)
                case 3:
                    world.isShown.toggle()
                    world.handle(.shown(world.isShown))
                case 4:
                    world.isCovered.toggle()
                    world.handle(.covered(world.isCovered))
                case 5:
                    world.access = [.allowed, .refused].randomElement(using: &random)!
                case 6:
                    world.macs.formSymmetricDifference([["A", "B", "C"].randomElement(using: &random)!])
                case 8 where world.library.isBrowsing && world.access == .allowed:
                    // Browsing failed. The provider starts over.
                    (world.isStarted, world.told) = (false, nil)
                case 7 where !world.library.waits.isEmpty:
                    world.handle(.timeIsUp(world.library.waits.randomElement(using: &random)!))
                default:
                    world.answer()
                }
                log.append("\(step) \(world.access) \(world.library.state) \(world.library.names)")
                let library = world.library
                #expect(library.isBrowsing == (world.hasAsked && world.isOnScreen), trace())
                #expect(library.isBrowsing || library.waits.isEmpty, trace())
                #expect(world.hasAsked || library.state == .idle, trace())
                #expect(library.state != .denied || library.names.isEmpty, trace())
                // Before the first time in front the app is taken to be there.
                if library.announced.count > announced { #expect(world.isOnScreen, trace()) }
                if wasDenied, step != 0, world.access == .refused, step != 7 { #expect(library.state == .denied, trace()) }
            }
            // Left alone with the library, the person sees what is so.
            (world.isActive, world.isShown, world.isCovered) = (true, true, false)
            world.handle(.covered(false))
            world.handle(.shown(true))
            world.handle(inFront)
            world.letTimePass()
            guard world.hasAsked else {
                #expect(world.library.browses == 0 && world.library.announced.isEmpty, trace())
                continue
            }
            switch world.access {
            case .allowed:
                #expect(world.library.state == .searched && world.library.names == world.macs.sorted(), trace())
                #expect(world.library.announced.last != .denied, trace())
                if world.library.announced.last == .found(0) { #expect(world.macs.isEmpty, trace()) }
            case .refused, .askedAndRefusedMeanwhile:
                #expect(world.library.state == .denied && world.library.announced.last == .denied, trace())
            case .asked:
                #expect(world.library.search.isWaitingForAccess && world.library.announced.isEmpty, trace())
            case .askedAndConfirmedMeanwhile:
                #expect(world.library.state == .searched && world.library.names.isEmpty, trace())
            }
        }
    }
}

/// SplitMix64.
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
