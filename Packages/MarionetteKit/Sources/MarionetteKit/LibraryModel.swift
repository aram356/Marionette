// Copyright © 2026 Turing Software, LLC
// SPDX-License-Identifier: Apache-2.0

public import Foundation
import Observation
import RemoteDesktopCore

/// The home screen's state: saved computers and what discovery has found.
@MainActor
@Observable
public final class LibraryModel {
    public enum DiscoveryState: Sendable, Hashable {
        /// Not asked to look (yet).
        case idle
        /// Looking, with the first answers still on their way.
        case searching
        /// The first answers have had their time. Later ones still show up for as long as the search
        /// runs; see ``LibraryModel/searchesContinuously``.
        case searched
        /// The app is not allowed to use the local network.
        case denied
    }

    /// A saved computer as the grid shows it.
    public struct Item: Identifiable, Sendable, Hashable {
        public var record: ComputerRecord
        /// Seen on the network by the current discovery pass.
        public var isOnline: Bool
        /// A session with this computer is open.
        public var isActive: Bool

        public var id: UUID { record.id }
        public var configuration: ComputerConfiguration { record.configuration }
    }

    public private(set) var records: [ComputerRecord] = []
    public private(set) var discoveryState: DiscoveryState = .idle
    /// A search is made when the app is launched, once it is in front. Kept between launches, and
    /// first applies to the next one. ``searchesContinuously`` includes it.
    public var searchesAtLaunch: Bool {
        didSet { defaults?.set(searchesAtLaunch, forKey: Self.searchesAtLaunchKey) }
    }
    private static let searchesAtLaunchKey = "library.searchesAtLaunch"
    /// A search runs for as long as the app does, from the moment this is turned on or the app is
    /// launched. Looking again interrupts it for a fresh start. Without it a search lasts 10 s. Kept
    /// between launches.
    public var searchesContinuously: Bool {
        didSet {
            guard searchesContinuously != oldValue else { return }
            defaults?.set(searchesContinuously, forKey: Self.searchesContinuouslyKey)
            if !searchesContinuously {
                // One whose first answers are still on their way gets the time of any other search.
                if discoveryState == .searching { limitSearch() } else { endSearch() }
            } else if discoveryTask == nil {
                startDiscovery()
            } else {
                searchLimitTask?.cancel()
                // The provider reports only changes, so nothing else would take away who has left.
                if discoveryState == .searched { found = result }
            }
        }
    }
    private static let searchesContinuouslyKey = "library.searchesContinuously"

    /// How long the first answers get. Machines that are awake answer well within it.
    private static let firstAnswersTime = Duration.seconds(1.5)
    /// How long a search that is not continuous lasts. ``BonjourDiscoveryProvider`` gives a machine
    /// 5 s to say where it is and asks again 2 s later; this leaves time for the second answer.
    private static let searchTime = Duration.seconds(10)

    /// What the library shows as on the network.
    private var found: [DiscoveredComputer] = []
    /// The latest report of the search that is running.
    @ObservationIgnored private var reported: [DiscoveredComputer] = []
    /// All that the search that is running has reported.
    @ObservationIgnored private var gathered: [DiscoveredComputer] = []
    /// What the library shows once the first answers have had their time. A continuous search shows
    /// who is there now, any other all that it has found: it may end just after browsing failed,
    /// which reports an empty network.
    private var result: [DiscoveredComputer] { searchesContinuously ? reported : gathered }

    private let repository: ComputerRepository
    private let secrets: any SecretStore
    private let discovery: any DiscoveryProvider
    private let clock: any AppClock
    private let owner: OwnerAuthentication
    private let defaults: UserDefaults?
    private var discoveryTask: Task<Void, Never>?
    /// Ends ``DiscoveryState/searching``.
    private var firstAnswersTask: Task<Void, Never>?
    /// Ends a search that is not continuous.
    private var searchLimitTask: Task<Void, Never>?
    /// The app has been in front since it was launched.
    @ObservationIgnored private var hasBeenInFront = false
    /// The app stopped being in front during a search.
    @ObservationIgnored private var wasInterrupted = false
    /// Identifiers of computers with an open session; supplied by the session store.
    public var activeComputerIDs: Set<UUID> = []

    /// `defaults` keeps the library's settings; without it they last as long as the model.
    public init(
        repository: ComputerRepository, secrets: any SecretStore, discovery: any DiscoveryProvider, clock: any AppClock,
        owner: OwnerAuthentication = .simulated, defaults: UserDefaults? = nil
    ) {
        self.repository = repository
        self.secrets = secrets
        self.discovery = discovery
        self.clock = clock
        self.owner = owner
        self.defaults = defaults
        searchesAtLaunch = defaults?.bool(forKey: Self.searchesAtLaunchKey) ?? false
        searchesContinuously = defaults?.bool(forKey: Self.searchesContinuouslyKey) ?? false
        reload()
    }

    // MARK: Saved computers

    public var items: [Item] {
        let onlineHosts = Set(found.map { $0.host.lowercased() })
        return records.map {
            Item(record: $0, isOnline: !onlineHosts.isDisjoint(with: Self.hosts(of: $0)), isActive: activeComputerIDs.contains($0.id))
        }
    }

    private static func hosts(of record: ComputerRecord) -> [String] {
        record.configuration.endpoints.map { $0.host.lowercased() }
    }

    public var isEmpty: Bool { records.isEmpty }

    public var now: Date { clock.now }

    public func reload() {
        records = repository.records()
    }

    public func delete(_ id: UUID) {
        if let configuration = repository.record(id: id)?.configuration {
            secrets.removeAllSecrets(for: configuration)
        }
        repository.delete(id: id)
        reload()
    }

    /// A copy with a new identity, placed after the original.
    public func duplicate(_ id: UUID) {
        guard var copy = repository.record(id: id)?.configuration else { return }
        copy.id = UUID()
        copy.secretAddress = nil
        copy.name = String(localized: "\(copy.displayName) Copy", bundle: #bundle)
        repository.save(copy, now: clock.now)
        reload()
    }

    public func editor(for id: UUID) -> ComputerEditorModel? {
        guard let record = repository.record(id: id) else { return nil }
        return makeEditor(record.configuration, isNew: false)
    }

    public func editorForNewComputer() -> ComputerEditorModel {
        makeEditor(ComputerConfiguration(), isNew: true)
    }

    /// An editor pre-filled from a machine found on the network.
    public func editor(for discovered: DiscoveredComputer) -> ComputerEditorModel {
        makeEditor(Self.configuration(for: discovered), isNew: true)
    }

    /// Saves a discovered machine as it is and returns its configuration, for "connect now".
    @discardableResult
    public func save(_ discovered: DiscoveredComputer) -> ComputerConfiguration {
        let configuration = Self.configuration(for: discovered)
        repository.save(configuration, now: clock.now)
        reload()
        return configuration
    }

    /// A configuration for connecting to a found machine without saving it first. The sign-in sheet
    /// offers to save it; until then it stays out of the library.
    public func unsavedConfiguration(for discovered: DiscoveredComputer) -> ComputerConfiguration {
        Self.configuration(for: discovered)
    }

    private static func configuration(for discovered: DiscoveredComputer) -> ComputerConfiguration {
        ComputerConfiguration(
            name: discovered.name,
            host: discovered.host,
            port: discovered.port == 5900 ? nil : discovered.port,
            backendID: discovered.backendID
        )
    }

    private func makeEditor(_ configuration: ComputerConfiguration, isNew: Bool) -> ComputerEditorModel {
        ComputerEditorModel(configuration: configuration, isNew: isNew, repository: repository, secrets: secrets, clock: clock, owner: owner) { [weak self] in
            self?.reload()
        }
    }

    // MARK: Discovery

    /// Machines on the network that are not saved yet.
    public var discovered: [DiscoveredComputer] {
        let savedHosts = Set(records.flatMap(Self.hosts))
        return found.filter { !savedHosts.contains($0.host.lowercased()) }
    }

    /// Looks for machines from scratch. Only something the person does, or has turned on, may call
    /// this: the first search makes the system ask for Local Network access. What an earlier search
    /// found stays until the first answers have had their time, so the cards do not blink.
    public func startDiscovery() {
        cancelDiscovery()
        discoveryState = .searching
        discoveryTask = Task { [weak self, discovery, clock] in
            while !Task.isCancelled {
                for await event in discovery.browse() {
                    guard let self, !Task.isCancelled else { return }
                    switch event {
                    case .results(let computers):
                        self.show(computers)
                    case .permissionDenied:
                        self.stopDiscovery()
                        self.discoveryState = .denied
                        return
                    }
                }
                // Browsing stopped by itself (the network went away, or the system dropped it while
                // the app was in the background). Look again in a moment.
                try? await clock.sleep(for: .seconds(2))
                guard self != nil else { return }
            }
        }
        firstAnswersTask = Task { [weak self, clock] in
            try? await clock.sleep(for: Self.firstAnswersTime)
            guard let self, !Task.isCancelled else { return }
            self.discoveryState = .searched
            self.found = self.result
        }
        if !searchesContinuously { limitSearch() }
    }

    private func limitSearch() {
        searchLimitTask = Task { [weak self, clock] in
            try? await clock.sleep(for: Self.searchTime)
            guard let self, !Task.isCancelled else { return }
            self.endSearch()
        }
    }

    /// Leaves the network alone and keeps what was found.
    private func endSearch() {
        discoveryTask?.cancel()
        discoveryTask = nil
    }

    /// Tells the library whether the app is in front. The first time it is, the search of
    /// ``searchesAtLaunch`` or ``searchesContinuously`` starts. A search cut short by leaving the app
    /// starts over on return. The system's Local Network question, which can stay up for longer than
    /// a search lasts, takes the app out of front as well.
    public func appIsInFront(_ isInFront: Bool) {
        guard isInFront else {
            if discoveryState == .searching || (discoveryTask != nil && !searchesContinuously) { wasInterrupted = true }
            return
        }
        let isDue = wasInterrupted || (!hasBeenInFront && (searchesAtLaunch || searchesContinuously))
        hasBeenInFront = true
        wasInterrupted = false
        if isDue, discoveryState != .denied { startDiscovery() }
    }

    /// Looks again (pull to refresh), and returns once the first answers have had a moment to
    /// arrive, so the refresh indicator means something.
    public func refreshDiscovery() async {
        startDiscovery()
        await firstAnswersTask?.value
    }

    public func stopDiscovery() {
        cancelDiscovery()
        found = []
        discoveryState = .idle
    }

    private func cancelDiscovery() {
        discoveryTask?.cancel()
        discoveryTask = nil
        firstAnswersTask?.cancel()
        firstAnswersTask = nil
        searchLimitTask?.cancel()
        searchLimitTask = nil
        reported = []
        gathered = []
    }

    private func show(_ computers: [DiscoveredComputer]) {
        reported = computers
        gathered = Self.merging(computers, into: gathered)
        found = discoveryState == .searched ? result : Self.merging(computers, into: found)
    }

    /// Both lists as one, in the order of ``DiscoveredComputer/isListed(_:before:)``. A computer that
    /// is in both is taken from `new`, since it may have been renamed.
    private static func merging(_ new: [DiscoveredComputer], into old: [DiscoveredComputer]) -> [DiscoveredComputer] {
        let ids = Set(new.map(\.id))
        return (old.filter { !ids.contains($0.id) } + new).sorted(by: DiscoveredComputer.isListed(_:before:))
    }
}
