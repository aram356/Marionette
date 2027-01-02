// Copyright © 2026 Turing Software, LLC
// SPDX-License-Identifier: Apache-2.0

import dnssd
import Foundation
import Network
import Synchronization

// MARK: - Seam

/// One advertised service, as a browser reports it: not yet somewhere a connection can go.
struct BonjourService: Sendable, Hashable {
    /// The instance name: for a Mac, its computer name ("Jamie’s MacBook Air").
    var name: String
    /// For example "_rfb._tcp".
    var type: String
    /// For example "local.".
    var domain: String
}

/// Where a service is: the advertising machine's host name and the service's port.
struct BonjourAddress: Sendable, Hashable {
    var host: String
    var port: UInt16
}

enum BonjourBrowseEvent: Sendable, Hashable {
    /// Every service currently advertised; replaces the previous set.
    case services(Set<BonjourService>)
    /// The app may not use the local network. Terminal.
    case permissionDenied
    /// Browsing stopped for another reason. Terminal.
    case failed(String)
}

/// What the system says about the app's use of the local network.
enum BonjourAccess: Sendable, Hashable {
    case allowed
    case refused
    /// The system could not be asked.
    case unknown
}

/// What discovery needs from the network. The live one is Network.framework and DNS-SD; tests script one.
protocol BonjourBrowsing: Sendable {
    /// Whether the app may use the local network. While the system asks the person, this waits for the
    /// answer, however long that takes.
    func access() async -> BonjourAccess
    /// Browses for one service type until the stream is dropped.
    func browse(type: String) -> AsyncStream<BonjourBrowseEvent>
    /// Asks the advertising machine for its host name and the service's port. `nil` if it does not answer.
    func resolve(_ service: BonjourService) async -> BonjourAddress?
}

// MARK: - Mapping

/// The pure steps between what the network reports and what the library shows.
enum BonjourMapping {
    /// The service behind a browse result's endpoint; `nil` for endpoints that are not services.
    static func service(for endpoint: NWEndpoint) -> BonjourService? {
        guard case .service(let name, let type, let domain, _) = endpoint else { return nil }
        return BonjourService(name: name, type: type.hasSuffix(".") ? String(type.dropLast()) : type, domain: domain)
    }

    /// Whether an error is the system refusing local network access to this app.
    static func isPolicyDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error { return code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) }
        return false
    }

    /// What the system's reply to a registration says about access.
    static func access(for code: DNSServiceErrorType) -> BonjourAccess {
        switch Int(code) {
        case kDNSServiceErr_NoError: .allowed
        case kDNSServiceErr_PolicyDenied: .refused
        default: .unknown
        }
    }

    /// What a browser's state means for discovery, if anything. A denied local-network permission
    /// shows up as "waiting" with the policy error, not as a failure.
    static func event(for state: NWBrowser.State) -> BonjourBrowseEvent? {
        switch state {
        case .waiting(let error):
            isPolicyDenied(error) ? .permissionDenied : nil
        case .failed(let error):
            isPolicyDenied(error) ? .permissionDenied : .failed(String(describing: error))
        default:
            nil
        }
    }

    /// A host name as connections take it: DNS-SD reports it fully qualified, with a trailing dot.
    static func host(fromTarget target: String) -> String {
        target.hasSuffix(".") ? String(target.dropLast()) : target
    }

    /// The machines to show: one per address, sorted by name.
    static func computers(_ resolved: [BonjourService: BonjourAddress], backendID: String) -> [DiscoveredComputer] {
        var seen = Set<String>()
        return resolved
            .map { DiscoveredComputer(name: $0.key.name, host: $0.value.host, port: $0.value.port, backendID: backendID) }
            .sorted(by: DiscoveredComputer.isListed(_:before:))
            .filter { seen.insert($0.id).inserted }
    }
}

// MARK: - Provider

/// Finds machines that advertise Screen Sharing or VNC (`_rfb._tcp`) with Bonjour.
///
/// Each machine is reported with its `.local` host name and port, which is what a connection needs
/// and stays valid when its address changes. Nothing touches the network until the stream returned
/// by ``browse()`` is first iterated, so the Local Network prompt appears when the user looks for
/// computers and not before. The app's Info.plist must list the service type and
/// ``NetworkBonjourBrowser/accessServiceType`` under `NSBonjourServices`, and explain itself in
/// `NSLocalNetworkUsageDescription`.
///
/// It keeps trying for as long as the stream is iterated, whether browsing fails or the system refuses
/// it. Each browsing starts from scratch: nothing that was known before holds after a failure. The system
/// asks once per install and then refuses at once, so access that is allowed later, in Settings or behind
/// the question, is noticed without the app asking anybody.
public struct BonjourDiscoveryProvider: DiscoveryProvider {
    public var serviceType: String
    /// The back end discovered machines are saved with. Screen Sharing by default: its connection
    /// ladder ends in plain VNC, so a machine that is not a Mac still connects.
    public var backendID: String
    let browser: any BonjourBrowsing
    /// How long to wait before asking an advertised machine for its address again, by attempt
    /// (1 for the first retry). A machine that does not answer at once (one waking from sleep, or
    /// asked while this app was suspended) is asked again for as long as it is advertised. After a failure
    /// or a refusal the wait for the next try is always the first.
    let retryDelay: @Sendable (Int) -> Duration

    public init(serviceType: String = "_rfb._tcp", backendID: String = BackendID.appleScreenSharing) {
        self.init(browser: NetworkBonjourBrowser(), serviceType: serviceType, backendID: backendID)
    }

    init(
        browser: any BonjourBrowsing, serviceType: String = "_rfb._tcp", backendID: String = BackendID.appleScreenSharing,
        retryDelay: @escaping @Sendable (Int) -> Duration = { .seconds(min(1 << min($0, 5), 30)) }
    ) {
        self.browser = browser
        self.serviceType = serviceType
        self.backendID = backendID
        self.retryDelay = retryDelay
    }

    public func browse() -> AsyncStream<DiscoveryEvent> {
        let run = Run(browser: browser, serviceType: serviceType, backendID: backendID, retryDelay: retryDelay)
        // The run is owned by the stream: dropping the stream, or cancelling its consumer, stops it.
        return AsyncStream(unfolding: { await run.next() }, onCancel: { run.stop() })
    }

    /// What goes on behind one stream, started by the first request for an event.
    private final class Run: Sendable {
        private struct State {
            var channel: (events: AsyncStream<DiscoveryEvent>, task: Task<Void, Never>)?
            var isStopped = false
        }

        private let browser: any BonjourBrowsing
        private let serviceType: String
        private let backendID: String
        private let retryDelay: @Sendable (Int) -> Duration
        private let state = Mutex(State())

        init(browser: any BonjourBrowsing, serviceType: String, backendID: String, retryDelay: @escaping @Sendable (Int) -> Duration) {
            self.browser = browser
            self.serviceType = serviceType
            self.backendID = backendID
            self.retryDelay = retryDelay
        }

        deinit {
            stop()
        }

        func next() async -> DiscoveryEvent? {
            let events: AsyncStream<DiscoveryEvent>? = state.withLock { state in
                if state.isStopped { return nil }
                if state.channel == nil { state.channel = start() }
                return state.channel?.events
            }
            guard let events else { return nil }
            var iterator = events.makeAsyncIterator()
            return await iterator.next()
        }

        func stop() {
            state.withLock { state in
                state.isStopped = true
                state.channel?.task.cancel()
                state.channel = nil
            }
        }

        private enum Input: Sendable {
            case access(BonjourAccess)
            case found([DiscoveredComputer])
            case browsingEnded(isRefused: Bool)
            case tryAgain
        }

        private func start() -> (events: AsyncStream<DiscoveryEvent>, task: Task<Void, Never>) {
            let (events, output) = AsyncStream<DiscoveryEvent>.makeStream()
            let browsing = Browsing(browser: browser, serviceType: serviceType, backendID: backendID, retryDelay: retryDelay)
            let task = Task { [browser, retryDelay] in
                defer { output.finish() }
                // Tries go on for as long as the stream does: the group must not keep the ones that are over.
                await withDiscardingTaskGroup { group in
                    let (inputs, input) = AsyncStream<Input>.makeStream()
                    var (hasAccess, isAsking, isBrowsing, willTryAgain) = (false, false, false, false)
                    func ask() {
                        isAsking = true
                        group.addTask { input.yield(.access(await browser.access())) }
                    }
                    func browse() {
                        isBrowsing = true
                        group.addTask {
                            let isRefused = await browsing.run { input.yield(.found($0)) }
                            input.yield(.browsingEnded(isRefused: isRefused))
                        }
                    }
                    func begin() {
                        hasAccess = true
                        output.yield(.started)
                        if !isBrowsing { browse() }
                    }
                    /// One at a time: browsing and the question about access can both be refused.
                    func tryAgain() {
                        guard !willTryAgain else { return }
                        willTryAgain = true
                        group.addTask {
                            try? await Task.sleep(for: retryDelay(1))
                            input.yield(.tryAgain)
                        }
                    }
                    func refuse() {
                        hasAccess = false
                        output.yield(.permissionDenied)
                        tryAgain()
                    }
                    // Side by side: a browser says nothing while the system asks the person, nor when it
                    // is allowed to browse a network without machines.
                    ask()
                    browse()
                    for await item in inputs {
                        switch item {
                        case .access(let access):
                            isAsking = false
                            // A machine that has answered settles it.
                            guard !hasAccess else { continue }
                            if access == .refused { refuse() } else { begin() }
                        case .found(let computers):
                            if !hasAccess, !computers.isEmpty { begin() }
                            output.yield(.results(computers))
                        case .browsingEnded(let isRefused):
                            isBrowsing = false
                            if isRefused { refuse() } else { tryAgain() }
                        case .tryAgain:
                            willTryAgain = false
                            if hasAccess {
                                if !isBrowsing { begin() }
                            } else {
                                if !isAsking { ask() }
                                if !isBrowsing { browse() }
                            }
                        }
                    }
                    group.cancelAll()
                }
            }
            return (events, task)
        }
    }

    /// Browsing until it fails, with the addresses of the machines it finds.
    private struct Browsing: Sendable {
        let browser: any BonjourBrowsing
        let serviceType: String
        let backendID: String
        let retryDelay: @Sendable (Int) -> Duration

        private enum Input: Sendable {
            case browse(BonjourBrowseEvent)
            case resolved(BonjourService, BonjourAddress?)
        }

        /// Passes on who is there, each time that changes. Returns whether the system refused it.
        func run(found: @escaping @Sendable ([DiscoveredComputer]) -> Void) async -> Bool {
            await withDiscardingTaskGroup { group in
                defer { group.cancelAll() }
                let (inputs, input) = AsyncStream<Input>.makeStream()
                group.addTask { for await event in browser.browse(type: serviceType) { input.yield(.browse(event)) } }
                var advertised = Set<BonjourService>()
                var resolving = Set<BonjourService>()
                var resolved: [BonjourService: BonjourAddress] = [:]
                var failedResolves: [BonjourService: Int] = [:]
                var reported: [DiscoveredComputer]?
                func report() {
                    let computers = BonjourMapping.computers(resolved, backendID: backendID)
                    guard computers != reported else { return }
                    reported = computers
                    found(computers)
                }
                for await item in inputs {
                    switch item {
                    case .browse(.services(let services)):
                        advertised = services
                        resolved = resolved.filter { services.contains($0.key) }
                        failedResolves = failedResolves.filter { services.contains($0.key) }
                        for service in services where resolved[service] == nil && !resolving.contains(service) {
                            resolving.insert(service)
                            group.addTask { input.yield(.resolved(service, await browser.resolve(service))) }
                        }
                        report()
                    case .browse(.permissionDenied):
                        return true
                    case .browse(.failed):
                        return false
                    case .resolved(let service, let address):
                        guard advertised.contains(service) else {
                            resolving.remove(service)
                            continue
                        }
                        if let address {
                            resolving.remove(service)
                            failedResolves[service] = nil
                            resolved[service] = address
                            report()
                        } else {
                            // No answer: ask again later rather than leave the machine out until
                            // the person refreshes. It stays "resolving" meanwhile.
                            let attempt = (failedResolves[service] ?? 0) + 1
                            failedResolves[service] = attempt
                            let delay = retryDelay(attempt)
                            group.addTask {
                                try? await Task.sleep(for: delay)
                                guard !Task.isCancelled else { return }
                                input.yield(.resolved(service, await browser.resolve(service)))
                            }
                        }
                    }
                }
                return false
            }
        }
    }
}

// MARK: - Live

/// Browsing with `NWBrowser`; resolving with DNS-SD, which reports a service's host name and port
/// without connecting to it.
struct NetworkBonjourBrowser: BonjourBrowsing {
    static let accessServiceType = "_marionette._tcp"
    var resolveTimeout: Duration = .seconds(5)

    /// Registers a service that only this device can see, so nothing is sent. The system decides about
    /// that as it does about browsing, and confirms a registration that it allows.
    func access() async -> BonjourAccess {
        await BonjourOperation<BonjourAccess>.answer(onFailure: { BonjourMapping.access(for: $0) }) { reference, context in
            DNSServiceRegister(
                &reference, 0, UInt32(kDNSServiceInterfaceIndexLocalOnly), UUID().uuidString, Self.accessServiceType, "local.", nil,
                UInt16(9).bigEndian, 0, nil,
                { _, _, code, _, _, _, context in
                    guard let context else { return }
                    Unmanaged<BonjourOperation<BonjourAccess>>.fromOpaque(context).takeUnretainedValue()
                        .finish(BonjourMapping.access(for: code))
                },
                context
            )
        } ?? .unknown
    }

    func browse(type: String) -> AsyncStream<BonjourBrowseEvent> {
        AsyncStream { continuation in
            let browser = NWBrowser(for: .bonjour(type: type, domain: nil), using: NWParameters())
            browser.stateUpdateHandler = { state in
                guard let event = BonjourMapping.event(for: state) else { return }
                continuation.yield(event)
                continuation.finish()
            }
            browser.browseResultsChangedHandler = { results, _ in
                continuation.yield(.services(Set(results.compactMap { BonjourMapping.service(for: $0.endpoint) })))
            }
            continuation.onTermination = { _ in browser.cancel() }
            browser.start(queue: DispatchQueue(label: "llc.turing.Marionette.bonjour"))
        }
    }

    func resolve(_ service: BonjourService) async -> BonjourAddress? {
        await BonjourOperation<BonjourAddress>.answer(within: resolveTimeout) { reference, context in
            DNSServiceResolve(
                &reference, 0, 0, service.name, service.type, service.domain,
                { _, _, _, code, _, target, port, _, _, context in
                    guard let context else { return }
                    let operation = Unmanaged<BonjourOperation<BonjourAddress>>.fromOpaque(context).takeUnretainedValue()
                    guard code == kDNSServiceErr_NoError, let target else {
                        operation.finish(nil)
                        return
                    }
                    operation.finish(BonjourAddress(host: BonjourMapping.host(fromTarget: String(cString: target)), port: UInt16(bigEndian: port)))
                },
                context
            )
        }
    }
}

/// One DNS-SD operation, which its first answer ends.
// @unchecked Sendable: every property is only touched on `queue`, where DNS-SD also calls back.
private final class BonjourOperation<Answer: Sendable>: @unchecked Sendable {
    /// Starts the operation with a callback that hands its answer to ``finish(_:)`` of the object in `context`.
    typealias Start = @Sendable (_ reference: inout DNSServiceRef?, _ context: UnsafeMutableRawPointer) -> DNSServiceErrorType

    private let queue = DispatchQueue(label: "llc.turing.Marionette.bonjour.operation")
    private var reference: DNSServiceRef?
    private var continuation: CheckedContinuation<Answer?, Never>?
    private var isFinished = false

    /// The answer; `nil` if its time is up or the task is cancelled, and what `onFailure` makes of the
    /// error if the operation cannot start.
    static func answer(
        within timeout: Duration? = nil, onFailure: @escaping @Sendable (DNSServiceErrorType) -> Answer? = { _ in nil },
        _ start: @escaping Start
    ) async -> Answer? {
        let operation = BonjourOperation()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                operation.queue.async { operation.begin(start, timeout: timeout, onFailure: onFailure, continuation: continuation) }
            }
        } onCancel: {
            operation.queue.async { operation.finish(nil) }
        }
    }

    private func begin(
        _ start: Start, timeout: Duration?, onFailure: (DNSServiceErrorType) -> Answer?, continuation: CheckedContinuation<Answer?, Never>
    ) {
        guard !isFinished else {
            continuation.resume(returning: nil)
            return
        }
        self.continuation = continuation
        // Unretained: the caller keeps this object alive until the continuation resumes, and
        // `finish` ends the operation before that, after which DNS-SD calls back no more.
        var code = start(&reference, Unmanaged.passUnretained(self).toOpaque())
        if code == kDNSServiceErr_NoError { code = DNSServiceSetDispatchQueue(reference, queue) }
        guard code == kDNSServiceErr_NoError else {
            finish(onFailure(code))
            return
        }
        if let timeout {
            queue.asyncAfter(deadline: .now() + .milliseconds(Int(timeout.components.seconds * 1000))) { self.finish(nil) }
        }
    }

    func finish(_ answer: Answer?) {
        guard !isFinished else { return }
        isFinished = true
        if let reference {
            DNSServiceRefDeallocate(reference)
            self.reference = nil
        }
        continuation?.resume(returning: answer)
        continuation = nil
    }
}
