// Copyright © 2026 Turing Software, LLC
// SPDX-License-Identifier: Apache-2.0

import dnssd
import Foundation
import Network
import Synchronization
import Testing
@testable import MarionetteKit

private final class ScriptedBrowser: BonjourBrowsing {
    private struct State {
        /// What the system has decided; `nil` while it asks.
        var access: BonjourAccess? = .allowed
        var accessRequests: [UUID: CheckedContinuation<BonjourAccess, Never>] = [:]
        /// The browsing that goes on.
        var continuations: [Int: AsyncStream<BonjourBrowseEvent>.Continuation] = [:]
        var browsedTypes: [String] = []
        /// What every browsing that starts is told at once.
        var reply: BonjourBrowseEvent?
        var addresses: [String: BonjourAddress] = [:]
        var resolveRequests: [String] = []
    }

    private let state = Mutex(State())

    init(addresses: [String: BonjourAddress] = [:]) {
        state.withLock { $0.addresses = addresses }
    }

    var browsedTypes: [String] { state.withLock { $0.browsedTypes } }
    /// How much browsing goes on.
    var browses: Int { state.withLock { $0.continuations.count } }
    var isBrowsed: Bool { browses > 0 }
    /// Somebody waits to hear about access.
    var isAsked: Bool { questions > 0 }
    /// How many do.
    var questions: Int { state.withLock { $0.accessRequests.count } }
    var resolveRequests: [String] { state.withLock { $0.resolveRequests } }

    /// Answers those who have asked about access, and those who ask from now on.
    func decide(_ access: BonjourAccess?) {
        let requests = state.withLock { state in
            state.access = access
            guard access != nil else { return [UUID: CheckedContinuation<BonjourAccess, Never>]() }
            defer { state.accessRequests = [:] }
            return state.accessRequests
        }
        if let access { requests.values.forEach { $0.resume(returning: access) } }
    }

    func access() async -> BonjourAccess {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let answer: BonjourAccess? = state.withLock { state in
                    if Task.isCancelled { return .unknown }
                    if let access = state.access { return access }
                    state.accessRequests[id] = continuation
                    return nil
                }
                if let answer { continuation.resume(returning: answer) }
            }
        } onCancel: {
            state.withLock { $0.accessRequests.removeValue(forKey: id) }?.resume(returning: .unknown)
        }
    }

    func answer(_ name: String, with address: BonjourAddress) {
        state.withLock { $0.addresses[name] = address }
    }

    /// Tells all browsing that goes on. As with the live browser, a refusal or failure ends it.
    func send(_ event: BonjourBrowseEvent) {
        let continuations = state.withLock { Array($0.continuations.values) }
        for continuation in continuations { Self.pass(event, to: continuation) }
    }

    private static func pass(_ event: BonjourBrowseEvent, to continuation: AsyncStream<BonjourBrowseEvent>.Continuation) {
        continuation.yield(event)
        if case .services = event { return }
        continuation.finish()
    }

    func advertise(_ names: String...) {
        send(.services(Set(names.map { BonjourService(name: $0, type: "_rfb._tcp", domain: "local.") })))
    }

    /// From now on, tells browsing as it starts; `nil` leaves it without a word.
    func replyAtOnce(_ reply: BonjourBrowseEvent?) {
        state.withLock { $0.reply = reply }
    }

    func browse(type: String) -> AsyncStream<BonjourBrowseEvent> {
        AsyncStream { continuation in
            let (number, reply) = state.withLock { state in
                state.browsedTypes.append(type)
                state.continuations[state.browsedTypes.count] = continuation
                return (state.browsedTypes.count, state.reply)
            }
            continuation.onTermination = { [weak self] _ in self?.state.withLock { $0.continuations[number] = nil } }
            if let reply { Self.pass(reply, to: continuation) }
        }
    }

    func resolve(_ service: BonjourService) async -> BonjourAddress? {
        state.withLock {
            $0.resolveRequests.append(service.name)
            return $0.addresses[service.name]
        }
    }
}

/// Time that stands still: a wait ends when the test lets its time pass, however busy the machine is.
private final class SteppedClock: AppClock {
    private typealias Wait = (duration: Duration, continuation: CheckedContinuation<Void, any Error>)
    private let waits = Mutex<[UUID: Wait]>([:])
    var now: Date { Date(timeIntervalSince1970: 0) }
    var uptime: Double { 0 }

    func sleep(for duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let isCancelled = waits.withLock { waits in
                    if Task.isCancelled { return true }
                    waits[id] = (duration, continuation)
                    return false
                }
                if isCancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            waits.withLock { $0.removeValue(forKey: id) }?.continuation.resume(throwing: CancellationError())
        }
    }

    func isWaiting(for duration: Duration) -> Bool {
        waits.withLock { $0.values.contains { $0.duration == duration } }
    }

    var isWaiting: Bool { waits.withLock { !$0.isEmpty } }

    /// Ends the waits there are.
    func passAll() {
        let passed = waits.withLock { waits in
            defer { waits = [:] }
            return Array(waits.values)
        }
        for wait in passed { wait.continuation.resume() }
    }

    /// Ends the waits of this length, once there is one.
    @MainActor
    func pass(_ duration: Duration, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitUntil({ isWaiting(for: duration) }, sourceLocation: sourceLocation)
        let passed = waits.withLock { waits in
            let passed = waits.filter { $0.value.duration == duration }
            for id in passed.keys { waits[id] = nil }
            return passed.values
        }
        for wait in passed { wait.continuation.resume() }
    }
}

@Suite struct BonjourMappingTests {
    @Test func aBrowseResultsEndpointBecomesAService() {
        let endpoint = NWEndpoint.service(name: "Jamie’s MacBook Air", type: "_rfb._tcp", domain: "local.", interface: nil)
        #expect(BonjourMapping.service(for: endpoint) == BonjourService(name: "Jamie’s MacBook Air", type: "_rfb._tcp", domain: "local."))
        let dotted = NWEndpoint.service(name: "Studio", type: "_rfb._tcp.", domain: "local.", interface: nil)
        #expect(BonjourMapping.service(for: dotted)?.type == "_rfb._tcp")
        #expect(BonjourMapping.service(for: .hostPort(host: "studio-mac.local", port: 5900)) == nil)
    }

    @Test func aDeniedLocalNetworkPermissionIsRecognisedHoweverTheBrowserReportsIt() {
        let denied = NWError.dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied))
        let other = NWError.dns(DNSServiceErrorType(kDNSServiceErr_ServiceNotRunning))
        #expect(BonjourMapping.isPolicyDenied(denied))
        #expect(!BonjourMapping.isPolicyDenied(other))
        #expect(!BonjourMapping.isPolicyDenied(.posix(.ENETDOWN)))
        #expect(BonjourMapping.access(for: DNSServiceErrorType(kDNSServiceErr_PolicyDenied)) == .refused)
        #expect(BonjourMapping.access(for: DNSServiceErrorType(kDNSServiceErr_NoError)) == .allowed)
        #expect(BonjourMapping.access(for: DNSServiceErrorType(kDNSServiceErr_ServiceNotRunning)) == .unknown)
        #expect(BonjourMapping.event(for: .waiting(denied)) == .permissionDenied)
        #expect(BonjourMapping.event(for: .failed(denied)) == .permissionDenied)
        // Waiting for a network to come back is not a failure.
        #expect(BonjourMapping.event(for: .waiting(.posix(.ENETDOWN))) == nil)
        if case .failed = BonjourMapping.event(for: .failed(other)) {} else { Issue.record("a browser failure should be reported") }
        #expect(BonjourMapping.event(for: .ready) == nil)
        #expect(BonjourMapping.event(for: .setup) == nil)
        #expect(BonjourMapping.event(for: .cancelled) == nil)
    }

    @Test func resolvedServicesBecomeConnectableComputersSortedByName() {
        func service(_ name: String) -> BonjourService { BonjourService(name: name, type: "_rfb._tcp", domain: "local.") }
        #expect(BonjourMapping.host(fromTarget: "Studio-Mac.local.") == "Studio-Mac.local")
        #expect(BonjourMapping.host(fromTarget: "10.0.0.2") == "10.0.0.2")
        let computers = BonjourMapping.computers(
            [
                service("studio Mac"): BonjourAddress(host: "Studio-Mac.local", port: 5900),
                service("Build Server"): BonjourAddress(host: "build.local", port: 5901),
                service("Mac 10"): BonjourAddress(host: "mac-10.local", port: 5900),
                service("Mac 2"): BonjourAddress(host: "mac-2.local", port: 5900),
                // The same machine advertised under a second name is listed once.
                service("Mac 2 (2)"): BonjourAddress(host: "mac-2.local", port: 5900),
            ],
            backendID: BackendID.appleScreenSharing
        )
        #expect(computers.map(\.name) == ["Build Server", "Mac 2", "Mac 10", "studio Mac"])
        #expect(computers[0] == DiscoveredComputer(name: "Build Server", host: "build.local", port: 5901, backendID: BackendID.appleScreenSharing))
        #expect(BonjourMapping.computers([:], backendID: BackendID.vnc).isEmpty)
    }
}

@Suite struct BonjourDiscoveryProviderTests {
    private let addresses = [
        "Studio Mac": BonjourAddress(host: "Studio-Mac.local", port: 5900),
        "Build Server": BonjourAddress(host: "build.local", port: 5901),
    ]

    private let studioMac = DiscoveredComputer(
        name: "Studio Mac", host: "Studio-Mac.local", port: 5900, backendID: BackendID.appleScreenSharing
    )

    private func eventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(2)) }
        #expect(condition(), sourceLocation: sourceLocation)
    }

    @Test func nothingIsBrowsedUntilTheStreamIsIterated() async throws {
        let browser = ScriptedBrowser()
        let provider = BonjourDiscoveryProvider(browser: browser)
        do {
            let stream = provider.browse()
            _ = stream
            try await Task.sleep(for: .milliseconds(30))
            #expect(browser.browsedTypes.isEmpty)
        }
        try await Task.sleep(for: .milliseconds(30))
        #expect(browser.browsedTypes.isEmpty)
    }

    @Test func servicesAreReportedOnceResolvedAndGoAwayWhenWithdrawn() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let provider = BonjourDiscoveryProvider(browser: browser, serviceType: "_rfb._tcp", backendID: BackendID.vnc)
        var events = provider.browse().makeAsyncIterator()

        #expect(await events.next() == .started)
        await eventually { browser.browsedTypes == ["_rfb._tcp"] }
        // "Ghost" is advertised but never answers: it cannot be connected to, so it is not listed.
        browser.advertise("Studio Mac", "Ghost")
        var snapshots: [[DiscoveredComputer]] = []
        while snapshots.last?.count != 1, case .results(let computers) = await events.next() { snapshots.append(computers) }
        #expect(snapshots.last == [DiscoveredComputer(name: "Studio Mac", host: "Studio-Mac.local", port: 5900, backendID: BackendID.vnc)])

        browser.advertise("Studio Mac", "Ghost", "Build Server")
        #expect(await events.next() == .results([
            DiscoveredComputer(name: "Build Server", host: "build.local", port: 5901, backendID: BackendID.vnc),
            DiscoveredComputer(name: "Studio Mac", host: "Studio-Mac.local", port: 5900, backendID: BackendID.vnc),
        ]))
        // A service that answered is not asked again, however often the browser repeats it; one that
        // did not is asked again when the browser next reports.
        #expect(browser.resolveRequests.filter { $0 != "Ghost" }.sorted() == ["Build Server", "Studio Mac"])
        // Resolutions run side by side, so the one that never answers may be asked a moment later.
        await eventually { browser.resolveRequests.contains("Ghost") }

        browser.advertise("Build Server")
        #expect(await events.next() == .results([DiscoveredComputer(name: "Build Server", host: "build.local", port: 5901, backendID: BackendID.vnc)]))
        browser.advertise()
        #expect(await events.next() == .results([]))
    }

    /// Regression: a Mac that did not answer the first time (asleep, or asked while the app
    /// was suspended) stayed off the list until a refresh, though it was still advertised.
    @Test func aMachineThatDidNotAnswerAtFirstIsAskedAgainUntilItDoes() async throws {
        let browser = ScriptedBrowser()
        let provider = BonjourDiscoveryProvider(browser: browser, retryDelay: { _ in .milliseconds(20) })
        var events = provider.browse().makeAsyncIterator()
        #expect(await events.next() == .started)
        await eventually { !browser.browsedTypes.isEmpty }
        browser.advertise("Studio Mac")
        #expect(await events.next() == .results([]))
        await eventually { browser.resolveRequests.count >= 3 }
        browser.answer("Studio Mac", with: BonjourAddress(host: "Studio-Mac.local", port: 5900))
        #expect(await events.next() == .results([DiscoveredComputer(name: "Studio Mac", host: "Studio-Mac.local", port: 5900, backendID: BackendID.appleScreenSharing)]))
        let asked = browser.resolveRequests.count
        try await Task.sleep(for: .milliseconds(100))
        #expect(browser.resolveRequests.count == asked)
    }

    /// Whether the system refuses the registration as well, or only the browsing.
    @Test(.timeLimit(.minutes(1)), arguments: [BonjourAccess.refused, .allowed])
    func aRefusalIsReportedAndTriedAgainUntilTheAppMayLook(access: BonjourAccess) async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        browser.decide(access)
        browser.replyAtOnce(.permissionDenied)
        var events = BonjourDiscoveryProvider(browser: browser, retryDelay: { _ in .milliseconds(5) }).browse().makeAsyncIterator()
        var refusals = 0
        while refusals < 6 {
            switch await events.next() {
            case .permissionDenied: refusals += 1
            case .started: #expect(access == .allowed)
            case let other: Issue.record("unexpected: \(String(describing: other))")
            }
        }
        browser.decide(.allowed)
        browser.replyAtOnce(.services([BonjourService(name: "Studio Mac", type: "_rfb._tcp", domain: "local.")]))
        var last = await events.next()
        while last == .permissionDenied || last == .started || last == .results([]) { last = await events.next() }
        #expect(last == .results([studioMac]))
    }

    /// Browsing says nothing then, so the registration has to be tried again as well.
    @Test(.timeLimit(.minutes(1))) func accessIsNoticedOnANetworkWithoutMachinesToo() async throws {
        let browser = ScriptedBrowser()
        browser.decide(.refused)
        browser.replyAtOnce(.permissionDenied)
        var events = BonjourDiscoveryProvider(browser: browser, retryDelay: { _ in .milliseconds(5) }).browse().makeAsyncIterator()
        #expect(await events.next() == .permissionDenied)
        browser.decide(.allowed)
        browser.replyAtOnce(nil)
        var last = await events.next()
        while last == .permissionDenied { last = await events.next() }
        #expect(last == .started)
    }

    /// Browsing and the registration are both refused each time. Were each to be followed by a try of its
    /// own, there would soon be any number of them.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func thereIsOneTryAtATime(theFirstIsSooner: Bool) async throws {
        let browser = ScriptedBrowser()
        browser.decide(.refused)
        browser.replyAtOnce(.permissionDenied)
        // The later of two would come after the other has been refused.
        let refusals = Mutex(0)
        let delay = { @Sendable (_: Int) -> Duration in
            refusals.withLock { count in
                count += 1
                return .milliseconds((count % 2 == 1) == theFirstIsSooner ? 20 : 35)
            }
        }
        let began = ContinuousClock.now
        let consumer = Task {
            for await _ in BonjourDiscoveryProvider(browser: browser, retryDelay: delay).browse() {}
        }
        defer { consumer.cancel() }
        await eventually { browser.browsedTypes.count >= 11 }
        #expect(ContinuousClock.now - began >= .milliseconds(200))
    }

    /// Of browsing and the question about access, what goes on is left alone.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func aTryRepeatsOnlyWhatIsOver(isBrowsingRefused: Bool) async throws {
        let browser = ScriptedBrowser()
        browser.decide(isBrowsingRefused ? nil : .refused)
        browser.replyAtOnce(isBrowsingRefused ? .permissionDenied : nil)
        var events = BonjourDiscoveryProvider(browser: browser, retryDelay: { _ in .milliseconds(5) }).browse().makeAsyncIterator()
        for _ in 0..<6 { #expect(await events.next() == .permissionDenied) }
        if isBrowsingRefused {
            #expect(browser.questions == 1 && browser.browsedTypes.count >= 6)
        } else {
            #expect(browser.browsedTypes.count == 1 && browser.isBrowsed)
        }
    }

    /// Access is switched off during a search, and stays off.
    @Test(.timeLimit(.minutes(1))) func nothingSaysThatTheAppMayLookOnceItMayNot() async throws {
        let browser = ScriptedBrowser()
        var events = BonjourDiscoveryProvider(browser: browser, retryDelay: { _ in .milliseconds(5) }).browse().makeAsyncIterator()
        #expect(await events.next() == .started)
        await eventually { browser.isBrowsed }
        browser.decide(.refused)
        browser.replyAtOnce(.permissionDenied)
        browser.send(.permissionDenied)
        for _ in 0..<6 { #expect(await events.next() == .permissionDenied) }
    }

    @Test(.timeLimit(.minutes(1))) func triesKeepTheirPaceHoweverManyFail() async throws {
        let browser = ScriptedBrowser()
        browser.replyAtOnce(.failed("there is no network"))
        let consumer = Task {
            let provider = BonjourDiscoveryProvider(browser: browser, retryDelay: { $0 == 1 ? .milliseconds(5) : .seconds(600) })
            for await _ in provider.browse() {}
        }
        defer { consumer.cancel() }
        await eventually { browser.browsedTypes.count >= 20 }
    }

    /// The browser itself says nothing in any of these cases.
    @Test(arguments: [BonjourAccess.allowed, .unknown, .refused]) func thePersonsAnswerIsReportedWhenItComes(answer: BonjourAccess) async throws {
        let browser = ScriptedBrowser()
        browser.decide(nil)
        let (told, tell) = AsyncStream<DiscoveryEvent?>.makeStream()
        let consumer = Task {
            for await event in BonjourDiscoveryProvider(browser: browser).browse() { tell.yield(event) }
            tell.yield(nil)
        }
        defer { consumer.cancel() }
        await eventually { browser.isAsked && browser.browsedTypes.count == 1 }
        browser.decide(answer)
        var events = told.makeAsyncIterator()
        #expect(await events.next() == .some(answer == .refused ? .permissionDenied : .started))
        #expect(browser.isBrowsed)
    }

    @Test(.timeLimit(.minutes(1))) func browsingRefusedWhileTheSystemAsksStartsAgainOnceItIsAllowed() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        browser.decide(nil)
        var events = BonjourDiscoveryProvider(browser: browser).browse().makeAsyncIterator()
        async let first = events.next()
        await eventually { !browser.browsedTypes.isEmpty }
        browser.send(.permissionDenied)
        #expect(await first == .permissionDenied)
        #expect(browser.browsedTypes.count == 1)
        browser.decide(.allowed)
        #expect(await events.next() == .started)
        await eventually { browser.browsedTypes.count == 2 }
        browser.advertise("Studio Mac")
        var last = await events.next()
        if last == .results([]) { last = await events.next() }
        #expect(last == .results([studioMac]))
    }

    /// Access is switched off during a search, and on again.
    @Test(.timeLimit(.minutes(1))) func machinesAreReportedAgainAfterARefusal() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        browser.replyAtOnce(.services([BonjourService(name: "Studio Mac", type: "_rfb._tcp", domain: "local.")]))
        var events = BonjourDiscoveryProvider(browser: browser, retryDelay: { _ in .milliseconds(5) }).browse().makeAsyncIterator()
        while let event = await events.next(), event != .results([studioMac]) {}
        browser.send(.permissionDenied)
        #expect(await events.next() == .permissionDenied)
        // That nobody has answered yet can be said before or after.
        var later: [DiscoveryEvent] = []
        while later.last != .results([studioMac]), let event = await events.next() { later.append(event) }
        #expect(later.filter { $0 != .results([]) } == [.started, .results([studioMac])])
    }

    /// The system may never say whether the app has access; a machine that answers does.
    @Test(.timeLimit(.minutes(1))) func aMachineThatAnswersShowsThatAccessIsOn() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        browser.decide(nil)
        var events = BonjourDiscoveryProvider(browser: browser).browse().makeAsyncIterator()
        async let first = events.next()
        await eventually { browser.isAsked && !browser.browsedTypes.isEmpty }
        browser.advertise("Studio Mac")
        #expect(await first == .results([]))
        #expect(await events.next() == .started)
        #expect(await events.next() == .results([DiscoveredComputer(name: "Studio Mac", host: "Studio-Mac.local", port: 5900, backendID: BackendID.appleScreenSharing)]))
    }

    /// After a refusal too.
    @Test(.timeLimit(.minutes(1))) func aMachineThatAnswersLaterShowsThatAccessIsOn() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        browser.decide(nil)
        browser.replyAtOnce(.permissionDenied)
        var events = BonjourDiscoveryProvider(browser: browser, retryDelay: { _ in .milliseconds(5) }).browse().makeAsyncIterator()
        #expect(await events.next() == .permissionDenied)
        browser.replyAtOnce(.services([BonjourService(name: "Studio Mac", type: "_rfb._tcp", domain: "local.")]))
        var later: [DiscoveryEvent] = []
        while later.last != .results([studioMac]), let event = await events.next() { later.append(event) }
        #expect(later.filter { $0 != .permissionDenied && $0 != .results([]) } == [.started, .results([studioMac])])
        #expect(browser.isAsked, "nothing else has said so")
    }

    /// Each machine that answers is an event of its own, and the consumer may be busy meanwhile.
    @Test(.timeLimit(.minutes(1))) func theStartIsNotLostOnANetworkWithManyMachines() async throws {
        let names = (1...40).map { "Mac \($0)" }
        let browser = ScriptedBrowser(addresses: Dictionary(uniqueKeysWithValues: names.map { ($0, BonjourAddress(host: "\($0).local", port: 5900)) }))
        browser.decide(nil)
        var events = BonjourDiscoveryProvider(browser: browser).browse().makeAsyncIterator()
        async let first = events.next()
        await eventually { browser.isAsked && !browser.browsedTypes.isEmpty }
        browser.send(.services([]))
        #expect(await first == .results([]))
        browser.send(.services(Set(names.map { BonjourService(name: $0, type: "_rfb._tcp", domain: "local.") })))
        await eventually { browser.resolveRequests.count == names.count }
        // Nothing tells from outside when the provider has passed all of them on.
        try await Task.sleep(for: .milliseconds(100))
        #expect(await events.next() == .started)
    }

    /// A machine can have moved meanwhile, or be awake again after many requests without an answer.
    @Test(.timeLimit(.minutes(1)), arguments: [BonjourBrowseEvent.permissionDenied, .failed("mDNSResponder is not running")])
    func nothingThatWasKnownOutlastsAFailure(failure: BonjourBrowseEvent) async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        browser.replyAtOnce(.services(Set(["Studio Mac", "Mac mini"].map { BonjourService(name: $0, type: "_rfb._tcp", domain: "local.") })))
        let provider = BonjourDiscoveryProvider(browser: browser, retryDelay: { $0 == 1 ? .milliseconds(5) : .seconds(600) })
        var events = provider.browse().makeAsyncIterator()
        while let event = await events.next(), event != .results([studioMac]) {}
        await eventually { browser.resolveRequests.filter { $0 == "Mac mini" }.count == 2 }
        browser.answer("Mac mini", with: BonjourAddress(host: "Mac-mini.local", port: 5900))
        browser.answer("Studio Mac", with: BonjourAddress(host: "Studio-Mac.local", port: 5901))
        browser.send(failure)
        let now = ["Mac mini": ("Mac-mini.local", 5900), "Studio Mac": ("Studio-Mac.local", 5901)].map { name, address in
            DiscoveredComputer(name: name, host: address.0, port: address.1, backendID: BackendID.appleScreenSharing)
        }.sorted(by: DiscoveredComputer.isListed(_:before:))
        var later: [DiscoveryEvent] = []
        while later.last != .results(now), let event = await events.next() { later.append(event) }
        // That nobody has answered yet can be said before or after.
        later.removeAll { $0 == .results([]) }
        #expect(later.prefix(failure == .permissionDenied ? 2 : 1) == (failure == .permissionDenied ? [.permissionDenied, .started] : [.started]))
        #expect(!later.contains(.results([studioMac])))
    }

    @Test func cancellingTheConsumerStopsBrowsing() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let provider = BonjourDiscoveryProvider(browser: browser)
        let consumer = Task {
            var seen = 0
            for await _ in provider.browse() { seen += 1 }
            return seen
        }
        await eventually { !browser.browsedTypes.isEmpty }
        browser.advertise("Studio Mac")
        #expect(browser.isBrowsed)
        consumer.cancel()
        _ = await consumer.value
        await eventually { !browser.isBrowsed }
        #expect(browser.browsedTypes.count == 1)
    }
}

/// The library with the provider behind it, and a clock that stands still. What a search does when is
/// in ``LibrarySearchTests``.
@MainActor
@Suite struct LibraryDiscoveryTests {
    private let browser = ScriptedBrowser(addresses: [
        "Studio Mac": BonjourAddress(host: "Studio-Mac.local", port: 5900),
        "Build Server": BonjourAddress(host: "build.local", port: 5901),
    ])
    private let clock = SteppedClock()
    private let firstAnswersTime = Duration.seconds(1.5)
    private let againTime = Duration.seconds(10)
    private let questionTime = Duration.seconds(1)
    private let window = UUID()

    /// With its window on screen.
    private func library(defaults: UserDefaults? = nil) throws -> LibraryModel {
        let library = LibraryModel(
            repository: ComputerRepository(container: try ComputerRepository.makeContainer(inMemory: true)), secrets: InMemorySecretStore(),
            discovery: BonjourDiscoveryProvider(browser: browser, retryDelay: { _ in .milliseconds(5) }), clock: clock, defaults: defaults
        )
        library.window(window, isOnScreen: true)
        return library
    }

    /// Searches, and waits for the first answers.
    private func search(_ library: LibraryModel, finding name: String) async throws {
        library.startDiscovery()
        try await waitUntil { browser.isBrowsed }
        browser.advertise(name)
        try await waitUntil { library.discovered.map(\.name) == [name] }
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
    }

    @Test func aSearchGoesOnUntilTheLibraryLeavesTheScreen() async throws {
        let library = try library()
        try await search(library, finding: "Studio Mac")
        browser.advertise("Studio Mac", "Build Server")
        try await waitUntil { library.discovered.map(\.name) == ["Build Server", "Studio Mac"] }
        browser.advertise("Build Server")
        try await waitUntil { library.discovered.map(\.name) == ["Build Server"] }
        #expect(!clock.isWaiting && browser.browsedTypes.count == 1, "nothing is left that could end it")

        library.window(window, isOnScreen: false)
        try await waitUntil { !browser.isBrowsed }
        #expect(library.discovered.map(\.name) == ["Build Server"])
        library.window(window, isOnScreen: true)
        try await waitUntil { browser.isBrowsed }
        // Nobody answers this time.
        try await clock.pass(againTime)
        try await waitUntil { library.discovered.isEmpty }
        #expect(browser.browsedTypes.count == 2)
        // Looking again takes the place of what goes on.
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 3 && browser.browses == 1 && clock.isWaiting(for: firstAnswersTime) }
        library.window(window, isOnScreen: false)
        try await waitUntil { !browser.isBrowsed && !clock.isWaiting }
    }

    @Test func aSearchGoesOnForAsLongAsOneOfTheWindowsIsOnScreen() async throws {
        let library = try library()
        try await search(library, finding: "Studio Mac")
        let second = UUID()
        for isOnScreen in [true, true, false, true] { library.window(second, isOnScreen: isOnScreen) }
        library.window(window, isOnScreen: false)
        #expect(browser.isBrowsed && browser.browsedTypes.count == 1)
        library.window(second, isOnScreen: false)
        try await waitUntil { !browser.isBrowsed }
        library.applicationDidBecomeActive()
        library.startDiscovery()
        library.window(second, isOnScreen: true)
        try await waitUntil { browser.isBrowsed }
        #expect(browser.browsedTypes.count == 2, "not while only another window of the app is there")
    }

    @Test func aSessionOverTheLibraryPausesItsSearch() async throws {
        let environment = await AppEnvironment.make(
            arguments: ["Marionette", "-MarionetteUITestMode", "-MarionetteScenario", "numbered-searches"], pasteboard: InMemoryPasteboard()
        )
        let (library, sessions) = (environment.library, environment.sessions)
        library.window(window, isOnScreen: true)
        library.startDiscovery()
        try await waitUntil { library.discovered.map(\.name) == ["Search 1"] }
        let session = sessions.open(.demo)
        // Nobody can see an indicator, so it does not wait for the answers, which do not come.
        await library.refreshDiscovery()
        #expect(library.discoveryState == .searching && library.discovered.map(\.name) == ["Search 1"])
        sessions.presented = nil
        // Each browsing finds a computer of its own.
        try await waitUntil { library.discovered.map(\.name).contains("Search 2") }
        session.disconnect()
    }

    @Test func searchingAtLaunchIsOffUntilTurnedOnAndRemembered() async throws {
        let suite = "BonjourTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = try library(defaults: defaults)
        #expect(!first.searchesAtLaunch)
        first.applicationDidBecomeActive()
        first.searchesAtLaunch = true
        first.applicationWillResignActive()
        first.applicationDidBecomeActive()
        #expect(first.discoveryState == .idle, "the setting is for the next launch")
        let next = try library(defaults: defaults)
        #expect(next.searchesAtLaunch && next.discoveryState == .idle)
        next.applicationDidBecomeActive()
        #expect(next.discoveryState == .searching)
        try await waitUntil { browser.isBrowsed }
    }

    /// What iOS can do with the first search while its question is up. Which of them it does, only a
    /// device can show.
    enum Meanwhile: CaseIterable, Sendable {
        case saysNothing, refusesBrowsing, refusesBoth, confirmsTheRegistration, confirmsItAndRefusesBrowsing

        var access: BonjourAccess? {
            switch self {
            case .saysNothing, .refusesBrowsing: nil
            case .refusesBoth: .refused
            case .confirmsTheRegistration, .confirmsItAndRefusesBrowsing: .allowed
            }
        }

        var refusesBrowsing: Bool { [.refusesBrowsing, .refusesBoth, .confirmsItAndRefusesBrowsing].contains(self) }
    }

    /// Nobody taps anything but Allow. The question may take the app out of front, or not.
    @Test(arguments: Meanwhile.allCases, [false, true])
    func allowingAccessFindsComputersWhateverHappensMeanwhile(meanwhile: Meanwhile, leavesTheFront: Bool) async throws {
        browser.decide(meanwhile.access)
        if meanwhile.refusesBrowsing { browser.replyAtOnce(.permissionDenied) }
        let library = try library()
        library.applicationDidBecomeActive()
        library.startDiscovery()
        try await waitUntil { !browser.browsedTypes.isEmpty }
        if leavesTheFront { library.applicationWillResignActive() }
        // As long as the person likes: several tries, and every wait is over.
        var looks = 0
        try await waitUntil {
            clock.passAll()
            looks += 1
            return looks > 20 && (browser.browsedTypes.count > 3 || !meanwhile.refusesBrowsing)
        }
        #expect(library.discovered.isEmpty)
        browser.decide(.allowed)
        browser.replyAtOnce(.services([BonjourService(name: "Studio Mac", type: "_rfb._tcp", domain: "local.")]))
        // Browsing that was not refused goes on, and finds them too.
        browser.advertise("Studio Mac")
        try await waitUntil {
            clock.passAll()
            return library.discoveryState == .searched && library.discovered.map(\.name) == ["Studio Mac"]
        }
    }

    @Test func aComputerThatLeftDuringAFailureLeavesTheList() async throws {
        let library = try library()
        try await search(library, finding: "Studio Mac")
        browser.send(.failed("mDNSResponder is not running"))
        try await waitUntil { browser.isBrowsed && browser.browsedTypes.count == 2 }
        #expect(library.discovered.map(\.name) == ["Studio Mac"])
        try await clock.pass(againTime)
        try await waitUntil { library.discovered.isEmpty }
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.map(\.name) == ["Studio Mac"] }
    }

    @Test func aSearchWhoseBrowsingAlwaysFailsSaysThatNothingWasFound() async throws {
        browser.replyAtOnce(.failed("there is no network"))
        let library = try library()
        var outcomes: [LibraryModel.SearchOutcome] = []
        library.onOutcome = { outcomes.append($0) }
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count >= 3 }
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        #expect(outcomes == [.found(0)])
        // It is noticed when there is one.
        browser.replyAtOnce(.services([BonjourService(name: "Studio Mac", type: "_rfb._tcp", domain: "local.")]))
        try await waitUntil {
            clock.passAll()
            return outcomes == [.found(0), .found(1)]
        }
    }

    /// The indicator of pulling down goes when there is something to see, or nobody to see it.
    @Test func everyRefreshEnds() async throws {
        let library = try library()
        var ended = 0
        func refresh() {
            Task {
                await library.refreshDiscovery()
                ended += 1
            }
        }
        for count in 1...2 {
            refresh()
            try await waitUntil { browser.browsedTypes.count == count }
        }
        #expect(ended == 0)
        try await clock.pass(firstAnswersTime)
        try await waitUntil { ended == 2 }
        refresh()
        try await waitUntil { browser.browsedTypes.count == 3 }
        library.sessionCoversLibrary(true)
        try await waitUntil { ended == 3 }
        library.sessionCoversLibrary(false)
        browser.decide(.refused)
        browser.replyAtOnce(.permissionDenied)
        refresh()
        try await clock.pass(questionTime)
        try await waitUntil { ended == 4 }
        #expect(library.discoveryState == .denied)
    }
}
