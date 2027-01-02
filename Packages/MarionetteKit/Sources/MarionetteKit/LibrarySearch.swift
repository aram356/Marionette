// Copyright © 2026 Turing Software, LLC
// SPDX-License-Identifier: Apache-2.0

/// The library's search of the network: when it looks, and what it shows.
///
/// Whatever happens to a search is an ``Event``, and ``handle(_:)`` alone decides what follows from it.
/// ``LibraryModel`` passes the events in and carries the ``Effect``s out; there is no clock and no
/// network in here.
///
/// A search that was asked for goes on for as long as the library is on screen, and resumes when it is
/// on screen again. Until the first ``Event/shown(_:)`` it is not.
struct LibrarySearch: Sendable {
    enum Event: Sendable, Hashable {
        /// The person asks for a search, in place of the one that runs if there is one.
        case asked
        /// The app is in front. The first time it is, a search starts by itself if `searchesAtLaunch`.
        case becameActive(searchesAtLaunch: Bool)
        /// The app is not in front, and may still be visible: behind a question of the system, say.
        case resignedActive
        /// A window with the library in it is on screen, or none is any more.
        case shown(Bool)
        /// A session covers the library, or no longer does.
        case covered(Bool)
        case discovery(DiscoveryEvent)
        case timeIsUp(Wait)
    }

    enum Wait: Sendable, Hashable, CaseIterable {
        /// For the first answers. Machines that are awake answer well within it.
        case firstAnswers
        /// For those that are listed when looking starts over unseen, after a pause or a failure: one that
        /// is slow to answer, or a network that is just coming back, must not take them off the list.
        /// ``BonjourDiscoveryProvider`` gives a machine 5 s to say where it is and asks again 2 s later;
        /// this leaves time for the second answer.
        case answersAgain
        /// For the system's question, which may come up only after the search that raises it was refused.
        case question

        var duration: Duration {
            switch self {
            case .firstAnswers: .seconds(1.5)
            case .answersAgain: .seconds(10)
            case .question: .seconds(1)
            }
        }
    }

    enum Effect: Sendable, Hashable {
        /// Browse from scratch, in place of the browsing that goes on.
        case browse
        case stopBrowsing
        /// Report ``Event/timeIsUp(_:)`` after the wait's duration, counted from now.
        case start(Wait)
        case cancel(Wait)
        case announce(LibraryModel.SearchOutcome)
    }

    private(set) var state = LibraryModel.DiscoveryState.idle
    /// What the library shows as on the network.
    private(set) var computers: [DiscoveredComputer] = []

    private var isWanted = false
    /// The person started the search. It stays theirs when it resumes.
    private var isAskedFor = false
    /// What was last announced of it.
    private var announced: LibraryModel.SearchOutcome?

    /// The latest report of the browsing that goes on.
    private var reported: [DiscoveredComputer] = []
    /// Those who were there before have had their time to answer: ``computers`` is who is there now.
    private var isSettled = false
    /// The system's latest word is that the app may not use the network.
    private var isRefused = false
    private var waits: Set<Wait> = []

    private var isActive = true
    private var hasBeenActive = false
    private var isShown = false
    private var isCovered = false
    private var isOnScreen: Bool { isShown && !isCovered }

    /// The library says that it is searching, and is there to say so.
    var awaitsFirstAnswers: Bool { state == .searching && isOnScreen }
    /// It says so until the system lets it look, should the system ever answer.
    var isWaitingForAccess: Bool { awaitsFirstAnswers && !waits.contains(.firstAnswers) }

    mutating func handle(_ event: Event) -> [Effect] {
        var effects: [Effect] = []
        let wasOnScreen = isOnScreen
        var looksAgain = false
        switch event {
        case .asked:
            want(isAskedFor: true)
            looksAgain = true
        case .becameActive(let searchesAtLaunch):
            if searchesAtLaunch, !hasBeenActive, !isWanted {
                want(isAskedFor: false)
                looksAgain = true
            }
            (isActive, hasBeenActive) = (true, true)
            // Access can have been allowed meanwhile, in Settings or by answering the question.
            if isRefused { looksAgain = true }
        case .resignedActive:
            isActive = false
            effects += cancel(.question)
        case .shown(let isShown):
            self.isShown = isShown
        case .covered(let isCovered):
            self.isCovered = isCovered
        case .discovery(.started):
            (isSettled, isRefused, reported) = (false, false, [])
            effects += cancel(.question)
            // Browsing that fails time and again must not put the end off.
            if waits.isDisjoint(with: [.firstAnswers, .answersAgain]) {
                effects += start(hasListedUnseen ? .answersAgain : .firstAnswers)
            }
        case .discovery(.results(let computers)):
            reported = computers
            self.computers = isSettled ? computers : Self.merging(computers, into: self.computers)
            if state == .denied, !computers.isEmpty { state = .searching }
        case .discovery(.permissionDenied):
            (isRefused, isSettled, reported) = (true, false, [])
            effects += cancel(.firstAnswers) + cancel(.answersAgain)
            if isActive, state != .denied, !waits.contains(.question) { effects += start(.question) }
        case .timeIsUp(.question):
            waits.remove(.question)
            (computers, state) = ([], .denied)
        case .timeIsUp(let wait):
            waits.remove(wait)
            (isSettled, computers, state) = (true, reported, .searched)
        }
        if isWanted {
            if isOnScreen, looksAgain || !wasOnScreen {
                effects += browse()
            } else if !isOnScreen, wasOnScreen {
                effects += cancelWaits() + [.stopBrowsing]
            }
        }
        if let news {
            announced = news
            effects.append(.announce(news))
        }
        return effects
    }

    private mutating func want(isAskedFor: Bool) {
        isWanted = true
        self.isAskedFor = isAskedFor
        announced = nil
        // After a denial too: the person sees that something happens.
        state = .searching
    }

    /// Leaves ``state`` and ``computers`` as they are, so that nothing blinks. The system may never say that
    /// the app may look, and those that are listed must not stay for that.
    private mutating func browse() -> [Effect] {
        (isSettled, isRefused, reported) = (false, false, [])
        return cancelWaits() + [.browse] + (hasListedUnseen ? start(.answersAgain) : [])
    }

    /// Computers are listed, and nothing says that the library looks for them again.
    private var hasListedUnseen: Bool { state == .searched && !computers.isEmpty }

    private mutating func start(_ wait: Wait) -> [Effect] {
        waits.insert(wait)
        return [.start(wait)]
    }

    private mutating func cancel(_ wait: Wait) -> [Effect] {
        waits.remove(wait) == nil ? [] : [.cancel(wait)]
    }

    private mutating func cancelWaits() -> [Effect] {
        Wait.allCases.flatMap { cancel($0) }
    }

    /// What there is to announce: the outcome of the person's search, and then only what makes it untrue.
    /// Each computer that comes or goes would be too much. It keeps until the library is in front.
    private var news: LibraryModel.SearchOutcome? {
        guard isAskedFor, isActive, isOnScreen else { return nil }
        let outcome: LibraryModel.SearchOutcome
        switch state {
        case .denied: outcome = .denied
        case .searched where isSettled: outcome = .found(computers.count)
        default: return nil
        }
        switch (announced, outcome) {
        case (nil, _), (.denied, .found), (.found, .denied): return outcome
        case (.found(0), .found(let count)) where count > 0: return outcome
        default: return nil
        }
    }

    /// Both lists as one, in the order of ``DiscoveredComputer/isListed(_:before:)``. A computer that
    /// is in both is taken from `new`: it may have been renamed, or have moved to another address. No two
    /// on a network have the same name.
    private static func merging(_ new: [DiscoveredComputer], into old: [DiscoveredComputer]) -> [DiscoveredComputer] {
        let (ids, names) = (Set(new.map(\.id)), Set(new.map(\.name)))
        return (old.filter { !ids.contains($0.id) && !names.contains($0.name) } + new).sorted(by: DiscoveredComputer.isListed(_:before:))
    }
}
