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
        /// Asked to look, with the first answers still on their way, or waiting for the person to answer
        /// the system's question about the local network.
        case searching
        /// The first answers have had their time. The list follows who comes and goes from now on.
        case searched
        /// The app is not allowed to use the local network.
        case denied
    }

    /// What a search that the person asked for has come to, for telling those who cannot see it.
    public enum SearchOutcome: Sendable, Hashable {
        /// So many computers are on the network, saved ones included.
        case found(Int)
        /// The app is not allowed to use the local network.
        case denied
    }

    /// A saved computer as the grid shows it.
    public struct Item: Identifiable, Sendable, Hashable {
        public var record: ComputerRecord
        /// Seen on the network by the search.
        public var isOnline: Bool
        /// A session with this computer is open.
        public var isActive: Bool

        public var id: UUID { record.id }
        public var configuration: ComputerConfiguration { record.configuration }
    }

    public private(set) var records: [ComputerRecord] = []
    public var discoveryState: DiscoveryState { search.state }
    /// Called with what a search that the person asked for has come to: once its first answers have had
    /// their time, and again when that no longer holds, as when the first computer of all turns up.
    /// Not for each one that comes or goes, and not for a search that started by itself.
    @ObservationIgnored public var onOutcome: ((SearchOutcome) -> Void)?
    /// The search starts when the app is launched, once it is in front. Kept between launches, and
    /// first applies to the next one.
    public var searchesAtLaunch: Bool {
        didSet { defaults?.set(searchesAtLaunch, forKey: Self.searchesAtLaunchKey) }
    }
    private static let searchesAtLaunchKey = "library.searchesAtLaunch"

    private let repository: ComputerRepository
    private let secrets: any SecretStore
    private let discovery: any DiscoveryProvider
    private let clock: any AppClock
    private let owner: OwnerAuthentication
    private let defaults: UserDefaults?
    private var search = LibrarySearch()
    @ObservationIgnored private var browsing: Task<Void, Never>?
    @ObservationIgnored private var waits: [LibrarySearch.Wait: Task<Void, Never>] = [:]
    /// The library's windows that are on screen.
    @ObservationIgnored private var windows: Set<UUID> = []
    /// A search waits for the system to let it look. Another one can be started meanwhile, should the
    /// system never answer.
    public var isWaitingForAccess: Bool { search.isWaitingForAccess }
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
        reload()
    }

    // MARK: Saved computers

    public var items: [Item] {
        let onlineHosts = Set(search.computers.map { $0.host.lowercased() })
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
        return search.computers.filter { !savedHosts.contains($0.host.lowercased()) }
    }

    /// Looks for machines from scratch, because the person asks for it, and goes on for as long as the
    /// library is on screen: the first search makes the system ask for Local Network access. What was
    /// found before stays until the first answers have had their time, so the cards do not blink.
    public func startDiscovery() {
        handle(.asked)
    }

    /// Looks again (pull to refresh), and returns once the first answers have had a moment to
    /// arrive, so the refresh indicator means something.
    public func refreshDiscovery() async {
        startDiscovery()
        for await isAwaited in Observations({ self.search.awaitsFirstAnswers }) where !isAwaited { return }
    }

    /// Each window with the library in it says whether it is on screen. While none is, the network is
    /// left alone: the app can be in front with a window that shows something else.
    public func window(_ id: UUID, isOnScreen: Bool) {
        if isOnScreen { windows.insert(id) } else { windows.remove(id) }
        handle(.shown(!windows.isEmpty))
    }

    /// Says whether a session covers the library. The network is left alone for as long as it does.
    public func sessionCoversLibrary(_ isCovered: Bool) {
        handle(.covered(isCovered))
    }

    /// The first time, the search of ``searchesAtLaunch`` starts. Later, one that was refused tries
    /// again: access can have been allowed in Settings.
    public func applicationDidBecomeActive() {
        handle(.becameActive(searchesAtLaunch: searchesAtLaunch))
    }

    /// The system's questions take the app out of front as well, some only for the moment in which they
    /// are answered (the one about notifications, iOS 27.3 simulator). A search goes on behind them.
    public func applicationWillResignActive() {
        handle(.resignedActive)
    }

    private func handle(_ event: LibrarySearch.Event) {
        for effect in search.handle(event) {
            switch effect {
            case .browse:
                browsing?.cancel()
                browsing = Task { [weak self, discovery] in
                    for await event in discovery.browse() {
                        guard let self, !Task.isCancelled else { return }
                        self.handle(.discovery(event))
                    }
                }
            case .stopBrowsing:
                browsing?.cancel()
                browsing = nil
            case .start(let wait):
                waits[wait]?.cancel()
                waits[wait] = Task { [weak self, clock] in
                    try? await clock.sleep(for: wait.duration)
                    guard let self, !Task.isCancelled else { return }
                    self.handle(.timeIsUp(wait))
                }
            case .cancel(let wait):
                waits.removeValue(forKey: wait)?.cancel()
            case .announce(let outcome):
                onOutcome?(outcome)
            }
        }
    }
}
