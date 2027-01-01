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
        var continuation: AsyncStream<BonjourBrowseEvent>.Continuation?
        var browsedTypes: [String] = []
        var failsAtOnce = false
        var isStopped = false
        var addresses: [String: BonjourAddress] = [:]
        var resolveRequests: [String] = []
    }

    private let state = Mutex(State())

    init(addresses: [String: BonjourAddress] = [:]) {
        state.withLock { $0.addresses = addresses }
    }

    var browsedTypes: [String] { state.withLock { $0.browsedTypes } }
    var isStopped: Bool { state.withLock { $0.isStopped } }
    /// Somebody waits to hear about access.
    var isAsked: Bool { state.withLock { !$0.accessRequests.isEmpty } }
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

    func send(_ event: BonjourBrowseEvent) {
        _ = state.withLock { $0.continuation?.yield(event) }
    }

    func advertise(_ names: String...) {
        send(.services(Set(names.map { BonjourService(name: $0, type: "_rfb._tcp", domain: "local.") })))
    }

    func failAtOnce() {
        state.withLock { $0.failsAtOnce = true }
    }

    func browse(type: String) -> AsyncStream<BonjourBrowseEvent> {
        AsyncStream { continuation in
            state.withLock {
                $0.browsedTypes.append(type)
                $0.continuation = continuation
                if $0.failsAtOnce { continuation.yield(.failed("Bonjour is not running")) }
            }
            continuation.onTermination = { [weak self] _ in self?.state.withLock { $0.isStopped = true } }
        }
    }

    func resolve(_ service: BonjourService) async -> BonjourAddress? {
        state.withLock {
            $0.resolveRequests.append(service.name)
            return $0.addresses[service.name]
        }
    }
}

/// Discovery on a network with one Mac, behind the system's question.
private final class GuardedDiscovery: DiscoveryProvider {
    private struct Pass {
        let output: AsyncStream<DiscoveryEvent>.Continuation
        var sent = 0
        var requested = 0
    }

    private struct State {
        var access = Access.asked
        var passes: [UUID: Pass] = [:]

        mutating func tell(_ id: UUID) {
            let events: [DiscoveryEvent] = switch access {
            case .asked: []
            case .refusedForNow, .refused: [.permissionDenied]
            case .allowed: [.started, .results([GuardedDiscovery.mac])]
            }
            for event in events { passes[id]?.output.yield(event) }
            passes[id]?.sent += events.count
            if access == .refused { passes.removeValue(forKey: id)?.output.finish() }
        }
    }

    enum Access: Sendable {
        /// The system asks, and says nothing.
        case asked
        /// The system asks, and refuses meanwhile. Its answer is still to come.
        case refusedForNow
        case refused, allowed
    }

    static let mac = DiscoveredComputer(name: "Studio Mac", host: "studio-mac.local", port: 5900, backendID: BackendID.appleScreenSharing)
    private let state = Mutex(State())

    var isBrowsed: Bool { state.withLock { !$0.passes.isEmpty } }
    var isAllowed: Bool { state.withLock { $0.access == .allowed } }
    /// The consumer has dealt with all it was told: it has asked for more.
    var hasBeenHeard: Bool { state.withLock { $0.passes.values.contains { $0.sent > 0 && $0.requested > $0.sent } } }

    func decide(_ access: Access) {
        state.withLock { state in
            state.access = access
            for id in state.passes.keys { state.tell(id) }
        }
    }

    func browse() -> AsyncStream<DiscoveryEvent> {
        let id = UUID()
        let (events, output) = AsyncStream<DiscoveryEvent>.makeStream()
        state.withLock { state in
            state.passes[id] = Pass(output: output)
            state.tell(id)
        }
        return AsyncStream(unfolding: { [weak self] in
            self?.state.withLock { $0.passes[id]?.requested += 1 }
            var iterator = events.makeAsyncIterator()
            return await iterator.next()
        }, onCancel: { [weak self] in
            _ = self?.state.withLock { $0.passes.removeValue(forKey: id) }
        })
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

    /// Lets so much time pass that every wait ends, and those that follow from it.
    @MainActor
    func passALongTime() async {
        for _ in 0..<50 {
            await Task.yield()
            for wait in waits.withLock({ waits in
                defer { waits = [:] }
                return Array(waits.values)
            }) { wait.continuation.resume() }
        }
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

    @Test func aDeniedPermissionIsReportedAndEndsTheStream() async throws {
        let browser = ScriptedBrowser()
        var events = BonjourDiscoveryProvider(browser: browser).browse().makeAsyncIterator()
        #expect(await events.next() == .started)
        await eventually { !browser.browsedTypes.isEmpty }
        browser.send(.permissionDenied)
        #expect(await events.next() == .permissionDenied)
        #expect(await events.next() == nil)
        await eventually { browser.isStopped }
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
        if answer == .refused { #expect(await events.next() == .some(nil)) }
        #expect(browser.isStopped == (answer == .refused))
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
        #expect(last == .results([DiscoveredComputer(name: "Studio Mac", host: "Studio-Mac.local", port: 5900, backendID: BackendID.appleScreenSharing)]))
        // From now on a denial is the system's last word.
        browser.send(.permissionDenied)
        #expect(await events.next() == .permissionDenied)
        #expect(await events.next() == nil)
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

    /// A machine seen before the system refused browsing answers only then: there may be others.
    @Test(.timeLimit(.minutes(1))) func browsingStartsAgainWhenAMachineAnswersAfterItWasRefused() async throws {
        let browser = ScriptedBrowser()
        browser.decide(nil)
        var events = BonjourDiscoveryProvider(browser: browser, retryDelay: { _ in .milliseconds(20) }).browse().makeAsyncIterator()
        async let first = events.next()
        await eventually { browser.isAsked && !browser.browsedTypes.isEmpty }
        browser.advertise("Studio Mac")
        #expect(await first == .results([]))
        browser.send(.permissionDenied)
        #expect(await events.next() == .permissionDenied)
        browser.answer("Studio Mac", with: BonjourAddress(host: "Studio-Mac.local", port: 5900))
        #expect(await events.next() == .started)
        await eventually { browser.browsedTypes.count == 2 }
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

    @Test func aBrowserThatFailsLeavesNothingListed() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        var events = BonjourDiscoveryProvider(browser: browser).browse().makeAsyncIterator()
        async let first = events.next()
        await eventually { !browser.browsedTypes.isEmpty }
        browser.advertise("Studio Mac")
        var last = await first
        while last != .results([DiscoveredComputer(name: "Studio Mac", host: "Studio-Mac.local", port: 5900, backendID: BackendID.appleScreenSharing)]) {
            last = await events.next()
        }
        browser.send(.failed("mDNSResponder is not running"))
        #expect(await events.next() == .results([]))
        #expect(await events.next() == nil)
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
        #expect(!browser.isStopped)
        consumer.cancel()
        _ = await consumer.value
        await eventually { browser.isStopped }
        #expect(browser.browsedTypes.count == 1)
    }

    /// Sleeps a twentieth as long, so waits measured in seconds pass quickly, and yet a busy machine
    /// gets its answers in before a search ends.
    private struct QuickClock: AppClock {
        var now: Date { Date() }
        var uptime: Double { ProcessInfo.processInfo.systemUptime }
        func sleep(for duration: Duration) async throws { try await Task.sleep(for: duration / 20) }
    }

    /// Regression: browsing the system stopped (in the background, say) left the library
    /// with nothing until a refresh, since a search that had ended still counted as running.
    ///
    /// Six waits of 2 s also outlast the 10 s that a search which is not continuous gets.
    @Test func aContinuousSearchLooksAgainWhenBrowsingStopsByItself() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let library = try await quickLibrary(browser)
        await MainActor.run { library.searchesContinuously = true }
        await eventually { browser.browsedTypes.count == 1 }
        for count in 2...7 {
            browser.send(.failed("the network went away"))
            await eventually { browser.browsedTypes.count == count }
        }
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.map(\.host) == ["Studio-Mac.local"] }
        #expect(browser.browsedTypes.count == 7)
        await library.stopDiscovery()
    }

    @MainActor
    private func quickLibrary(_ browser: ScriptedBrowser, defaults: UserDefaults? = nil) throws -> LibraryModel {
        try library(browser, clock: QuickClock(), defaults: defaults)
    }

    @MainActor
    private func library(_ browser: ScriptedBrowser, clock: any AppClock, defaults: UserDefaults? = nil) throws -> LibraryModel {
        try library(BonjourDiscoveryProvider(browser: browser), clock: clock, defaults: defaults)
    }

    @MainActor
    private func library(_ discovery: any DiscoveryProvider, clock: any AppClock, defaults: UserDefaults? = nil) throws -> LibraryModel {
        LibraryModel(
            repository: ComputerRepository(container: try ComputerRepository.makeContainer(inMemory: true)),
            secrets: InMemorySecretStore(), discovery: discovery, clock: clock, defaults: defaults
        )
    }

    private let firstAnswersTime = Duration.seconds(1.5)
    private let searchTime = Duration.seconds(10)
    private let retryTime = Duration.seconds(2)
    private let questionTime = Duration.seconds(1)

    @Test func aSearchLeavesTheNetworkAloneAfterAWhileAndKeepsWhatItFound() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let library = try await quickLibrary(browser)
        await library.startDiscovery()
        await eventually { browser.browsedTypes.count == 1 }
        browser.advertise("Studio Mac")
        await eventually { browser.isStopped }
        #expect(await library.discoveryState == .searched)
        #expect(await library.discovered.map(\.host) == ["Studio-Mac.local"])
        #expect(browser.browsedTypes.count == 1)
    }

    @MainActor
    @Test func turningContinuousSearchOffEndsTheSearchAndIsRemembered() async throws {
        let suite = "BonjourTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let browser = ScriptedBrowser(addresses: addresses)
        let library = try quickLibrary(browser, defaults: defaults)
        #expect(!library.searchesContinuously)
        library.searchesContinuously = true
        #expect(try quickLibrary(ScriptedBrowser(), defaults: defaults).searchesContinuously)
        try await waitUntil { browser.browsedTypes.count == 1 }
        browser.advertise("Studio Mac")
        try await waitUntil { library.discoveryState == .searched && library.discovered.count == 1 }
        #expect(!browser.isStopped)
        library.searchesContinuously = false
        try await waitUntil { browser.isStopped }
        #expect(library.discovered.count == 1)
        #expect(browser.browsedTypes.count == 1)
        #expect(try !quickLibrary(ScriptedBrowser(), defaults: defaults).searchesContinuously)
    }

    @MainActor
    @Test func searchingAtLaunchStartsOneSearchOnceTheAppIsInFrontAndIsRemembered() async throws {
        let suite = "BonjourTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = try quickLibrary(ScriptedBrowser(), defaults: defaults)
        #expect(!first.searchesAtLaunch)
        first.appIsInFront(true)
        #expect(first.discoveryState == .idle)
        first.searchesAtLaunch = true
        first.appIsInFront(false)
        first.appIsInFront(true)
        #expect(first.discoveryState == .idle, "the setting is for the next launch")

        let browser = ScriptedBrowser(addresses: addresses)
        let next = try quickLibrary(browser, defaults: defaults)
        #expect(next.searchesAtLaunch)
        next.appIsInFront(false)
        #expect(next.discoveryState == .idle)
        next.appIsInFront(true)
        #expect(next.discoveryState == .searching)
        try await waitUntil { browser.browsedTypes.count == 1 }
        browser.advertise("Studio Mac")
        // It ends as any other search does, and coming back to the app starts no second one.
        try await waitUntil { browser.isStopped }
        #expect(next.discovered.map(\.host) == ["Studio-Mac.local"])
        next.appIsInFront(false)
        next.appIsInFront(true)
        #expect(next.discoveryState == .searched)
        #expect(browser.browsedTypes.count == 1)
    }

    @MainActor
    @Test func aContinuousSearchStartsWithTheAppAndGoesOnAfterLookingAgain() async throws {
        let suite = "BonjourTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try quickLibrary(ScriptedBrowser(), defaults: defaults).searchesContinuously = true

        let browser = ScriptedBrowser(addresses: addresses)
        let library = try quickLibrary(browser, defaults: defaults)
        #expect(library.discoveryState == .idle)
        library.appIsInFront(true)
        try await waitUntil { browser.browsedTypes.count == 1 && library.discoveryState == .searched }
        library.appIsInFront(false)
        library.appIsInFront(true)
        #expect(library.discoveryState == .searched, "it was never interrupted")

        await library.refreshDiscovery()
        try await waitUntil { browser.browsedTypes.count == 2 }
        // Six waits of 2 s outlast the 10 s that any other search gets.
        for count in 3...8 {
            browser.send(.failed("the network went away"))
            try await waitUntil { browser.browsedTypes.count == count }
        }
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.map(\.host) == ["Studio-Mac.local"] }
        library.stopDiscovery()
    }

    /// The system's Local Network question outlasts a search that waits for its answer.
    @Test func aSearchInterruptedByLeavingTheAppStartsOverOnReturn() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let library = try await quickLibrary(browser)
        await library.appIsInFront(false)
        await library.appIsInFront(true)
        #expect(await library.discoveryState == .idle, "returning starts no search that was not asked for")
        await MainActor.run {
            library.startDiscovery()
            library.appIsInFront(false)
        }
        await eventually { browser.isStopped }
        #expect(browser.browsedTypes.count == 1)
        await library.appIsInFront(true)
        await eventually { browser.browsedTypes.count == 2 }
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.map(\.host) == ["Studio-Mac.local"] }
    }

    /// A Mac that is slow to answer is only found late in the 10 s.
    @MainActor
    @Test func aSearchLeftAfterItsFirstAnswersStartsOverOnReturnToo() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 1 }
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        library.appIsInFront(false)
        library.appIsInFront(true)
        try await waitUntil { browser.browsedTypes.count == 2 }
    }

    /// The provider reports an empty network when browsing fails.
    @MainActor
    @Test func aSearchKeepsWhatItFoundWhenBrowsingFails() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 1 }
        browser.advertise("Studio Mac")
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched && library.discovered.count == 1 }
        browser.send(.failed("the network went away"))
        try await clock.pass(retryTime)
        try await waitUntil { browser.browsedTypes.count == 2 }
        browser.advertise("Build Server")
        try await waitUntil { library.discovered.map(\.host) == ["build.local", "Studio-Mac.local"] }
    }

    @MainActor
    @Test func aComputerRenamedSinceTheLastSearchIsListedOnce() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        browser.answer("Desk Mac", with: BonjourAddress(host: "Studio-Mac.local", port: 5900))
        let library = try quickLibrary(browser)
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 1 }
        browser.advertise("Studio Mac")
        try await waitUntil { library.discoveryState == .searched && library.discovered.count == 1 }
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 2 }
        browser.advertise("Desk Mac")
        var names: [String] = []
        try await waitUntil {
            names = library.discovered.map(\.name)
            return names.contains("Desk Mac")
        }
        #expect(names == ["Desk Mac"])
        library.stopDiscovery()
    }

    @Test func lookingAgainKeepsWhatWasFoundUntilTheFirstAnswersAreIn() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let library = try await quickLibrary(browser)
        await library.startDiscovery()
        await eventually { browser.browsedTypes.count == 1 }
        browser.advertise("Studio Mac")
        try await waitUntil { library.discoveryState == .searched && library.discovered.count == 1 }
        let shown = await MainActor.run {
            library.startDiscovery()
            return library.discovered.map(\.host)
        }
        #expect(shown == ["Studio-Mac.local"])
        // Nothing answers this time.
        try await waitUntil { library.discoveryState == .searched }
        #expect(await library.discovered.isEmpty)
        await library.stopDiscovery()
    }

    @MainActor
    @Test func aSearchKeepsWhatItFoundWhenBrowsingFailsBeforeTheFirstAnswersAreIn() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 1 }
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.count == 1 }
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }

        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 2 }
        browser.advertise("Build Server")
        try await waitUntil { library.discovered.count == 2 }
        browser.send(.failed("the network went away"))
        try await waitUntil { clock.isWaiting(for: retryTime) }
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        #expect(library.discovered.map(\.host) == ["build.local"], "only what this search found")
    }

    @MainActor
    @Test func aComputerThatAnswersLateIsListedByName() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 1 }
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.count == 1 }
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        browser.advertise("Studio Mac", "Build Server")
        try await waitUntil { library.discovered.count == 2 }
        #expect(library.discovered.map(\.name) == ["Build Server", "Studio Mac"])
    }

    /// The provider reports a network only when it changes, so nothing else would correct the list.
    @MainActor
    @Test func turningContinuousSearchOnShowsWhoIsThereNow() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 1 }
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.count == 1 }
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        browser.advertise("Build Server")
        try await waitUntil { library.discovered.count == 2 }
        library.searchesContinuously = true
        #expect(library.discovered.map(\.host) == ["build.local"])
    }

    @MainActor
    @Test func turningContinuousSearchOnBeforeTheFirstAnswersKeepsWhatIsShown() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 1 }
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.count == 1 }
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        library.startDiscovery()
        library.searchesContinuously = true
        #expect(library.discovered.map(\.host) == ["Studio-Mac.local"])
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        #expect(library.discovered.isEmpty)
    }

    @MainActor
    @Test func turningContinuousSearchOnDuringASearchKeepsItGoing() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 1 && clock.isWaiting(for: searchTime) }
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        library.searchesContinuously = true
        #expect(!clock.isWaiting(for: searchTime), "nothing is left to end the search")
        browser.send(.failed("the network went away"))
        try await clock.pass(retryTime)
        try await waitUntil { browser.browsedTypes.count == 2 }
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.map(\.host) == ["Studio-Mac.local"] }
    }

    @MainActor
    @Test func turningContinuousSearchOffBeforeTheFirstAnswersLetsTheSearchFinish() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        library.searchesContinuously = true
        library.searchesContinuously = false
        #expect(library.discoveryState == .searching)
        try await waitUntil { browser.browsedTypes.count == 1 }
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.count == 1 }
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        #expect(!browser.isStopped)
        try await clock.pass(searchTime)
        try await waitUntil { browser.isStopped }
        #expect(library.discovered.map(\.host) == ["Studio-Mac.local"])
    }

    @MainActor
    @Test func aSearchAfterAccessWasAllowedFindsComputers() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 1 }
        browser.send(.permissionDenied)
        try await clock.pass(questionTime)
        try await waitUntil { library.discoveryState == .denied }
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 2 }
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.count == 1 }
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        #expect(library.discovered.map(\.host) == ["Studio-Mac.local"])
    }

    /// What can happen around the system's question. Time passes in between, as much as the person likes.
    enum Turn: String, CaseIterable, Sendable {
        case refusedForNow, refused, allowed, left, cameBack
    }

    /// Every order in which a search can be refused early or not, the app can leave and come back, and the
    /// person can allow access. After a refusal for good, the library learns of it when the app comes back.
    static let ordersOfEvents: [[Turn]] = {
        var orders: [[Turn]] = []
        func extend(_ order: [Turn]) {
            let isAway = order.last { $0 == .left || $0 == .cameBack } == .left
            if let allowed = order.firstIndex(of: .allowed), !isAway,
               !order.contains(.refused) || order[allowed...].contains(.cameBack) { orders.append(order) }
            guard order.count < 6 else { return }
            for turn in Turn.allCases {
                let fits = switch turn {
                case .refusedForNow, .refused: !order.contains { [.refusedForNow, .refused, .allowed].contains($0) }
                case .allowed: !order.contains(.allowed)
                case .left: !isAway
                case .cameBack: isAway
                }
                if fits { extend(order + [turn]) }
            }
        }
        extend([])
        return orders
    }()

    @MainActor
    @Test(arguments: ordersOfEvents) func allowingAccessFindsComputersInWhateverOrderThingsHappen(order: [Turn]) async throws {
        let discovery = GuardedDiscovery()
        let clock = SteppedClock()
        let library = try library(discovery, clock: clock)
        defer { library.stopDiscovery() }
        var outcomes: [LibraryModel.SearchOutcome] = []
        library.onOutcome = { outcomes.append($0) }
        library.appIsInFront(true)
        library.startDiscovery()
        #expect(library.isWaitingForAccess)
        var (isAway, wasRefused) = (false, false)
        /// The library knows all that the network has said: a Mac answers sooner than a search ends.
        func isUpToDate() -> Bool {
            if !library.isRunning || clock.isWaiting(for: questionTime) { return true }
            // Refused while the app is away, a search starts over only on return.
            guard discovery.isBrowsed else { return isAway && wasRefused }
            return !discovery.isAllowed || discovery.hasBeenHeard
        }
        for turn in order {
            try await waitUntil { isUpToDate() }
            await clock.passALongTime()
            switch turn {
            case .refusedForNow:
                discovery.decide(.refusedForNow)
            case .refused:
                wasRefused = true
                discovery.decide(.refused)
            case .allowed:
                discovery.decide(.allowed)
            case .left, .cameBack:
                isAway = turn == .left
                library.appIsInFront(!isAway)
            }
        }
        try await waitUntil { isUpToDate() }
        try await waitUntil {
            await clock.passALongTime()
            return !library.isRunning
        }
        #expect(!discovery.isBrowsed)
        #expect(!library.isWaitingForAccess)
        #expect(library.discoveryState == .searched)
        #expect(library.discovered == [GuardedDiscovery.mac])
        #expect(outcomes.last == .found(1))
        #expect(!outcomes.contains(.found(0)), "nothing is known to be missing while the system asks")
    }

    @MainActor
    @Test func aSearchGetsItsTimeOnceTheSystemAllowsIt() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        browser.decide(nil)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 1 }
        await clock.passALongTime()
        #expect(library.discoveryState == .searching)
        #expect(!browser.isStopped)
        // The settings apply as at any other time.
        library.searchesContinuously = true
        library.searchesContinuously = false
        await clock.passALongTime()
        #expect(!browser.isStopped)
        browser.decide(.allowed)
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        #expect(!browser.isStopped)
        try await clock.pass(searchTime)
        try await waitUntil { browser.isStopped }
        #expect(browser.browsedTypes.count == 1)
    }

    /// The failure comes before the system's answer each time, and the search ends all the same.
    @MainActor
    @Test func aSearchWhoseBrowsingAlwaysFailsEnds() async throws {
        let browser = ScriptedBrowser()
        browser.decide(nil)
        browser.failAtOnce()
        let clock = SteppedClock()
        let library = try library(BonjourDiscoveryProvider(browser: browser, retryDelay: { _ in .milliseconds(5) }), clock: clock)
        defer { library.stopDiscovery() }
        var outcomes: [LibraryModel.SearchOutcome] = []
        library.onOutcome = { outcomes.append($0) }
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count >= 4 }
        #expect(library.discoveryState == .searching)
        browser.decide(.allowed)
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        try await clock.pass(searchTime)
        try await waitUntil { !library.isRunning }
        #expect(outcomes == [.found(0)])
    }

    @MainActor
    @Test func browsingThatFailsWhileTheSystemAsksIsTriedAgain() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        browser.decide(nil)
        let library = try library(BonjourDiscoveryProvider(browser: browser, retryDelay: { _ in .milliseconds(5) }), clock: SteppedClock())
        defer { library.stopDiscovery() }
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 1 }
        browser.send(.failed("the network went away"))
        try await waitUntil { browser.browsedTypes.count == 2 }
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.map(\.host) == ["Studio-Mac.local"] }
        #expect(browser.browsedTypes.count == 2)
    }

    /// Allowed within the second that a denial waits: nobody is told that access is off.
    @MainActor
    @Test func aDenialThatIsTakenBackAtOnceIsNotShown() async throws {
        let discovery = GuardedDiscovery()
        let clock = SteppedClock()
        let library = try library(discovery, clock: clock)
        defer { library.stopDiscovery() }
        var outcomes: [LibraryModel.SearchOutcome] = []
        library.onOutcome = { outcomes.append($0) }
        library.startDiscovery()
        try await waitUntil { discovery.isBrowsed }
        discovery.decide(.refusedForNow)
        try await waitUntil { clock.isWaiting(for: questionTime) }
        discovery.decide(.allowed)
        try await waitUntil { discovery.hasBeenHeard }
        await clock.passALongTime()
        try await waitUntil { library.discoveryState == .searched }
        #expect(outcomes == [.found(1)])
    }

    /// Whatever the system says or does not say about access, a computer that answers shows that it is on.
    @MainActor
    @Test func aComputerThatAnswersStartsTheTimeOfASearchToo() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        browser.decide(nil)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 1 }
        browser.advertise("Studio Mac")
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        try await clock.pass(searchTime)
        try await waitUntil { browser.isStopped }
        #expect(library.discovered.map(\.host) == ["Studio-Mac.local"])
    }

    /// iOS may refuse the search that makes it ask, before its question is on screen or after.
    @MainActor
    @Test(arguments: [false, true]) func allowingAccessAfterAnEarlyDenialFindsComputers(leavesFirst: Bool) async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        browser.decide(nil)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        var outcomes: [LibraryModel.SearchOutcome] = []
        library.onOutcome = { outcomes.append($0) }
        library.appIsInFront(true)
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 1 }
        if leavesFirst { library.appIsInFront(false) }
        browser.decide(.refused)
        try await waitUntil { browser.isStopped }
        if !leavesFirst {
            library.appIsInFront(false)
            try await clock.pass(questionTime)
        }
        // The question stays up for as long as the person likes.
        for _ in 0..<50 {
            await Task.yield()
            #expect(library.discoveryState == .searching)
        }
        browser.decide(.allowed)
        library.appIsInFront(true)
        try await waitUntil { browser.browsedTypes.count == 2 }
        #expect(library.discoveryState == .searching)
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.count == 1 }
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        #expect(outcomes == [.found(1)])
    }

    @MainActor
    @Test func eachReturnTriesOnceMoreWhileAccessIsOff() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        browser.decide(.refused)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        var outcomes: [LibraryModel.SearchOutcome] = []
        library.onOutcome = { outcomes.append($0) }
        library.appIsInFront(true)
        library.startDiscovery()
        for count in 1...4 {
            try await waitUntil { browser.browsedTypes.count == count }
            // The second try has no answer yet when the app leaves again.
            if count != 2 {
                try await clock.pass(questionTime)
                // The denial has counted; the library has been showing one since the first.
                try await waitUntil { !library.isRunning }
            }
            #expect(library.discoveryState == .denied)
            library.appIsInFront(false)
            #expect(browser.browsedTypes.count == count, "only a return tries again")
            browser.decide([nil, .refused, .refused, .allowed][count - 1])
            library.appIsInFront(true)
            #expect(library.discoveryState == .denied, "the library stays as it is until there is something else to say")
        }
        #expect(outcomes == [.denied])
        // Access is on now, which shows before a computer has answered.
        try await waitUntil { library.discoveryState == .searching }
        #expect(browser.browsedTypes.count == 5)
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.count == 1 }
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        #expect(outcomes == [.denied, .found(1)])
    }

    @MainActor
    @Test func aDenialJustBeforeASearchEndsStillCounts() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        library.startDiscovery()
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched && clock.isWaiting(for: searchTime) }
        browser.send(.permissionDenied)
        try await waitUntil { clock.isWaiting(for: questionTime) && !clock.isWaiting(for: searchTime) }
        try await clock.pass(questionTime)
        try await waitUntil { library.discoveryState == .denied }
    }

    /// A continuous search, which does not start over on return once its first answers are in, is refused
    /// while the app is away, or just before it leaves for a moment.
    @MainActor
    @Test(arguments: [false, true]) func aDenialCountsOnlyWhileTheAppStaysInFront(leavesFirst: Bool) async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        var outcomes: [LibraryModel.SearchOutcome] = []
        library.onOutcome = { outcomes.append($0) }
        library.searchesContinuously = true
        library.appIsInFront(true)
        library.startDiscovery()
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        let count = browser.browsedTypes.count
        if leavesFirst { library.appIsInFront(false) }
        browser.send(.permissionDenied)
        try await waitUntil { library.discoveryState == .searching }
        if !leavesFirst { library.appIsInFront(false) }
        library.appIsInFront(true)
        try await waitUntil { browser.browsedTypes.count == count + 1 }
        #expect(library.discoveryState == .searching)
        browser.send(.permissionDenied)
        try await clock.pass(questionTime)
        try await waitUntil { library.discoveryState == .denied }
        #expect(outcomes == [.found(0), .denied])
    }

    @MainActor
    @Test func theFirstComputerToAnswerIsReportedAlsoWhileTheAppIsAway() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        var outcomes: [LibraryModel.SearchOutcome] = []
        library.onOutcome = { outcomes.append($0) }
        library.searchesContinuously = true
        library.appIsInFront(true)
        library.startDiscovery()
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        library.appIsInFront(false)
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.count == 1 }
        #expect(outcomes == [.found(0), .found(1)], "this search does not start over on return")
    }

    @MainActor
    @Test func everySearchThePersonStartsHasItsOwnOutcome() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        var outcomes: [LibraryModel.SearchOutcome] = []
        library.onOutcome = { outcomes.append($0) }
        for count in 1...2 {
            library.startDiscovery()
            try await waitUntil { browser.browsedTypes.count == count }
            #expect(library.discoveryState == .searching, "after a denial too, the person sees that something happens")
            browser.send(.permissionDenied)
            try await clock.pass(questionTime)
            try await waitUntil { library.discoveryState == .denied }
        }
        #expect(outcomes == [.denied, .denied])
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 3 }
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        #expect(outcomes == [.denied, .denied, .found(0)])
        // The first computer after that is news. Those that follow it are not.
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.count == 1 }
        browser.advertise("Studio Mac", "Build Server")
        try await waitUntil { library.discovered.count == 2 }
        #expect(outcomes == [.denied, .denied, .found(0), .found(1)])
    }

    /// The Local Network question can stay up for longer than the first answers get.
    @MainActor
    @Test func aSearchThatIsToStartOverHasNoOutcomeYet() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        var outcomes: [LibraryModel.SearchOutcome] = []
        library.onOutcome = { outcomes.append($0) }
        library.appIsInFront(true)
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 1 }
        library.appIsInFront(false)
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.count == 1 }
        #expect(outcomes.isEmpty)
        library.appIsInFront(true)
        try await waitUntil { browser.browsedTypes.count == 2 }
        browser.advertise("Studio Mac")
        browser.advertise("Studio Mac", "Build Server")
        try await waitUntil { library.discovered.count == 2 }
        #expect(outcomes.isEmpty)
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        #expect(outcomes == [.found(2)])
    }

    @MainActor
    @Test func aSearchNobodyAskedForHasNoOutcome() async throws {
        let suite = "BonjourTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "library.searchesAtLaunch")
        let browser = ScriptedBrowser(addresses: addresses)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock, defaults: defaults)
        defer { library.stopDiscovery() }
        var outcomes: [LibraryModel.SearchOutcome] = []
        library.onOutcome = { outcomes.append($0) }
        // At launch, then for turning Search Continuously on.
        library.appIsInFront(true)
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        try await clock.pass(searchTime)
        try await waitUntil { browser.isStopped }
        library.searchesContinuously = true
        try await waitUntil { browser.browsedTypes.count == 2 }
        browser.advertise("Studio Mac")
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched && library.discovered.count == 1 }
        #expect(outcomes.isEmpty)
        // Refresh is the person's, and only its first answers count.
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 3 }
        browser.advertise("Studio Mac", "Build Server")
        try await waitUntil { library.discovered.count == 2 }
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        browser.advertise()
        try await waitUntil { library.discovered.isEmpty }
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.count == 1 }
        #expect(outcomes == [.found(2)])
    }

    /// Turned off while a search is being tried again after a denial, which still shows.
    @MainActor
    @Test func turningContinuousSearchOffDuringATryAfterADenialLetsItFinish() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        library.appIsInFront(true)
        library.searchesContinuously = true
        try await waitUntil { browser.browsedTypes.count == 1 }
        browser.send(.permissionDenied)
        try await clock.pass(questionTime)
        try await waitUntil { library.discoveryState == .denied }
        library.appIsInFront(false)
        library.appIsInFront(true)
        try await waitUntil { browser.browsedTypes.count == 2 }
        library.searchesContinuously = false
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.count == 1 }
        try await clock.pass(firstAnswersTime)
        try await clock.pass(searchTime)
        try await waitUntil { library.discoveryState == .searched }
        #expect(library.discovered.count == 1)
    }

    @MainActor
    @Test func aSearchWithoutANetworkSaysThatNothingWasFound() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        library.startDiscovery()
        try await waitUntil { browser.browsedTypes.count == 1 }
        browser.send(.failed("there is no network"))
        try await waitUntil { clock.isWaiting(for: retryTime) }
        try await clock.pass(firstAnswersTime)
        try await waitUntil { library.discoveryState == .searched }
        #expect(library.discovered.isEmpty)
    }

    @MainActor
    @Test func twoRefreshesAtOnceBothEnd() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let clock = SteppedClock()
        let library = try library(browser, clock: clock)
        defer { library.stopDiscovery() }
        var ended = 0
        for count in 1...2 {
            Task {
                await library.refreshDiscovery()
                ended += 1
            }
            try await waitUntil { browser.browsedTypes.count == count }
        }
        try await clock.pass(firstAnswersTime)
        try await waitUntil { ended == 2 }
        #expect(library.discoveryState == .searched)
    }

    @Test func theLibrarySearchesThroughTheProvider() async throws {
        let browser = ScriptedBrowser(addresses: addresses)
        let library = await LibraryModel(
            repository: ComputerRepository(container: try ComputerRepository.makeContainer(inMemory: true)),
            secrets: InMemorySecretStore(), discovery: BonjourDiscoveryProvider(browser: browser), clock: SystemClock()
        )
        #expect(browser.browsedTypes.isEmpty)
        await library.startDiscovery()
        await eventually { !browser.browsedTypes.isEmpty }
        browser.advertise("Studio Mac")
        try await waitUntil { library.discovered.map(\.host) == ["Studio-Mac.local"] }
        await library.stopDiscovery()
        await eventually { browser.isStopped }
    }
}
