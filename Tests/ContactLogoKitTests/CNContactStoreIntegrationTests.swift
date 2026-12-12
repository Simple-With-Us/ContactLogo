import XCTest
#if canImport(Contacts)
import Contacts
@testable import ContactLogoKit
#endif

/// CL-189 — the real-store counterpart to `ContactEnumerationKeyTests`.
///
/// The seeded-enumerator tests prove `fetchCandidates(enumerating:)`
/// keeps every contact it is handed, but the enumerator is a fake:  it
/// cannot see a key-set or enumeration regression against
/// Contacts.framework itself, because it yields exactly what it is told
/// to yield, with exactly the keys it is told the request carries.
///
/// This test closes that hole.  It saves real contacts into the device
/// address book through `CNContactStore`, then asserts the production
/// `CNContactsProvider.fetchCandidates()` — the exact call the app
/// makes — returns every one of them.  A key dropped from
/// `CNContactsProvider.keys`, or an enumeration change that truncates
/// against the real framework, fails here.
///
/// iOS only, and only ever on a simulator or a test device:  on macOS
/// the shared Contacts database is the developer's real address book,
/// and this test must never write to it.  CI runs it through the
/// `ContactLogoKitTests-iOS` scheme (see the `kit-ios-tests` job in
/// `.github/workflows/ci.yml`) after granting Contacts access to the
/// test bundle with `xcrun simctl privacy … grant contacts …`.
///
/// Every seeded contact carries a per-run organisation marker, so the
/// assertions count only this run's seeds even if the simulator's
/// address book already holds contacts, and the seeds are deleted in a
/// `defer` so a failing assertion cannot leak them into the next run.
final class CNContactStoreIntegrationTests: XCTestCase {

    #if os(iOS) && canImport(Contacts)
    func testFetchCandidatesReturnsEveryContactSeededInTheRealStore() async throws {
        let provider = CNContactsProvider()
        let granted = try await provider.requestAccess()
        guard granted else {
            throw XCTSkip(
                "Contacts access was not granted to the test host — CI grants it with `xcrun simctl privacy <device> grant contacts com.contactlogo.kit.ios.tests` before running the ContactLogoKitTests-iOS scheme"
            )
        }

        let store = CNContactStore()
        let marker = "CL189Seed-\(UUID().uuidString)"
        let seedCount = 25
        var savedIdentifiers: [String] = []

        // Runs even when an assertion below fails, so a red run never
        // leaves synthetic contacts behind for the next one.
        defer {
            if !savedIdentifiers.isEmpty {
                let cleanup = CNSaveRequest()
                for identifier in savedIdentifiers {
                    guard let stored = try? store.unifiedContact(
                        withIdentifier: identifier,
                        keysToFetch: []
                    ) else { continue }
                    cleanup.delete(stored.mutableCopy() as! CNMutableContact)
                }
                try? store.execute(cleanup)
            }
        }

        let save = CNSaveRequest()
        var seeds: [CNMutableContact] = []
        for index in 0..<seedCount {
            let contact = CNMutableContact()
            contact.givenName = "Seed"
            contact.familyName = "CL189-\(index)"
            contact.organizationName = marker
            save.add(contact, toContainerWithIdentifier: nil)
            seeds.append(contact)
        }
        try store.execute(save)
        savedIdentifiers = seeds.map(\.identifier)
        XCTAssertEqual(
            Set(savedIdentifiers).count, seedCount,
            "the store did not assign a distinct identifier to every seeded contact"
        )

        let candidates = try await provider.fetchCandidates()
        let returned = candidates.filter { $0.organization == marker }

        XCTAssertEqual(
            returned.count, seedCount,
            "fetchCandidates() returned \(returned.count) of the \(seedCount) contacts seeded in the real store — the scan would silently miss the rest on device"
        )
        XCTAssertEqual(
            Set(returned.compactMap(\.familyName)),
            Set((0..<seedCount).map { "CL189-\($0)" }),
            "fetchCandidates() returned the seeded contacts with names missing or altered"
        )
        XCTAssertEqual(
            Set(returned.map(\.id)), Set(savedIdentifiers),
            "fetchCandidates() must return the very contacts the store was seeded with, by identifier"
        )
    }
    #endif
}
