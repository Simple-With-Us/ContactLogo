#if canImport(Combine)
import Combine
import Foundation

/// A user-facing failure from an apply or undo operation. Kept small and
/// enum-shaped so shells can switch over it for copy without string-matching.
public enum ReviewSessionError: Error, Equatable, Sendable {
    /// One or more contacts failed to write; the batch that *did* succeed
    /// (if any) is still recorded and undoable via `lastBatchID`.
    case applyFailed(succeeded: Int, failed: Int, underlying: String)
    /// Nothing was selected, or every selected row had no usable image.
    case nothingToApply
    /// `undoLast()` was called but the batch could not be restored.
    /// `lastBatchID` is left set so the shell can offer Retry.
    case undoFailed(batchID: String, underlying: String)
    /// `undoLast()` was called with no recorded batch.
    case noBatchToUndo
    /// The scan threw before matching finished (Contacts read failed, etc.).
    /// Previously swallowed: the shell fell back to `.idle` with no message.
    case scanFailed(underlying: String)
    /// Matching was cancelled part-way (background expiration, user cancel).
    /// The rows that finished are published instead of being thrown away.
    case scanIncomplete(matched: Int, total: Int)
}

/// Shared scan → match → review → apply session for macOS and iOS.
/// High-confidence rows start selected; guessed domains never do.
@MainActor
public final class ReviewSession: ObservableObject {
    /// Parallel logo fetches during `scanAndMatch`.  iOS recommends ≤6 on
    /// cellular; higher values trip the per-process `NSURLSession` ceiling
    /// (board CL-145 / CL-160, audit N8).
    public nonisolated static let networkMatchConcurrencyLimit = 6
    /// Minimum gap between `.matching(done:total:)` publishes (CONTACTLOGO-V).
    /// Each publish re-renders the SwiftUI tree on the main actor; when
    /// sources fail fast, results arrive far faster than the screen refreshes.
    nonisolated static let matchingProgressInterval: TimeInterval = 0.1

    public enum Stage: Equatable { case idle, scanning, matching(done: Int, total: Int), review, applying }
    public enum Bucket { case auto, review, notFound }

    @Published public var stage: Stage = .idle
    @Published public var bucket: Bucket = .auto
    @Published public var results: [MatchResult] = [] {
        // CONTACTLOGO-V — the buckets used to be computed properties, so
        // every SwiftUI body that read them re-filtered the whole result set
        // (3-4 full passes per redraw, on the main actor).  Rebuild them once
        // per mutation instead.
        didSet { rebuildBuckets() }
    }
    @Published public var selected: Set<String> = []
    @Published public var chosenIndex: [String: Int] = [:]
    @Published public var names: [String: String] = [:]
    /// The most recent undoable batch. Derived from `undoHistory`; the kit
    /// keeps it in sync, shells only read it.
    @Published public var lastBatchID: String?
    /// Non-nil exactly when the most recent apply or undo ended in failure.
    /// Cleared at the start of the next apply, undo or scan.
    @Published public private(set) var lastError: ReviewSessionError?
    /// Every batch still on disk, newest first — undo survives relaunch.
    @Published public private(set) var undoHistory: [UndoLog.BatchSummary] = []
    /// Scan breakdown metrics across the address book
    @Published public internal(set) var totalScannedCount: Int = 0
    @Published public internal(set) var protectedPersonCount: Int = 0
    @Published public internal(set) var businessTargetsCount: Int = 0
    @Published public internal(set) var affiliatedTargetsCount: Int = 0
    /// True when the most recent scan ran under Apple `.limited` contacts
    /// authorization — only the contacts the user picked are visible.  A
    /// tiny scan with `.limited == true` is the canonical "why am I only
    /// seeing 25 contacts" symptom.  Shells surface this as a banner.
    @Published public internal(set) var limitedAccessGranted: Bool = false
    /// 2026-09-21 follow-up audit — finer-grained authorization view so the
    /// iOS UI can render a blocking banner on pre-iOS-18 too.  Promoted
    /// from `limitedAccessGranted` (Bool, iOS-18-only signal) to
    /// `LimitedAccessState` (definite | fullAccessSmallDatabase | heuristic
    /// | denied | restricted).
    @Published public internal(set) var limitedAccessState: LimitedAccessState = .open
    /// 2026-09-27 — how many contacts the app could actually see in the
    /// device Contacts database during the last scan.
    ///
    /// `totalScannedCount` is the subset that became identities; this is
    /// the raw size of what the Contacts framework handed back.  When the
    /// two agree, the address book really is that small and the problem is
    /// upstream of the app (Contacts Sync off for the account holding the
    /// business contacts).  When `limitedAccessState` is `.definite` and
    /// this is small, it is a limited-access grant.
    @Published public internal(set) var visibleContactCount: Int = 0
    /// False when the enumeration bound fired, so `visibleContactCount` is a
    /// lower bound rather than the true total.
    @Published public internal(set) var visibleContactCountIsExact: Bool = true
    /// 2026-09-21 — sample of dropped contacts (people with no business
    /// signals) so a Settings → Diagnostic screen can explain "your other
    /// 14,975 contacts are personal entries with no business signals —
    /// see a sample below".  Refreshed on every `scanAndMatch`.
    @Published public internal(set) var sampleDroppedContacts: [SampleDroppedContact] = []
    /// Counts-only report from the latest `scanAndMatch`.  Nil until one runs.
    public internal(set) var lastScanReport: ScanRunReport?
    /// Shells set this to forward `lastScanReport` off-device.  The kit does
    /// not import Sentry.  The report has counts and an authorization label
    /// only.
    public var recordScanTelemetry: ((ScanRunReport) -> Void)?
    /// 2026-09-21 — when the engine filter rejects a contact BEFORE scoring,
    /// the reason is captured here so the Diagnostic screen can group them.
    /// Defined at top level (ReviewQueueStore.swift) so it can be persisted.
    public typealias SampleDroppedContact = DroppedContactSample

    public private(set) var autoAccepted: [MatchResult] = []
    public private(set) var needsReview: [MatchResult] = []
    public private(set) var notFound: [MatchResult] = []
    /// Rows whose search was cut short by a failing source. ENGINE-CONTRACT
    /// R11.6: these are not "no logo exists", they are "we do not know yet",
    /// and a shell should mark them retryable rather than final. They stay in
    /// `notFound` as well so no row can disappear from every bucket.
    public private(set) var needsRetry: [MatchResult] = []

    /// Single pass over `results` that refreshes every bucket.  Called from
    /// `results.didSet`, so readers never pay for filtering.
    private func rebuildBuckets() {
        var auto: [MatchResult] = []
        var review: [MatchResult] = []
        var missing: [MatchResult] = []
        var retry: [MatchResult] = []
        for result in results {
            switch result.confidence {
            case .high: auto.append(result)
            case .medium, .low: review.append(result)
            case .skip: missing.append(result)
            }
            if result.isRetryable { retry.append(result) }
        }
        autoAccepted = auto
        needsReview = review
        notFound = missing
        needsRetry = retry
    }
    /// Sources that failed at least once during the last scan.
    public var sourceFailures: [SourceFailure] {
        var seen: [SourceFailure] = []
        for result in results {
            for failure in result.sourceErrors where !seen.contains(failure) { seen.append(failure) }
        }
        return seen
    }
    /// Contact IDs currently being rematched from a Retry tap. Shells bind a
    /// per-row spinner to this; the stage stays `.review` so the queue does
    /// not collapse into the full-scan ProgressView.
    @Published public private(set) var retryingIDs: Set<String> = []

    private let settings: SettingsStore?
    private let queueStore: ReviewQueueStore
    private var cancelRequested = false
    /// Identities from the last scan, keyed by contact ID, so Retry and
    /// review detail sheets can inspect full contact info without re-enumerating.
    @Published public internal(set) var identitiesByID: [String: ContactIdentity] = [:]

    public func identity(for contactID: String) -> ContactIdentity? {
        identitiesByID[contactID]
    }
    /// Tests inject a pipeline so Retry can run without the network.
    var pipelineForTesting: MatchPipeline?
    /// Tests inject a contacts provider.
    var contactsProviderForTesting: ContactsProvider?
    /// Token captured when contacts were enumerated for the current results.
    /// Replaced after apply/undo, which themselves mutate the contact store.
    var scanChangeToken: Data?
    var scanDate: Date?

    /// 2026-09-27 — when the queue currently on screen was actually scanned.
    ///
    /// A run that dies before `persistReviewQueue` leaves the previous file
    /// in place, and `loadFresh` only discards it when the Contacts change
    /// token moved.  When the address book has not changed, that token still
    /// matches, so an old queue is restored and looks exactly like a fresh
    /// scan.  That is how a stuck count survives relaunches without anyone
    /// noticing it is days old, so the shell shows this stamp.
    public var lastScanDate: Date? { scanDate }

    /// `settings` is injected by the shell; when it carries Brandfetch
    /// credentials the scan uses them, otherwise the process environment is
    /// used exactly as before (CLI and CI behaviour unchanged).
    /// `queueStore` defaults to Application Support; tests inject a temp dir.
    public init(settings: SettingsStore? = nil, queueStore: ReviewQueueStore? = nil) {
        self.settings = settings
        self.queueStore = queueStore ?? ReviewQueueStore()
        undoHistory = (try? UndoLog().listBatchSummaries()) ?? []
        lastBatchID = undoHistory.first?.id
        restorePersistedQueue()
    }

    /// Reloads a non-empty queue whose contact-store change token still
    /// matches.  A stale or empty file is discarded so a notification can
    /// never open a queue built against contacts that have since changed.
    private func restorePersistedQueue() {
        guard let snapshot = try? queueStore.loadFresh() else { return }
        results = snapshot.results
        if let token = settings?.logoDevToken, !token.isEmpty {
            results = results.map { result in
                var res = result
                res.candidates = res.candidates.map { candidate in
                    var c = candidate
                    if c.source == .logodev, var components = URLComponents(url: c.imageURL, resolvingAgainstBaseURL: false) {
                        var items = components.queryItems ?? []
                        if !items.contains(where: { $0.name == "token" }) {
                            items.append(URLQueryItem(name: "token", value: token))
                            components.queryItems = items
                            if let withToken = components.url {
                                c.imageURL = withToken
                            }
                        }
                    }
                    return c
                }
                return res
            }
        }
        selected = Set(snapshot.selected)
        chosenIndex = snapshot.chosenIndex
        names = snapshot.names
        scanDate = snapshot.scannedAt
        scanChangeToken = snapshot.contactStoreChangeToken
        // Explicit: this runs from `init`, so do not rely on `results.didSet`.
        rebuildBuckets()
        totalScannedCount = snapshot.totalScannedCount ?? 0
        protectedPersonCount = snapshot.protectedPersonCount ?? 0
        businessTargetsCount = snapshot.businessTargetsCount ?? 0
        affiliatedTargetsCount = snapshot.affiliatedTargetsCount ?? 0
        sampleDroppedContacts = snapshot.sampleDroppedContacts ?? []
        // 2026-09-20 audit — the snapshot's authorization state is
        // stale the moment the user changes Contacts access in
        // Settings.  Restore the snapshot, then refresh from the live
        // ContactsProvider so the banner tracks current state.
        limitedAccessGranted = snapshot.limitedAccessGranted ?? false
        // 2026-09-21 follow-up — limitedAccessState is a richer signal than
        // the persisted Bool, so derive the closest equivalent from the
        // snapshot and let the live diagnosis below converge to the true
        // state.  Without this restore, the diagnostic screen shows the
        // default `.open` until the next scan — confusing the user who
        // came to the diagnostic to verify the small subset.
        limitedAccessState = limitedAccessGranted ? .definite : .open
        Task { [weak self] in
            guard let self else { return }
            let provider = self.contactsProviderForTesting ?? CNContactsProvider()
            // Use the granular state, not just the bool.
            let state = await provider.limitedAccessDiagnosis()
            // 2026-09-27 — refresh the raw database size too, but never
            // clobber a known-good value with 0: at cold launch the
            // Contacts authorization prompt may still be outstanding, and
            // enumeration would return nothing.
            // CL-205 — ONE enumeration for both numbers.  This used to call
            // `visibleContactCount()` and then `visibleContactCountIsExact()`,
            // each of which is its own full pass over the address book, and
            // `limitedAccessDiagnosis()` above can run another.  All of them
            // executed inline on this MainActor, which is the launch hang.
            // Diagnosis and this snapshot share one provider, which caches
            // the pass, so the book is walked once.  Publishing stays on
            // the main actor below.
            let snap = await provider.visibleContactCountSnapshot()
            let visible = snap.count
            let visibleExact = snap.isExact
            await MainActor.run {
                self.limitedAccessState = state
                switch state {
                case .definite, .heuristic: self.limitedAccessGranted = true
                // Full access with a small database is NOT a limited grant —
                // saying so here is what sent the owner to a Settings toggle
                // that could not change the number.
                case .fullAccessSmallDatabase, .open, .denied, .restricted: self.limitedAccessGranted = false
                }
                if visible > 0 {
                    self.visibleContactCount = visible
                    self.visibleContactCountIsExact = visibleExact
                }
            }
        }
        stage = .review
    }

    /// Writes the current results to Application Support.  Returns false if
    /// the write failed — callers that advertise the queue (the background
    /// runner) must not notify in that case.  An empty result set clears the
    /// file so a later launch does not revive the previous scan.
    @discardableResult
    public func persistReviewQueue() -> Bool {
        do {
            if results.isEmpty {
                try queueStore.clear()
                return true
            }
            let snapshot = PersistedReviewQueue(
                scannedAt: scanDate ?? Date(),
                contactStoreChangeToken: scanChangeToken ?? queueStore.currentChangeToken(),
                results: results,
                selected: selected.sorted(),
                chosenIndex: chosenIndex,
                names: names,
                totalScannedCount: totalScannedCount,
                protectedPersonCount: protectedPersonCount,
                businessTargetsCount: businessTargetsCount,
                affiliatedTargetsCount: affiliatedTargetsCount,
                limitedAccessGranted: limitedAccessGranted,
                sampleDroppedContacts: sampleDroppedContacts
            )
            try queueStore.save(snapshot)
            return true
        } catch {
            return false
        }
    }

    public func displayName(for id: String) -> String { names[id] ?? id }

    public func setSelected(_ id: String, _ on: Bool) {
        if on { selected.insert(id) } else { selected.remove(id) }
    }

    public func selectHigh(_ on: Bool) {
        let ids = autoAccepted.map(\.contactID)
        if on { selected.formUnion(ids) } else { selected.subtract(ids) }
    }

    public func chosenCandidate(for result: MatchResult) -> LogoCandidate? {
        let idx = chosenIndex[result.contactID] ?? 0
        guard result.candidates.indices.contains(idx) else { return result.candidates.first }
        return result.candidates[idx]
    }

    public func cycleCandidate(_ id: String) {
        guard let result = results.first(where: { $0.contactID == id }) else { return }
        let count = result.candidates.count
        guard count > 1 else { return }
        chosenIndex[id] = ((chosenIndex[id] ?? 0) + 1) % count
        selected.insert(id)
    }

    public func setChosenIndex(_ id: String, _ index: Int) {
        chosenIndex[id] = index
        selected.insert(id)
    }

    // MARK: - Manual override (VISION unsure-queue promise)

    /// Injects a user-supplied image as the new top choice for `id` and selects
    /// it. The bytes are squared and padded here, so callers hand over whatever
    /// the picker gave them.
    public func setManualCandidate(for id: String, imageData: Data) throws {
        let prepared = try ImagePreparer.squarePNG(from: imageData)
        guard let url = ImagePreparer.dataURL(png: prepared.data) else {
            throw ImagePreparer.Error.renderFailed
        }
        guard let index = results.firstIndex(where: { $0.contactID == id }) else { return }
        let candidate = LogoCandidate(source: .manual, imageURL: url,
                                      pixelWidth: prepared.width, pixelHeight: prepared.height,
                                      assetType: "icon", altText: displayName(for: id), hasAlpha: true)
        results[index].candidates.insert(candidate, at: 0)
        chosenIndex[id] = 0
        selected.insert(id)
    }

    /// Same, for a URL the shell already resolved (a pasted link, a search hit).
    public func setManualCandidate(for id: String, imageURL: URL) async throws {
        let raw = try await Self.fetchImage(imageURL)
        try setManualCandidate(for: id, imageData: raw)
    }

    // MARK: - Pipeline

    public static func makePipeline() -> MatchPipeline {
        DefaultSources.makePipeline()
    }

    private func configuredPipeline() -> MatchPipeline {
        if let pipelineForTesting { return pipelineForTesting }
        guard let settings else { return Self.makePipeline() }
        let clientID = settings.resolvedBrandfetchClientID
        let apiKey = settings.resolvedBrandfetchAPIKey
        let logoToken = settings.resolvedLogoDevToken
        guard clientID != nil || apiKey != nil || logoToken != nil else { return Self.makePipeline() }
        return DefaultSources.makePipeline(
            brandfetchClientID: clientID ?? DefaultSources.env("CONTACTLOGO_BRANDFETCH_CLIENT_ID"),
            brandfetchAPIKey: apiKey ?? DefaultSources.env("CONTACTLOGO_BRANDFETCH_API_KEY"),
            logoDevToken: logoToken ?? DefaultSources.env("CONTACTLOGO_LOGODEV_TOKEN") ?? DefaultSources.env("LOGODEV_TOKEN")
        )
    }

    /// Re-runs matching for one contact. Shells offer this on retryable
    /// Not-found rows (R11.6). Stage stays `.review`; a miss stays in
    /// `notFound`, a hit moves itself into Ready or Review via confidence.
    public func retryMatch(for id: String) async {
        guard !retryingIDs.contains(id) else { return }
        guard let identity = await resolvedIdentity(for: id) else { return }
        retryingIDs.insert(id)
        defer { retryingIDs.remove(id) }
        let pipeline = configuredPipeline()
        let updated: MatchResult
        if pipeline.classify(identity) == .businessCard {
            updated = await pipeline.match(identity)
        } else if let aff = await pipeline.matchAffiliated(identity) {
            updated = aff
        } else {
            updated = await pipeline.match(identity)
        }
        guard let index = results.firstIndex(where: { $0.contactID == id }) else { return }
        results[index] = updated
        chosenIndex[id] = 0
        if updated.confidence == .high && !updated.flags.contains("affiliated") {
            selected.insert(id)
        } else {
            selected.remove(id)
        }
    }

    func rememberIdentity(_ identity: ContactIdentity) {
        identitiesByID[identity.id] = identity
    }

    private func resolvedIdentity(for id: String) async -> ContactIdentity? {
        if let cached = identitiesByID[id] { return cached }
        // Tests inject a pipeline and seed identities; never open Contacts.
        if pipelineForTesting != nil { return nil }
        #if canImport(Contacts)
        if let fetched = await CNContactsProvider().fetchCandidate(id: id) {
            identitiesByID[id] = fetched
            return fetched
        }
        #endif
        return nil
    }

    /// Installs a finished (or partially finished) match pass as the review
    /// queue.  Shared by the complete and the cancelled-with-progress paths.
    private func publish(_ out: [MatchResult]) {
        results = out
        chosenIndex = [:]
        // ONLY high-confidence pure business cards start selected.
        // Affiliated contacts are NEVER auto-selected; users explicitly opt-in to update them.
        selected = Set(out.filter { $0.confidence == .high && !$0.flags.contains("affiliated") }.map(\.contactID))
        affiliatedTargetsCount = out.filter { $0.flags.contains("affiliated") }.count
        businessTargetsCount = out.filter { !$0.flags.contains("affiliated") }.count
        stage = .review
    }

    /// Cooperative cancellation for background runs — checked between
    /// contacts, so a cancelled scan stops promptly.  Rows that already
    /// finished are published with `lastError = .scanIncomplete`.
    public func requestCancel() { cancelRequested = true }

    func publishScan(_ report: ScanRunReport) {
        lastScanReport = report
        recordScanTelemetry?(report)
    }

    /// Output of the per-contact classification pass in `scanAndMatch`.
    struct ContactClassification: Sendable {
        var businessTargets: [ContactIdentity] = []
        var affiliatedTargets: [ContactIdentity] = []
        var protectedCount = 0
        // 2026-09-21 — sample 20 dropped contacts with their drop reason
        // so the user can see in Diagnostic view what the engine
        // decided and why.
        var droppedSamples: [DroppedContactSample] = []
    }

    /// Runs `classifyContacts` on the cooperative pool, not on the caller's
    /// executor (CONTACTLOGO-W).  An `async` call alone is not a thread hop;
    /// the detached task is.  Cancelling the caller cancels the detached task.
    nonisolated static func classifyOffMain(
        _ contacts: [ContactIdentity],
        pipeline: MatchPipeline,
        skipPhotos: Bool
    ) async -> ContactClassification {
        let task = Task.detached(priority: .userInitiated) {
            ReviewSession.classifyContacts(contacts, pipeline: pipeline, skipPhotos: skipPhotos)
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Splits contacts into business / affiliated targets.  Synchronous and
    /// regex-heavy — never call it on the main actor; use `classifyOffMain`.
    nonisolated static func classifyContacts(
        _ contacts: [ContactIdentity],
        pipeline: MatchPipeline,
        skipPhotos: Bool
    ) -> ContactClassification {
        var businessTargets: [ContactIdentity] = []
        var affiliatedTargets: [ContactIdentity] = []
        var protectedCount = 0
        var droppedSamples: [SampleDroppedContact] = []

        for (index, c) in contacts.enumerated() {
            // Cooperative cancellation: the hop forwards the caller's
            // cancellation to this detached task, so stop walking early.
            if index % 256 == 0 && Task.isCancelled { break }
            let klass = pipeline.classify(c)
            if klass == .businessCard {
                if !(skipPhotos && c.hasImage) {
                    businessTargets.append(c)
                } else if droppedSamples.count < 20 {
                    droppedSamples.append(SampleDroppedContact(
                        contactID: c.id,
                        displayName: c.displayName,
                        reason: "Business card with existing photo (Skip Photos)",
                        givenName: c.givenName,
                        familyName: c.familyName,
                        organization: c.organization
                    ))
                }
            } else if klass == .person {
                if c.hasImage {
                    // People with existing headshots are NEVER logo targets,
                    // regardless of skipPhotos setting.
                    protectedCount += 1
                    if droppedSamples.count < 20 {
                        droppedSamples.append(SampleDroppedContact(
                            contactID: c.id,
                            displayName: c.displayName,
                            reason: "Person with existing photo",
                            givenName: c.givenName,
                            familyName: c.familyName,
                            organization: c.organization
                        ))
                    }
                } else if pipeline.affiliation(for: c) != nil {
                    affiliatedTargets.append(c)
                } else {
                    protectedCount += 1
                    if droppedSamples.count < 20 {
                        droppedSamples.append(SampleDroppedContact(
                            contactID: c.id,
                            displayName: c.displayName,
                            reason: (c.organization ?? "").trimmingCharacters(in: .whitespaces).isEmpty
                                ? "Person with no org / work email / brand-tail"
                                : "Person whose org is a role or generic word (not a business name)",
                            givenName: c.givenName,
                            familyName: c.familyName,
                            organization: c.organization
                        ))
                    }
                }
            } else if klass == .nonBrand {
                // PR #102 review — generic non-brand names ("Hospital",
                // "Gift Card", printers) are dropped too; sample them so
                // the Diagnostic screen can explain that category.
                if droppedSamples.count < 20 {
                    droppedSamples.append(SampleDroppedContact(
                        contactID: c.id,
                        displayName: c.displayName,
                        reason: "Generic non-brand name (e.g. Hospital, Gift Card, printer)",
                        givenName: c.givenName,
                        familyName: c.familyName,
                        organization: c.organization
                    ))
                }
            }
        }
        return ContactClassification(
            businessTargets: businessTargets,
            affiliatedTargets: affiliatedTargets,
            protectedCount: protectedCount,
            droppedSamples: droppedSamples
        )
    }

    /// Returns true when matching ran to completion, false otherwise.  A
    /// cancelled run that finished some rows publishes them as the queue and
    /// sets `lastError = .scanIncomplete`; a thrown scan sets `.scanFailed`.
    @discardableResult
    public func scanAndMatch() async -> Bool {
        lastError = nil
        cancelRequested = false
        // Drop the previous run before this one can fail.  The catch below
        // only publishes when this run has not already recorded a report, so
        // a stale success would hide a later fetch error.
        lastScanReport = nil
        #if canImport(Contacts)
        let started = Date()
        var authorizationLabel = "unknown"
        stage = .scanning
        // Stamp the store as it is *before* matching.  A token captured after
        // a long run could hide mutations that happened while we were away.
        scanDate = Date()
        let provider = contactsProviderForTesting ?? CNContactsProvider()
        do {
            guard try await provider.requestAccess() else {
                publishScan(ScanRunReport(
                    fetched: 0,
                    classified: 0,
                    dropped: 0,
                    authorization: "access_denied",
                    elapsedSeconds: Date().timeIntervalSince(started)
                ))
                stage = .idle
                return false
            }
            // Read the token only once access is resolved: on an undecided
            // grant `currentHistoryToken` blocks this MainActor on its own
            // implicit authorization request (CONTACTLOGO-Q app hang).
            // Still captured before matching, per the comment above.
            scanChangeToken = await queueStore.currentChangeTokenOffMain()
            // 2026-09-21 follow-up — finer-grained authorization view so
            // the iOS UI can render a blocking banner on pre-iOS-18 too.
            // The simpler `limitedAccessGranted` Bool is kept for callers
            // that only want the boolean (it equals `state == .definite`
            // OR `state == .heuristic(_)`).
            let diag = await provider.limitedAccessDiagnosis()
            limitedAccessState = diag
            authorizationLabel = diag.telemetryLabel
            switch diag {
            case .definite, .heuristic: limitedAccessGranted = true
            // Access is full here; a small database means the contacts are
            // not on the device, which the All Contacts fix cannot change.
            case .fullAccessSmallDatabase, .open, .denied, .restricted: limitedAccessGranted = false
            }
            // 2026-09-27 — the raw size of the device Contacts database.
            // Enumerating identifiers is cheap and this is the number that
            // tells "access is limited" apart from "the contacts are not on
            // this device", which have different fixes.
            // CL-205 — one pass for both numbers.  Diagnosis above already
            // filled this provider's cache when it needed the count.
            let snap = await provider.visibleContactCountSnapshot()
            visibleContactCount = snap.count
            visibleContactCountIsExact = snap.isExact
            let contacts = try await provider.fetchCandidates()
            totalScannedCount = contacts.count
            names = Dictionary(contacts.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first })
            let pipeline = configuredPipeline()
            // Default off: a business card with a photo stays in the queue as
            // `replace-existing` (MATCHING-ENGINE section 1, CONTACTLOGO.md:53).
            let skipPhotos = settings?.skipContactsWithExistingPhoto ?? false

            // CONTACTLOGO-W — classification runs NameNormalizer's regex
            // passes several times per contact.  `ReviewSession` is
            // @MainActor, so running this loop inline blocked the main thread
            // for seconds on a large address book (fatal app hang).  Hop to
            // the cooperative pool, as CL-205 did for the enumeration.
            let classification = await Self.classifyOffMain(
                contacts,
                pipeline: pipeline,
                skipPhotos: skipPhotos
            )
            let businessTargets = classification.businessTargets
            let affiliatedTargets = classification.affiliatedTargets
            let protectedCount = classification.protectedCount
            sampleDroppedContacts = classification.droppedSamples

            protectedPersonCount = protectedCount
            businessTargetsCount = businessTargets.count
            affiliatedTargetsCount = affiliatedTargets.count
            let classified = businessTargets.count + affiliatedTargets.count
            publishScan(ScanRunReport(
                fetched: contacts.count,
                classified: classified,
                dropped: contacts.count - classified,
                authorization: authorizationLabel,
                elapsedSeconds: Date().timeIntervalSince(started)
            ))

            enum ScanTarget {
                case business(ContactIdentity)
                case affiliated(ContactIdentity)

                var contact: ContactIdentity {
                    switch self {
                    case .business(let c), .affiliated(let c):
                        return c
                    }
                }
            }

            var seenTargetIDs = Set<String>()
            var deduplicatedTargets: [ScanTarget] = []
            for target in (businessTargets.map { ScanTarget.business($0) } + affiliatedTargets.map { ScanTarget.affiliated($0) }) {
                if seenTargetIDs.insert(target.contact.id).inserted {
                    deduplicatedTargets.append(target)
                }
            }
            let allTargets = deduplicatedTargets
            identitiesByID = Dictionary(allTargets.map { ($0.contact.id, $0.contact) }, uniquingKeysWith: { first, _ in first })
            retryingIDs = []
            stage = .matching(done: 0, total: allTargets.count)
            if cancelRequested || Task.isCancelled {
                stage = .idle
                return false
            }

            let maxConcurrency = Self.networkMatchConcurrencyLimit
            var indexedResults: [MatchResult?] = Array(repeating: nil, count: allTargets.count)
            var doneCount = 0
            var lastProgressPublish = Date.distantPast

            let completedAll = await withTaskGroup(of: (Int, MatchResult?)?.self) { group in
                var submitted = 0

                // Prime the group with up to maxConcurrency parallel tasks
                for _ in 0..<min(maxConcurrency, allTargets.count) {
                    if self.cancelRequested || Task.isCancelled {
                        group.cancelAll()
                        return false
                    }
                    let idx = submitted
                    let target = allTargets[idx]
                    submitted += 1
                    group.addTask {
                        if Task.isCancelled { return nil }
                        let res: MatchResult?
                        switch target {
                        case .business(let c):
                            res = await pipeline.match(c)
                        case .affiliated(let c):
                            res = await pipeline.matchAffiliated(c)
                        }
                        if Task.isCancelled { return nil }
                        return (idx, res)
                    }
                }

                // As worker tasks finish, collect results and submit next targets
                while let result = await group.next() {
                    if self.cancelRequested || Task.isCancelled {
                        group.cancelAll()
                        return false
                    }

                    guard let (idx, matchResult) = result else {
                        group.cancelAll()
                        return false
                    }

                    indexedResults[idx] = matchResult
                    doneCount += 1
                    // CONTACTLOGO-V — throttle progress publishes; the final
                    // count is always published so the UI ends on total/total.
                    let now = Date()
                    if doneCount == allTargets.count
                        || now.timeIntervalSince(lastProgressPublish) >= Self.matchingProgressInterval {
                        self.stage = .matching(done: doneCount, total: allTargets.count)
                        lastProgressPublish = now
                    }

                    if !self.cancelRequested && !Task.isCancelled && submitted < allTargets.count {
                        let nextIdx = submitted
                        let nextTarget = allTargets[nextIdx]
                        submitted += 1
                        group.addTask {
                            if Task.isCancelled { return nil }
                            let res: MatchResult?
                            switch nextTarget {
                            case .business(let c):
                                res = await pipeline.match(c)
                            case .affiliated(let c):
                                res = await pipeline.matchAffiliated(c)
                            }
                            if Task.isCancelled { return nil }
                            return (nextIdx, res)
                        }
                    }

                    // CONTACTLOGO-V — when child tasks finish faster than we
                    // drain them, `group.next()` resumes immediately and this
                    // loop monopolises the main actor.  Yield so UIKit can
                    // process input and rendering between results.
                    await Task.yield()
                }

                return doneCount == allTargets.count && !self.cancelRequested && !Task.isCancelled
            }

            guard completedAll else {
                // Keep what finished.  An all-or-nothing scan over thousands
                // of network matches rarely survives a background window, and
                // throwing the work away left the previous (stale) queue on
                // screen with no explanation.
                let partial = indexedResults.compactMap { $0 }
                guard doneCount > 0, !partial.isEmpty else {
                    stage = .idle
                    return false
                }
                publish(partial)
                lastError = .scanIncomplete(matched: doneCount, total: allTargets.count)
                _ = persistReviewQueue()
                // Still `false`: the run did not complete, so the background
                // runner must not post "your queue is ready".
                return false
            }

            let out = indexedResults.compactMap { $0 }
            publish(out)
            // Best-effort for a foreground scan; the background runner treats
            // a failed persist as an unsuccessful run so it will not notify.
            _ = persistReviewQueue()
            return true
        } catch {
            // A report already published in this run (classification finished,
            // then matching threw) stays.  A failure before that publish,
            // including one that follows an older successful scan, fills in.
            if lastScanReport == nil {
                publishScan(ScanRunReport(
                    fetched: 0,
                    classified: 0,
                    dropped: 0,
                    authorization: authorizationLabel,
                    elapsedSeconds: Date().timeIntervalSince(started)
                ))
            }
            stage = .idle
            lastError = .scanFailed(underlying: error.localizedDescription)
            return false
        }
        #else
        stage = .idle
        return false
        #endif
    }

    // MARK: - Apply / undo

    public func applySelected() async {
        lastError = nil
        #if canImport(Contacts)
        stage = .applying
        let provider = CNContactsProvider()
        var entries: [ChangeSet.Entry] = []
        for result in results where selected.contains(result.contactID) {
            // A candidate that will not rasterize is treated exactly like one
            // with no fetchable image: excluded from the batch, not an error.
            guard let url = chosenCandidate(for: result)?.imageURL,
                  let raw = try? await Self.fetchImage(url),
                  let prepared = try? ImagePreparer.squarePNG(from: raw) else { continue }
            let previous = try? await provider.imageData(forContactID: result.contactID)
            entries.append(.init(contactID: result.contactID,
                                 newImageData: prepared.data,
                                 previousImageData: previous))
        }
        guard !entries.isEmpty else {
            lastError = .nothingToApply
            stage = .review
            return
        }

        let log = UndoLog()
        let batchDirectory: URL
        do {
            batchDirectory = try log.recordBatch(entries)
        } catch {
            // Nothing was written, so the previous batch is still the one to undo.
            lastError = .applyFailed(succeeded: 0, failed: entries.count,
                                     underlying: error.localizedDescription)
            stage = .review
            return
        }
        // Set before the first write: the batch on disk is a true record of
        // what was attempted, and stays undoable even if writes fail.
        lastBatchID = batchDirectory.lastPathComponent

        var succeeded = 0
        var failureReason: String?
        var failed = 0
        for entry in entries {
            do {
                try await provider.setImage(entry.newImageData, forContactID: entry.contactID)
                succeeded += 1
                selected.remove(entry.contactID)
            } catch {
                failed += 1
                if failureReason == nil { failureReason = error.localizedDescription }
            }
        }
        if let failureReason {
            // Failed rows stay selected so Apply retries them with one tap.
            lastError = .applyFailed(succeeded: succeeded, failed: failed, underlying: failureReason)
        }
        try? log.prune()
        refreshUndoHistory()
        // Apply mutated the contact store.  Restamp so the remaining queue
        // is not discarded as stale on the next launch.
        scanChangeToken = await queueStore.currentChangeTokenOffMain()
        _ = persistReviewQueue()
        stage = .review
        #endif
    }

    public func undoLast() async {
        lastError = nil
        guard let id = lastBatchID else {
            lastError = .noBatchToUndo
            return
        }
        await undo(batchID: id)
    }

    /// Restores a specific batch. On failure `lastBatchID` is left alone so the
    /// shell can offer Retry instead of losing the batch.
    /// Undo a batch, and everything applied after it.
    ///
    /// `undoHistory` is newest-first, so undoing an older batch means unwinding
    /// the newer ones first — each restore puts a contact back to how it was
    /// before that batch, so replaying them newest to oldest lands on the state
    /// before `batchID`.
    ///
    /// This previously restored only the chosen batch and then deleted its log
    /// *and every newer log*: undoing A after B left B's changes applied and
    /// destroyed B's backup, permanently. VISION.md promises undo always, and a
    /// discarded backup is the one failure that cannot be walked back. A log is
    /// now deleted only once its own restore has succeeded, and a failure stops
    /// the unwind with everything not yet restored still on disk.
    public func undo(batchID: String) async {
        lastError = nil
        #if canImport(Contacts)
        let log = UndoLog()
        let provider = CNContactsProvider()

        guard let index = undoHistory.firstIndex(where: { $0.id == batchID }) else {
            // Not in the loaded history — restore it alone rather than guessing
            // what else might be newer.
            do {
                try await log.restore(batchID: batchID, using: provider)
                try log.deleteBatch(batchID)
                scanChangeToken = await queueStore.currentChangeTokenOffMain()
                _ = persistReviewQueue()
            } catch {
                lastError = .undoFailed(batchID: batchID, underlying: error.localizedDescription)
            }
            refreshUndoHistory()
            return
        }

        for summary in undoHistory[...index] {
            do {
                try await log.restore(batchID: summary.id, using: provider)
            } catch {
                lastError = .undoFailed(batchID: summary.id, underlying: error.localizedDescription)
                refreshUndoHistory()
                return
            }
            // A restore that cannot retire its own log is not a finished undo.
            // The batch comes back in History looking as though it were still
            // applied, and undoing it a second time replays its pre-change
            // snapshot over the batches already unwound beneath it — putting
            // back exactly what this call just removed.  Swallowing the error
            // here would hide that, so stop and say so; everything not yet
            // restored is still on disk.
            do {
                try log.deleteBatch(summary.id)
            } catch {
                lastError = .undoFailed(
                    batchID: summary.id,
                    underlying: "restored, but its undo log could not be removed: \(error.localizedDescription)"
                )
                refreshUndoHistory()
                return
            }
        }
        refreshUndoHistory()
        scanChangeToken = await queueStore.currentChangeTokenOffMain()
        _ = persistReviewQueue()
        #endif
    }

    public func refreshUndoHistory() {
        undoHistory = (try? UndoLog().listBatchSummaries()) ?? []
        lastBatchID = undoHistory.first?.id
    }

    public static func fetchImage(_ url: URL) async throws -> Data {
        try await DefaultSources.fetchImage(url)
    }
}
#endif
