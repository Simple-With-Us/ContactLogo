import XCTest
@testable import ContactLogoKit

/// Sentry CONTACTLOGO-T — "Fatal App Hang Fully Blocked" inside
/// `-[CNContactStore init]`, called from a Swift Concurrency job on the main
/// thread.  `CNContactsProvider` created its store in a stored-property
/// initializer, so `CNContactsProvider()` inside `ReviewSession`'s
/// MainActor `Task { }` set up the Contacts XPC connection on the main thread.
final class ContactStoreCreationOffMainTests: XCTestCase {

    private func source(_ path: String) throws -> String {
        var root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        root.appendPathComponent(path)
        return try String(contentsOf: root, encoding: .utf8)
    }

    func testProviderDoesNotCreateTheStoreInItsInitializer() throws {
        let text = try source("Sources/ContactLogoKit/Contacts/ContactsProvider.swift")
        XCTAssertFalse(
            text.contains("private let store = CNContactStore()"),
            "CNContactStore() must not be created when the provider is constructed; ReviewSession builds providers on the MainActor"
        )
    }

    #if canImport(Contacts)
    func testLazyStoreIsNotCreatedUntilFirstUse() {
        let box = LazyContactStore()
        XCTAssertFalse(box.isCreated)
    }
    #endif

    func testReviewSessionReadsChangeTokenOffMain() throws {
        let text = try source("Sources/ContactLogoKit/Store/ReviewSession.swift")
        XCTAssertFalse(
            text.contains("scanChangeToken = queueStore.currentChangeToken()"),
            "async ReviewSession paths must use currentChangeTokenOffMain(); the live token creates a CNContactStore"
        )
    }

    func testOffMainChangeTokenUsesTheInjectedProvider() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ReviewQueueStore(directory: dir, currentChangeToken: { Data([7]) })
        let token = await store.currentChangeTokenOffMain()
        XCTAssertEqual(token, Data([7]))
    }
}
