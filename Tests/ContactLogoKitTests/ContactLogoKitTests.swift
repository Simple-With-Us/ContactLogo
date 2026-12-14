// Gate proof (Dec 14, 2026): comment-only change with no behavior change.  It verifies a fully green PR still merges under the expanded required-check set on main.
import XCTest
@testable import ContactLogoKit

final class NameNormalizerTests: XCTestCase {
    func testStripsParentheticals() {
        XCTAssertEqual(NameNormalizer.clean("Walgreens (Mason Rd / Cypress)"), "Walgreens")
        XCTAssertEqual(NameNormalizer.clean("H-E-B Pharmacy (Bridgeland)"), "H-E-B Pharmacy")
        XCTAssertEqual(NameNormalizer.clean("Printer at Farm (WF-2950)"), "Printer at Farm")
    }
    func testBrandTail() {
        XCTAssertEqual(NameNormalizer.brandTail("Chris At NTB"), "NTB")
        XCTAssertEqual(NameNormalizer.brandTail("Byron Goode Jr - Root Insurance"), "Root Insurance")
        XCTAssertNil(NameNormalizer.brandTail("FedEx"))
    }
    func testSimilarityGate() {
        XCTAssertTrue(NameNormalizer.passesSimilarity(query: "Cash App", brandName: "Cash App"))
        XCTAssertFalse(NameNormalizer.passesSimilarity(query: "Cash App", brandName: "Bread Zine"))
    }
}

final class DomainDeriverTests: XCTestCase {
    func testSkipsFreemailAndSocial() {
        XCTAssertNil(DomainDeriver.derive(websiteHosts: ["linkedin.com"], emailDomains: ["gmail.com"]))
        XCTAssertNil(DomainDeriver.derive(websiteHosts: ["people"], emailDomains: [])) // ms-outlook://people/... junk
        XCTAssertEqual(DomainDeriver.derive(websiteHosts: ["people"], emailDomains: ["frostbank.com"]), "frostbank.com")
        XCTAssertEqual(DomainDeriver.derive(websiteHosts: ["www.h-e-b.com"], emailDomains: []), "h-e-b.com")
    }
    func testRegistrable() {
        XCTAssertEqual(DomainDeriver.registrableDomain(of: "mail.utexas.edu"), "utexas.edu")
        XCTAssertEqual(DomainDeriver.registrableDomain(of: "doug@texasdescon.com"), "texasdescon.com")
        XCTAssertEqual(DomainDeriver.registrableDomain(of: "shop.example.co.uk"), "example.co.uk")
    }
}

final class RankerTests: XCTestCase {
    private func cand(w: Int, h: Int, type: String? = nil, source: SourceKind = .brandfetch) -> LogoCandidate {
        LogoCandidate(source: source, imageURL: URL(string: "https://cdn.example.com/x.png")!,
                      pixelWidth: w, pixelHeight: h, assetType: type)
    }
    func testSquareIconWins() {
        let wideWordmark = cand(w: 731, h: 208, type: "logo")   // the Walgreens trap
        let squareIcon = cand(w: 400, h: 400, type: "icon")
        let ranked = CandidateRanker.rank([wideWordmark, squareIcon])
        XCTAssertEqual(ranked.first?.pixelWidth, 400)
    }
    func testConfidenceHomonymCap() {
        let icon = cand(w: 400, h: 400, type: "icon")
        XCTAssertEqual(CandidateRanker.confidence(for: icon, nameSimilarityPassed: true,
                                                  homonymRisk: true, domainAgrees: false), .medium)
        XCTAssertEqual(CandidateRanker.confidence(for: icon, nameSimilarityPassed: true,
                                                  homonymRisk: true, domainAgrees: true), .high)
    }
}

final class BlocklistTests: XCTestCase {
    func testGenericAndDevices() {
        XCTAssertTrue(GenericBlocklist.isGeneric("Hospital"))
        XCTAssertTrue(GenericBlocklist.isGeneric("Verification Code"))
        XCTAssertTrue(GenericBlocklist.isGeneric("Printer at Farm"))
        XCTAssertFalse(GenericBlocklist.isGeneric("Walgreens"))
    }
}

final class CompanyCatalogTests: XCTestCase {
    func testKnownBrands() {
        XCTAssertEqual(CompanyCatalog.domain(forName: "Walgreens"), "walgreens.com")
        XCTAssertEqual(CompanyCatalog.domain(forName: "Apple Inc"), "apple.com")
        XCTAssertEqual(CompanyCatalog.domain(forName: "H-E-B"), "heb.com")
        XCTAssertEqual(CompanyCatalog.domain(forName: "The Home Depot"), "homedepot.com")
        XCTAssertEqual(CompanyCatalog.domain(forName: "Charles Schwab"), "schwab.com")
        XCTAssertEqual(CompanyCatalog.domain(forName: "Kroger"), "kroger.com")
        XCTAssertEqual(CompanyCatalog.domain(forName: "Kaiser Permanente"), "kp.org")
        XCTAssertEqual(CompanyCatalog.domain(forName: "Buc-ee's"), "buc-ees.com")
        XCTAssertEqual(CompanyCatalog.domain(forName: "Spectrum"), "spectrum.com")
    }
    func testLocationTail() {
        XCTAssertEqual(CompanyCatalog.domain(forName: "Walgreens Mason Rd"), "walgreens.com")
        XCTAssertEqual(CompanyCatalog.domain(forName: "Walgreens (Mason Rd in Cypress)"), "walgreens.com")
        XCTAssertEqual(CompanyCatalog.domain(forName: "Kroger Marketplace Cypress"), "kroger.com")
    }
    func testUnknown() {
        XCTAssertNil(CompanyCatalog.domain(forName: "Maya Chen"))
    }
}

final class PhoneDirectoryTests: XCTestCase {
    func testPublishedNumbers() {
        XCTAssertEqual(PhoneDirectory.domain(forPhone: "1-800-221-1212"), "delta.com")
        XCTAssertEqual(PhoneDirectory.domain(forPhone: "(800) 925-4733"), "walgreens.com")
        XCTAssertTrue(PhoneDirectory.isBusinessPhone("800-463-3339"))
        XCTAssertFalse(PhoneDirectory.isBusinessPhone("(713) 555-0142"))
    }
}

final class IdentityResolverTests: XCTestCase {
    func testWebsiteBeatsCatalog() {
        let c = ContactIdentity(id: "1", displayName: "Delta", websiteHosts: ["delta.com"])
        let hit = IdentityResolver.resolve(c, brandName: "Delta")
        XCTAssertEqual(hit?.via, .website)
        XCTAssertEqual(hit?.domain, "delta.com")
    }
    func testCatalogWhenNoSite() {
        let c = ContactIdentity(id: "1", displayName: "FedEx")
        let hit = IdentityResolver.resolve(c, brandName: "FedEx")
        XCTAssertEqual(hit?.via, .catalog)
        XCTAssertEqual(hit?.domain, "fedex.com")
    }
    func testPhoneWhenNoName() {
        let c = ContactIdentity(id: "1", displayName: "Customer Service",
                                phoneNumbers: ["800-463-3339"])
        let hit = IdentityResolver.resolve(c, brandName: "Customer Service")
        XCTAssertEqual(hit?.via, .phone)
        XCTAssertEqual(hit?.domain, "fedex.com")
    }
    func testGuessIsFlagged() {
        let c = ContactIdentity(id: "1", displayName: "Acme Widgets LLC")
        let hit = IdentityResolver.resolve(c, brandName: "Acme Widgets")
        XCTAssertEqual(hit?.via, .guess)
        XCTAssertEqual(hit?.domain, "acmewidgets.com")
    }
}

final class ClassificationTests: XCTestCase {
    let pipeline = MatchPipeline(sources: [], fetchImage: { _ in Data() })

    func testPersonStaysPerson() {
        let c = ContactIdentity(id: "1", displayName: "Maya Chen",
                                givenName: "Maya", familyName: "Chen",
                                organization: "Apple", emailDomains: ["hey.com"])
        XCTAssertEqual(pipeline.classify(c), .person)
    }
    func testLoneGivenNameThatIsAFirm() {
        let c = ContactIdentity(id: "1", displayName: "Walgreens",
                                givenName: "Walgreens")
        XCTAssertEqual(pipeline.classify(c), .businessCard)
    }
    func testGenericStillSkipped() {
        let c = ContactIdentity(id: "1", displayName: "Hospital")
        XCTAssertEqual(pipeline.classify(c), .nonBrand)
    }
    func testPersonIsSkippedEvenWithOrg() async {
        let c = ContactIdentity(id: "1", displayName: "Maya Chen",
                                givenName: "Maya", familyName: "Chen",
                                organization: "Apple")
        let result = await pipeline.match(c)
        XCTAssertEqual(result.confidence, .skip)
        XCTAssertTrue(result.flags.contains("person"))
    }
}

final class SimpleIconsTests: XCTestCase {
    func testSlugMapAndDeltaSkip() {
        XCTAssertEqual(SimpleIconsSource.slug(for: "chase.com"), "chase" as String?)
        XCTAssertEqual(SimpleIconsSource.slug(for: "att.com"), "atandt" as String?)
        // main keeps jpmorganchase.com → live chase slug; salesforce was dead and dropped.
        XCTAssertEqual(SimpleIconsSource.slug(for: "jpmorganchase.com"), "chase" as String?)
        XCTAssertNil(SimpleIconsSource.slug(for: "salesforce.com"))
        XCTAssertNil(SimpleIconsSource.slug(for: "microsoft.com"))
        XCTAssertNil(SimpleIconsSource.slug(for: "walgreens.com"))
        XCTAssertNotNil(SimpleIconsSource.url(for: "fedex.com"))
        // R13.3 — the airline is served by the curated mark, never by the
        // Simple Icons "delta" slug, which is a software company.
        XCTAssertNil(SimpleIconsSource.slug(for: "delta.com"))
        XCTAssertNil(SimpleIconsSource.url(for: "delta.com"))
    }
    func testSlugsAreNeverDerived() {
        // R13.2 — an unmapped domain produces no candidate at all; stripping
        // the TLD is right only by accident.
        XCTAssertNil(SimpleIconsSource.slug(for: "bayoucitysprinkler.com"))
        XCTAssertNil(SimpleIconsSource.url(for: "acmeroofing.com"))
    }
}

final class CompaniesLogoPickerTests: XCTestCase {
    func testPicksMappedAndNamedSlugs() {
        let catalog = ["delta-air-lines", "walgreens", "home-depot", "jp-morgan-chase"]
        XCTAssertEqual(
            CompaniesLogoSource.pickSlug(catalog: catalog, domain: "delta.com", name: "Delta"),
            "delta-air-lines"
        )
        XCTAssertEqual(
            CompaniesLogoSource.pickSlug(catalog: catalog, domain: nil, name: "Walgreens"),
            "walgreens"
        )
        XCTAssertEqual(
            CompaniesLogoSource.pickSlug(catalog: catalog, domain: "homedepot.com", name: "Home Depot"),
            "home-depot"
        )
    }
    func testPickIconHrefPrefersSvg() {
        let html = """
        <img src="/img/orig/Walgreens_big.png"><img src="/img/orig/Walgreens.svg">
        """
        XCTAssertEqual(
            CompaniesLogoSource.pickIconHref(html),
            "https://companieslogo.com/img/orig/Walgreens.svg"
        )
    }
}

final class ImageFlagsTests: XCTestCase {
    func testPNGColorType6HasAlpha() {
        // Minimal IHDR: color type 6 (RGBA) at byte 25.
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        png.append(contentsOf: [0, 0, 0, 13]) // length
        png.append(contentsOf: Array("IHDR".utf8))
        png.append(contentsOf: [0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0])
        XCTAssertTrue(ImageFlags.pngHasAlpha(png))
    }
    func testTinyFileRejected() {
        XCTAssertTrue(ImageFlags.isTooSmall(Data(repeating: 0, count: 20)))
        XCTAssertFalse(ImageFlags.isTooSmall(Data(repeating: 1, count: 200)))
    }
}

final class RankerIconicSourcesTests: XCTestCase {
    func testPreferredBeatsFavicon() {
        let fav = LogoCandidate(source: .favicon, imageURL: URL(string: "https://x/f.ico")!,
                                pixelWidth: 128, pixelHeight: 128, assetType: "icon")
        let pref = LogoCandidate(source: .preferred, imageURL: URL(string: "https://x/p.svg")!,
                                 pixelWidth: 400, pixelHeight: 400, assetType: "icon", hasAlpha: true)
        XCTAssertEqual(CandidateRanker.rank([fav, pref]).first?.source, .preferred)
    }
}

final class DefaultSourcesTests: XCTestCase {
    func testNativeSourceOrder() {
        let kinds = DefaultSources.logoSources(brandfetchClientID: nil).map(\.kind)
        XCTAssertEqual(kinds.first, .preferred)
        XCTAssertEqual(kinds[1], .contactLogoCache)
        XCTAssertTrue(kinds.contains(.companiesLogo))
        XCTAssertTrue(kinds.contains(.simpleIcons))
        XCTAssertTrue(kinds.contains(.contactLogoCache))
        XCTAssertEqual(kinds.last, .favicon)
        XCTAssertFalse(kinds.contains(.brandfetch))
        let withBrand = DefaultSources.logoSources(brandfetchClientID: "test").map(\.kind)
        XCTAssertEqual(withBrand[1], .brandfetch)
    }
}

// MARK: - ENGINE-CONTRACT conformance of the pieces this lane changed

final class LegalSuffixTests: XCTestCase {
    /// R5.2 — the suffix must be a separate token. Without the leading
    /// separator the `co` alternative eats the end of a word.
    func testSuffixNeedsASeparator() {
        XCTAssertEqual(NameNormalizer.companyKey("Costco"), "costco")
        XCTAssertEqual(NameNormalizer.companyKey("Cisco"), "cisco")
        XCTAssertEqual(NameNormalizer.companyKey("Medico"), "medico")
        XCTAssertEqual(NameNormalizer.companyKey("TRICO"), "trico")
    }
    func testSuffixIsStrippedWhenItIsATokan() {
        XCTAssertEqual(NameNormalizer.companyKey("Apple Inc"), "apple")
        XCTAssertEqual(NameNormalizer.companyKey("Zeta Metalworks, Inc."), "zeta metalworks")
        XCTAssertEqual(NameNormalizer.companyKey("Acme Roofing Co"), "acme roofing")
        XCTAssertEqual(NameNormalizer.companyKey("Bayou City Sprinkler Repair LLC"), "bayou city sprinkler repair")
    }
    func testAmpersandSpellingsCollapse() {
        XCTAssertEqual(NameNormalizer.companyKey("H & R Block"), "h&r block")
        XCTAssertEqual(NameNormalizer.companyKey("H&R Block"), "h&r block")
        XCTAssertEqual(CompanyCatalog.domain(forName: "H & R Block"), "hrblock.com")
    }
    func testGuessSlug() {
        XCTAssertEqual(NameNormalizer.guessSlug("Bayou City Sprinkler Repair LLC"), "bayoucitysprinklerrepair")
        XCTAssertEqual(NameNormalizer.guessSlug("Smith & Sons Plumbing"), "smithandsonsplumbing")
        XCTAssertNil(NameNormalizer.guessSlug("Bo"))
        XCTAssertNil(NameNormalizer.guessSlug("Northwest Harris County Municipal Utility District"))
    }
    func testMedicoStaysOnTheBlocklist() {
        // Only reachable once companyKey stops turning "Medico" into "medi".
        XCTAssertTrue(GenericBlocklist.isNonBrand("Medico"))
    }
}

final class SegmentationTests: XCTestCase {
    /// R6.2 — §5 rule 8, the rule the audit found dead in all three engines.
    func testBrandTailIsRecognised() {
        XCTAssertEqual(NameNormalizer.segment("Byron Goode Jr - Root Insurance").query, "Root Insurance")
        XCTAssertTrue(NameNormalizer.segment("Byron Goode Jr - Root Insurance").isBrandTail)
        XCTAssertTrue(NameNormalizer.segment("Chris At NTB").isBrandTail)
        XCTAssertTrue(NameNormalizer.segment("Dana At Costco").isBrandTail)
        XCTAssertTrue(NameNormalizer.segment("Katy Auto - Firestone Tire").isBrandTail)
    }
    /// R6.3 / R6.4 — decoration is stripped, not searched for.
    func testDecorationIsStripped() {
        let australia = NameNormalizer.segment("Apple - Australia")
        XCTAssertEqual(australia.query, "Apple")
        XCTAssertTrue(australia.decorationStripped)
        XCTAssertFalse(australia.isBrandTail)

        XCTAssertEqual(NameNormalizer.segment("TRICO - General Mgr").query, "TRICO")
        XCTAssertEqual(NameNormalizer.segment("Hsa PTO - Asst Treasurer").query, "Hsa PTO")
        XCTAssertEqual(NameNormalizer.segment("Riverbend Clinic - Voicemail").query, "Riverbend Clinic")
        XCTAssertEqual(NameNormalizer.segment("Walgreens - Mason Rd").query, "Walgreens")
        // Role head, generic tail: the tail survives and R7.5 then rejects it.
        XCTAssertEqual(NameNormalizer.segment("Front Desk - Hospital").query, "Hospital")
    }
    func testRoleTailIsNotABrand() {
        XCTAssertFalse(NameNormalizer.segment("Priya Rao - Regional Manager").isBrandTail)
        XCTAssertNil(NameNormalizer.brandTail("Priya Rao - Regional Manager"))
    }
    func testCatalogTailAllowsSubBrandsButNotTrades() {
        XCTAssertEqual(CompanyCatalog.domain(forName: "H-E-B Pharmacy"), "heb.com")
        // "dental" is a trade word, so Delta Dental must not become the airline.
        XCTAssertNil(CompanyCatalog.domain(forName: "Delta Dental"))
        XCTAssertNil(CompanyCatalog.domain(forName: "Southwest Reservations"))
    }
}

final class StaticMatchTests: XCTestCase {
    let pipeline = MatchPipeline(sources: [], fetchImage: { _ in Data() })

    private func contact(_ display: String, given: String? = nil, family: String? = nil,
                         org: String? = nil, emails: [String] = [], websites: [String] = [],
                         phones: [String] = [], hasImage: Bool = false) -> ContactIdentity {
        ContactIdentity(id: "c", displayName: display, givenName: given, familyName: family,
                        organization: org, emailDomains: emails, websiteHosts: websites,
                        phoneNumbers: phones, hasImage: hasImage)
    }

    /// CL-15 found §5 rule 8 dead in all three engines and the remediation
    /// implemented it, which made this card a business card carrying Root
    /// Insurance's logo.  The owner reversed that on 2026-08-28: individuals do
    /// not get company logos.  §1 already said so — "Person: has given or family
    /// name.  Never a logo target.  Employees are not the company." — and
    /// outranks rule 8, which is now scoped to cards with no name fields.
    ///
    /// This demands *less* logo application than before, which is the safe
    /// direction for a product whose first principle is that a wrong logo is
    /// worse than none.
    func testNamedContactIsNeverALogoTargetEvenWithABrandTail() {
        let byron = contact("Byron Goode Jr - Root Insurance", given: "Byron", family: "Goode")
        let match = pipeline.staticMatch(byron)
        XCTAssertEqual(match.contactClass, .person)
        XCTAssertNil(match.query)
        XCTAssertNil(match.domain)
        XCTAssertEqual(match.maxConfidence, .skip)
        XCTAssertFalse(match.flags.contains("brand-tail"))

        // The "X At Y" form is the plainest case: Chris works at NTB.
        let chris = pipeline.staticMatch(contact("Chris At NTB", given: "Chris"))
        XCTAssertEqual(chris.contactClass, .person)
        XCTAssertNil(chris.domain)
    }

    /// Rule 8 survives for the case it was written for: a card with no name
    /// fields whose display name carries a brand tail, and whose head is not a
    /// person's name.
    func testRule8StillFiresWhenTheCardHasNoNameFields() {
        let match = pipeline.staticMatch(contact("Front Office - Root Insurance"))
        XCTAssertEqual(match.contactClass, .businessCard)
        XCTAssertEqual(match.query, "Root Insurance")
        XCTAssertTrue(match.flags.contains("brand-tail"))

        // A department inside a store is a real business and keeps the brand.
        let pharmacy = pipeline.staticMatch(contact("Pharmacy At Costco"))
        XCTAssertEqual(pharmacy.contactClass, .businessCard)
        XCTAssertEqual(pharmacy.query, "Costco")
    }

    /// Name-field classification alone leaves a hole: a vCard carrying only `FN`
    /// and no `N` parses with no givenName, so "Dana At Costco" would be a
    /// business and wear Costco's mark.  The head of the split settles it.
    func testAtFormIsAPersonEvenWithNoNameFields() {
        for display in ["Dana At Costco", "Chris At NTB", "Byron Goode Jr - Root Insurance"] {
            let match = pipeline.staticMatch(contact(display))
            XCTAssertEqual(match.contactClass, .person, "\(display) should be a person")
            XCTAssertNil(match.domain, "\(display) should have no logo domain")
        }
    }

    func testHeadLooksPersonalDiscriminates() {
        for personal in ["Dana", "Chris", "Byron Goode Jr"] {
            XCTAssertTrue(NameNormalizer.headLooksPersonal(personal), personal)
        }
        // Department, trade, role and place words are not people.
        for business in ["Pharmacy", "Optical", "Front Office", "Katy Auto", "Costco"] {
            XCTAssertFalse(NameNormalizer.headLooksPersonal(business), business)
        }
    }

    func testEmployeeGuardBeatsRule8() {
        let maya = contact("Maya Chen - Apple", given: "Maya", family: "Chen", emails: ["maya@apple.com"])
        let match = pipeline.staticMatch(maya)
        XCTAssertEqual(match.contactClass, .person)
        XCTAssertNil(match.query)
        XCTAssertTrue(match.flags.contains("employee"))
    }

    func testMergedDomainIsCapped() {
        let match = pipeline.staticMatch(contact("NTB", websites: ["https://www.ntb.com"]))
        XCTAssertEqual(match.domain, "ntb.com")
        XCTAssertEqual(match.via, .website)
        XCTAssertEqual(match.maxConfidence, .medium)
        XCTAssertTrue(match.flags.contains("brand-redirect-risk"))
    }

    func testSocialAndPlatformHostsNeverBecomeTheDomain() {
        let linkedIn = pipeline.staticMatch(
            contact("Acme Roofing Co", websites: ["https://www.linkedin.com/company/acme-roofing"]))
        XCTAssertEqual(linkedIn.domain, "acmeroofing.com")
        XCTAssertEqual(linkedIn.via, .guess)
        XCTAssertTrue(linkedIn.flags.contains("social-url-ignored"))

        // R3.2 — the email path is filtered too.
        let socialMail = pipeline.staticMatch(
            contact("Gulf Coast Marine Supply", emails: ["sales@facebook.com"]))
        XCTAssertEqual(socialMail.domain, "gulfcoastmarinesupply.com")
        XCTAssertTrue(socialMail.flags.contains("social-url-ignored"))

        // R3.3 — sites.google.com would otherwise reduce to google.com.
        let littleLeague = pipeline.staticMatch(
            contact("Spring Creek Little League", websites: ["https://sites.google.com/view/springcreekll"]))
        XCTAssertEqual(littleLeague.domain, "springcreeklittleleague.com")
        XCTAssertTrue(littleLeague.flags.contains("platform-host-ignored"))
    }

    func testSubdomainReduction() {
        let match = pipeline.staticMatch(contact("Walgreens", websites: ["https://shop.walgreens.com/store/12345"]))
        XCTAssertEqual(match.domain, "walgreens.com")
        XCTAssertEqual(match.maxConfidence, .high)
        XCTAssertTrue(match.flags.contains("subdomain-reduced"))
    }

    func testHomonymCeilingNeedsContactOwnedEvidence() {
        XCTAssertEqual(pipeline.staticMatch(contact("Delta")).maxConfidence, .medium)
        XCTAssertEqual(pipeline.staticMatch(contact("Delta", websites: ["https://www.delta.com/"])).maxConfidence, .high)
        // R4.2 — the cap is keyed on companyKey, so "Apple Inc" is capped too.
        XCTAssertEqual(pipeline.staticMatch(contact("Apple Inc")).maxConfidence, .medium)
        // A qualified name is a different key and is not a homonym.
        let ibcBank = pipeline.staticMatch(contact("IBC Bank", emails: ["teller@ibc.com"]))
        XCTAssertEqual(ibcBank.maxConfidence, .high)
        XCTAssertFalse(ibcBank.flags.contains("homonym-risk"))
    }

    func testExistingPhotoAndNoIdentityCeilings() {
        let costco = pipeline.staticMatch(contact("Costco", hasImage: true))
        XCTAssertEqual(costco.maxConfidence, .medium)
        XCTAssertTrue(costco.flags.contains("replace-existing"))

        let unresolvable = pipeline.staticMatch(contact("Bo"))
        XCTAssertEqual(unresolvable.contactClass, .businessCard)
        XCTAssertNil(unresolvable.domain)
        XCTAssertEqual(unresolvable.maxConfidence, .skip)
        XCTAssertTrue(unresolvable.flags.contains("no-identity"))
    }

    func testNonBrandIsDecidedBeforeAnySplit() {
        XCTAssertEqual(pipeline.classify(contact("Printer at Farm (WF-2950)")), .nonBrand)
        XCTAssertEqual(pipeline.classify(contact("Front Desk - Hospital")), .nonBrand)
        XCTAssertEqual(pipeline.classify(contact("Verification Code (Twilio Powered)")), .nonBrand)
    }

    func testWorkEmailMayReachHigh() {
        // R10.1b — the domain names the business, so it is evidence, not a guess.
        let match = pipeline.staticMatch(contact("Bluebonnet Dental", emails: ["office@bluebonnetdental.com"]))
        XCTAssertEqual(match.via, .email)
        XCTAssertEqual(match.maxConfidence, .high)
    }

    func testUnrelatedWorkEmailDomainStaysInReview() {
        // R10.1b — "Jay's Receipts" shares no token with "mycustomdomain", so the
        // email identifies the contact without pre-checking a logo for it.  A
        // needless review costs one click; a wrong logo written into an address
        // book costs trust.
        let match = pipeline.staticMatch(contact("Jay's Receipts", emails: ["receipts@mycustomdomain.com"]))
        XCTAssertEqual(match.via, .email)
        XCTAssertEqual(match.maxConfidence, .medium)
        XCTAssertTrue(match.flags.contains("email-domain-unrelated"))
    }
}

final class BackoffTests: XCTestCase {
    func testFullJitterIsBoundedAndGrows() {
        // Deterministic "random": always the top of the range.
        let top: (ClosedRange<Double>) -> Double = { $0.upperBound }
        XCTAssertEqual(HTTPRetry.delay(forAttempt: 0, random: top), 0.5, accuracy: 0.0001)
        XCTAssertEqual(HTTPRetry.delay(forAttempt: 1, random: top), 1.0, accuracy: 0.0001)
        XCTAssertEqual(HTTPRetry.delay(forAttempt: 2, random: top), 2.0, accuracy: 0.0001)
        XCTAssertEqual(HTTPRetry.delay(forAttempt: 9, random: top), HTTPRetry.maxDelay, accuracy: 0.0001)
        // Full jitter: never longer than the ceiling.
        let bottom: (ClosedRange<Double>) -> Double = { $0.lowerBound }
        XCTAssertEqual(HTTPRetry.delay(forAttempt: 3, random: bottom), 0, accuracy: 0.0001)
    }
    func testRetryAfterWins() {
        let bottom: (ClosedRange<Double>) -> Double = { $0.lowerBound }
        XCTAssertEqual(HTTPRetry.delay(forAttempt: 0, retryAfter: 3, random: bottom), 3, accuracy: 0.0001)
        XCTAssertEqual(HTTPRetry.retryAfterSeconds("12"), 12)
        XCTAssertNil(HTTPRetry.retryAfterSeconds("Wed, 21 Oct 2026 07:28:00 GMT"))
    }
    func testRateLimitIsRetriedThenSurfaced() async {
        var calls = 0
        do {
            _ = try await HTTPRetry.withRateLimitRetry(attempts: 2) { () -> Int in
                calls += 1
                throw LogoSourceError.rateLimited(retryAfter: 0)
            }
            XCTFail("expected the rate limit to be rethrown")
        } catch {
            XCTAssertEqual(error as? LogoSourceError, LogoSourceError.rateLimited(retryAfter: 0))
        }
        XCTAssertEqual(calls, 2)
    }
    func testOnlyRateLimitsAreRetried() async {
        var calls = 0
        _ = try? await HTTPRetry.withRateLimitRetry(attempts: 4) { () -> Int in
            calls += 1
            throw LogoSourceError.notFound
        }
        XCTAssertEqual(calls, 1)
    }
}

final class SourceFailureTests: XCTestCase {
    /// A source that 429s must be recorded, not silently dropped for the rest
    /// of the run (ENGINE-CONTRACT R11.6).
    struct RateLimitedSource: LogoSource {
        let kind = SourceKind.brandfetch
        func candidates(forBrandName name: String) async throws -> [LogoCandidate] {
            throw LogoSourceError.rateLimited(retryAfter: 0)
        }
        func candidates(forDomain domain: String) async throws -> [LogoCandidate] {
            throw LogoSourceError.rateLimited(retryAfter: 0)
        }
    }
    struct EmptySource: LogoSource {
        let kind = SourceKind.wikimedia
        func candidates(forBrandName name: String) async throws -> [LogoCandidate] { [] }
        func candidates(forDomain domain: String) async throws -> [LogoCandidate] { [] }
    }

    func testRateLimitedSourceIsReportedAndRowIsRetryable() async {
        let pipeline = MatchPipeline(sources: [RateLimitedSource()], fetchImage: { _ in Data() })
        let result = await pipeline.match(ContactIdentity(id: "1", displayName: "FedEx"))
        XCTAssertEqual(result.confidence, .skip)
        XCTAssertEqual(result.sourceErrors.count, 1)
        XCTAssertEqual(result.sourceErrors.first?.source, .brandfetch)
        XCTAssertTrue(result.sourceErrors.first?.rateLimited == true)
        XCTAssertTrue(result.flags.contains("source-error"))
        XCTAssertTrue(result.isRetryable)
    }

    func testASourceWithNothingToSayIsNotAFailure() async {
        let pipeline = MatchPipeline(sources: [EmptySource()], fetchImage: { _ in Data() })
        let result = await pipeline.match(ContactIdentity(id: "1", displayName: "FedEx"))
        XCTAssertTrue(result.sourceErrors.isEmpty)
        XCTAssertFalse(result.isRetryable)
        XCTAssertEqual(result.exhaustedLabel, "No logo found")
    }

    func testRetryableSkipDoesNotUseTheExhaustedLabel() {
        let retry = MatchResult(
            contactID: "1", contactClass: .businessCard, candidates: [],
            confidence: .skip, flags: ["source-error"],
            sourceErrors: [SourceFailure(source: .brandfetch, reason: "rate limited", rateLimited: true)]
        )
        XCTAssertTrue(retry.isRetryable)
        XCTAssertNil(retry.exhaustedLabel)

        let miss = MatchResult(contactID: "2", contactClass: .businessCard,
                               candidates: [], confidence: .skip)
        XCTAssertFalse(miss.isRetryable)
        XCTAssertEqual(miss.exhaustedLabel, "No logo found")

        let person = MatchResult(contactID: "3", contactClass: .person,
                                 candidates: [], confidence: .skip)
        XCTAssertNil(person.exhaustedLabel)
    }

    func testNameSearchGateDropsUnrelatedBrands() {
        let hit = LogoCandidate(source: .wikimedia, imageURL: URL(string: "https://x/a.png")!,
                                altText: "File:Bread Zine logo.svg")
        XCTAssertFalse(MatchPipeline.passesNameSearchGate(hit, query: "Cash App"))
        let domainHit = LogoCandidate(source: .simpleIcons, imageURL: URL(string: "https://x/b.svg")!,
                                      altText: "raise.com")
        // R9.3 — candidates fetched by domain are exempt from the gate.
        XCTAssertTrue(MatchPipeline.passesNameSearchGate(domainHit, query: "GCX"))
    }
}

final class FallbackTileTests: XCTestCase {
    private func buffer(width: Int, height: Int, background: (UInt8, UInt8, UInt8),
                        ink: (UInt8, UInt8, UInt8), inkRect: (x: Int, y: Int, w: Int, h: Int)) -> [UInt8] {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let inside = x >= inkRect.x && x < inkRect.x + inkRect.w
                    && y >= inkRect.y && y < inkRect.y + inkRect.h
                let colour = inside ? ink : background
                let offset = (y * width + x) * 4
                pixels[offset] = colour.0
                pixels[offset + 1] = colour.1
                pixels[offset + 2] = colour.2
                pixels[offset + 3] = 255
            }
        }
        return pixels
    }

    func testCentredGlyphOnAFlatFieldIsATile() {
        let pixels = buffer(width: 64, height: 64, background: (240, 240, 240), ink: (20, 20, 20),
                            inkRect: (x: 22, y: 22, w: 20, h: 20))
        XCTAssertTrue(ImageFlags.isCentredGlyph(pixels: pixels, width: 64, height: 64))
    }

    func testAMarkThatReachesTheEdgesIsNotATile() {
        let pixels = buffer(width: 64, height: 64, background: (240, 240, 240), ink: (20, 20, 20),
                            inkRect: (x: 2, y: 27, w: 60, h: 10))
        XCTAssertFalse(ImageFlags.isCentredGlyph(pixels: pixels, width: 64, height: 64))
    }

    func testByteFloorOnlyAppliesToRaster() {
        // A curated SVG mark is often ~400 bytes and must survive.
        let svg = Data("<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24'><path d='M0 0h24v24H0z'/></svg>".utf8)
        XCTAssertLessThan(svg.count, ImageFlags.rasterByteFloor)
        XCTAssertFalse(ImageFlags.isFallbackTile(svg))

        var tinyPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        tinyPNG.append(Data(repeating: 0, count: 100))
        XCTAssertTrue(ImageFlags.isFallbackTile(tinyPNG))
    }

    func testProviderFlagWins() {
        XCTAssertTrue(ImageFlags.isProviderFallback(headerValue: "true"))
        XCTAssertTrue(ImageFlags.isProviderFallback(headerValue: "1"))
        XCTAssertFalse(ImageFlags.isProviderFallback(headerValue: "false"))
        XCTAssertFalse(ImageFlags.isProviderFallback(headerValue: nil))
        XCTAssertTrue(ImageFlags.isFallbackTile(Data(repeating: 9, count: 4096), providerFlagged: true))
    }
}

final class HonestHeadersTests: XCTestCase {
    func testNoSpoofedBrowserOrForgedReferer() {
        let request = BrandfetchSource.imageRequest(url: URL(string: "https://cdn.example.com/logo.png")!)
        let agent = request.value(forHTTPHeaderField: "User-Agent") ?? ""
        let referer = request.value(forHTTPHeaderField: "Referer") ?? ""
        XCTAssertFalse(agent.contains("Chrome"))
        XCTAssertFalse(agent.contains("Mozilla"))
        XCTAssertTrue(agent.contains("ContactLogo"))
        XCTAssertFalse(referer.contains("google.com"))
        XCTAssertFalse(referer.contains("example.com"))
        XCTAssertTrue(referer.contains("contactlogo.com"))
    }
}

final class UndoLogTests: XCTestCase {
    private func makeLog() throws -> UndoLog {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ContactLogoTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return UndoLog(directory: dir)
    }

    func testBatchesAreOrderedChronologicallyNotByUUID() throws {
        let log = try makeLog()
        var ids: [String] = []
        for index in 0..<3 {
            let entry = ChangeSet.Entry(contactID: "contact-\(index)",
                                        newImageData: Data([1, 2, 3]),
                                        previousImageData: Data([9]))
            ids.append(try log.recordBatch([entry]).lastPathComponent)
            Thread.sleep(forTimeInterval: 0.01)
        }
        let summaries = try log.listBatchSummaries()
        XCTAssertEqual(summaries.count, 3)
        XCTAssertEqual(summaries.first?.id, ids.last)
        XCTAssertEqual(summaries.last?.id, ids.first)
        XCTAssertEqual(summaries.first?.contactCount, 1)
        try? FileManager.default.removeItem(at: log.directory)
    }

    func testPruneKeepsTheMostRecent() throws {
        let log = try makeLog()
        for index in 0..<4 {
            let entry = ChangeSet.Entry(contactID: "contact-\(index)",
                                        newImageData: Data([1]), previousImageData: nil)
            _ = try log.recordBatch([entry])
            Thread.sleep(forTimeInterval: 0.01)
        }
        try log.prune(keeping: 2)
        XCTAssertEqual(try log.listBatchSummaries().count, 2)
        try? FileManager.default.removeItem(at: log.directory)
    }

    func testFileNamesAreNeverContactIdentifiers() throws {
        let log = try makeLog()
        let entry = ChangeSet.Entry(contactID: "../../etc/passwd",
                                    newImageData: Data([1]), previousImageData: Data([7]))
        let dir = try log.recordBatch([entry])
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        XCTAssertEqual(files, ["meta.json", "previous-0.img"])
        try? FileManager.default.removeItem(at: log.directory)
    }

    func testTraversalComponentsAreRejected() {
        XCTAssertNil(UndoLog.safeComponent("../../etc/passwd"))
        XCTAssertNil(UndoLog.safeComponent(".."))
        XCTAssertNil(UndoLog.safeComponent(".hidden"))
        XCTAssertNil(UndoLog.safeComponent("a/b.img"))
        XCTAssertEqual(UndoLog.safeComponent("previous-0.img"), "previous-0.img")
    }
}

#if canImport(CoreGraphics) && canImport(ImageIO)
import CoreGraphics

final class ImagePreparerTests: XCTestCase {
    /// CL-06: the two highest-priority sources both return SVG, which Contacts
    /// rejects and `ImageDimensions` cannot measure — so the curated marks
    /// could never satisfy the square rule and never reach high confidence.
    func testCuratedVectorMarkBecomesAMeasurableSquarePNG() throws {
        let svg = try XCTUnwrap(PreferredMarksSource.svg(for: "delta.com"))
        let data = Data(svg.utf8)
        XCTAssertTrue(ImagePreparer.isVector(data))
        XCTAssertNil(ImageDimensions.read(data), "raw SVG has no readable pixel size")

        let prepared = try ImagePreparer.squarePNG(from: data)
        XCTAssertEqual(prepared.width, 512)
        XCTAssertEqual(prepared.height, 512)
        XCTAssertTrue(ImageFlags.isPNG(prepared.data))
        let size = try XCTUnwrap(ImageDimensions.read(prepared.data))
        XCTAssertEqual(size.0, 512)
        XCTAssertEqual(size.1, 512)

        let candidate = LogoCandidate(source: .preferred, imageURL: URL(string: "https://x/mark.png")!,
                                      pixelWidth: prepared.width, pixelHeight: prepared.height,
                                      assetType: "icon", hasAlpha: true)
        XCTAssertTrue(candidate.isSquareish)
        XCTAssertEqual(CandidateRanker.confidence(for: candidate, nameSimilarityPassed: true,
                                                  homonymRisk: false, domainAgrees: true), .high)
    }

    /// §5.3 pad, never crop: a full-bleed source comes back with transparent
    /// margin rather than with its edges cut off.
    func testPaddingNeverCrops() throws {
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 100 100\">"
            + "<rect x=\"0\" y=\"0\" width=\"100\" height=\"100\" fill=\"#ff0000\"/></svg>"
        let prepared = try ImagePreparer.squarePNG(from: Data(svg.utf8))
        XCTAssertEqual(prepared.width, 512)
        XCTAssertTrue(ImageFlags.pngHasAlpha(prepared.data),
                      "an opaque full-bleed mark must gain a transparent margin")
    }

    func testUndecodableBytesThrowRatherThanBeingWritten() {
        XCTAssertThrowsError(try ImagePreparer.squarePNG(from: Data("not an image".utf8)))
        XCTAssertThrowsError(try ImagePreparer.squarePNG(from: Data()))
    }

    func testPathDataIsParsed() {
        let triangle = SVGRasterizer.parsePathData("M0 0 L10 0 L10 10 Z")
        XCTAssertFalse(triangle.isEmpty)
        XCTAssertEqual(triangle.boundingBox.width, 10, accuracy: 0.001)
        XCTAssertEqual(triangle.boundingBox.height, 10, accuracy: 0.001)

        // Relative commands and packed arc flags must not derail the scanner.
        let curved = SVGRasterizer.parsePathData("M2 2 c1 0 2 1 2 2 a2 2 0 011-1 h3 v3 z")
        XCTAssertFalse(curved.isEmpty)
    }

    /// Simple Icons puts the brand colour on the root `<svg>` and leaves the
    /// glyph's `<path>` bare.  Before the root's paint was inherited, the review
    /// card previewed FedEx purple while Contacts was written a black
    /// silhouette, and simpleicons is a high-tier source, so those marks are
    /// pre-checked.
    func testRootFillIsInheritedByBareChildren() throws {
        let svg = "<svg fill=\"#4D148C\" role=\"img\" viewBox=\"0 0 24 24\">"
            + "<title>FedEx</title><path d=\"M0 0 L24 0 L24 24 Z\"/></svg>"
        let doc = try XCTUnwrap(SVGRasterizer.parse(Data(svg.utf8)))
        let rgba = try XCTUnwrap(doc.shapes.first?.fill.components)
        XCTAssertEqual(rgba[0], CGFloat(0x4D) / 255, accuracy: 0.005)
        XCTAssertEqual(rgba[1], CGFloat(0x14) / 255, accuracy: 0.005)
        XCTAssertEqual(rgba[2], CGFloat(0x8C) / 255, accuracy: 0.005)
    }

    /// An element's own `fill` still wins over the root's, and a root
    /// `fill="none"` really does leave a bare child unpainted.
    func testElementFillOverridesTheInheritedRootFill() throws {
        let svg = "<svg fill=\"none\" viewBox=\"0 0 10 10\">"
            + "<rect x=\"0\" y=\"0\" width=\"10\" height=\"10\" fill=\"#ff0000\"/>"
            + "<rect x=\"0\" y=\"0\" width=\"4\" height=\"4\"/></svg>"
        let doc = try XCTUnwrap(SVGRasterizer.parse(Data(svg.utf8)))
        XCTAssertEqual(doc.shapes.count, 1, "the bare rect inherits fill=\"none\" and paints nothing")
        let rgba = try XCTUnwrap(doc.shapes.first?.fill.components)
        XCTAssertEqual(rgba[0], 1, accuracy: 0.005)
        XCTAssertEqual(rgba[1], 0, accuracy: 0.005)
        XCTAssertEqual(rgba[2], 0, accuracy: 0.005)
    }

    func testViewBoxlessOrEmptyMarkupIsRejected() {
        XCTAssertNil(SVGRasterizer.parse(Data("<svg><g/></svg>".utf8)))
        XCTAssertTrue(SVGRasterizer.looksLikeSVG(Data("<?xml version=\"1.0\"?><svg viewBox=\"0 0 1 1\"></svg>".utf8)))
        XCTAssertFalse(SVGRasterizer.looksLikeSVG(Data([0x89, 0x50, 0x4E, 0x47])))
    }
}

/// R11.6 — "answered, and has nothing" and "could not answer" are different
/// outcomes, and only the first may put a contact in terminal Not found.
final class SourceStatusTests: XCTestCase {

    /// The regression: every non-2xx became `.notFound`, which
    /// `MatchPipeline.match` drops without recording a `SourceFailure`.  A run
    /// where every candidate 500s then produced a result with no candidates and
    /// no retry marker — indistinguishable from a search that completed.
    func testServerErrorsAreRunFailuresAndNotFoundIsNot() {
        XCTAssertEqual(LogoSourceError.forStatus(500), .serverError(status: 500))
        XCTAssertEqual(LogoSourceError.forStatus(502), .serverError(status: 502))
        XCTAssertEqual(LogoSourceError.forStatus(503), .serverError(status: 503))
        XCTAssertTrue(LogoSourceError.forStatus(500).isRunFailure)

        // A 4xx is the provider answering, and is not a failure of the run.
        XCTAssertEqual(LogoSourceError.forStatus(404), .notFound)
        XCTAssertEqual(LogoSourceError.forStatus(403), .notFound)
        XCTAssertEqual(LogoSourceError.forStatus(400), .notFound)
        XCTAssertFalse(LogoSourceError.forStatus(404).isRunFailure)
    }

    /// A 5xx is not a rate limit, so it must not be reported as one — the
    /// review UI reads `rateLimited` to decide whether backoff is the story.
    func testServerErrorIsNotReportedAsRateLimiting() {
        XCTAssertFalse(LogoSourceError.forStatus(503).isRateLimited)
        XCTAssertTrue(LogoSourceError.rateLimited(retryAfter: nil).isRateLimited)
    }
}

/// The names `contactlogo match` writes into `.contactlogo/candidates/`.
///
/// Two contacts sharing a file means `apply` writes one contact's logo onto
/// another — the failure VISION.md's first principle exists to prevent — and
/// the stem alone did exactly that for identifiers differing only in
/// punctuation or only past its length limit.
final class CandidateFileNameTests: XCTestCase {

    /// `apply` accepts a name only when `stem(name) == name`, so a name that
    /// does not survive that round trip is silently dropped and the contact
    /// keeps no logo at all.  The composed name must satisfy it by
    /// construction, including for identifiers that end in a dot (which would
    /// otherwise join into `..`, which `stem` rewrites) and ones long enough to
    /// push the digest past the length limit.
    func testEveryNameSurvivesTheGuardApplyUses() {
        let identifiers = [
            "ABC:ABPerson",
            "1E2D3F4A-0000-4C2F-9A1E-0B7D5F2C8A11:ABPerson",
            "trailing.",
            ".leading",
            "...",
            "a..b",
            "",
            String(repeating: "x", count: 400),
            String(repeating: "x", count: 99) + "." + String(repeating: "y", count: 40),
            "同じ",
            "../../etc/passwd",
        ]
        for id in identifiers {
            let name = CandidateFileName.png(for: id)
            XCTAssertEqual(CandidateFileName.stem(name), name, "not one safe component: \(name)")
            XCTAssertLessThanOrEqual(name.count, CandidateFileName.maxLength, name)
            XCTAssertTrue(name.hasSuffix(".png"), name)
            XCTAssertFalse(name.contains("/"), name)
            XCTAssertFalse(name.contains(".."), name)
        }
    }

    /// The regression: identifiers that the stem folds together must not share
    /// a file.  Both pairs below collide on the stem alone.
    func testIdentifiersThatShareAStemDoNotShareAFile() {
        for (left, right) in [
            ("ABC:ABPerson", "ABC-ABPerson"),
            (String(repeating: "a", count: 200) + "1", String(repeating: "a", count: 200) + "2"),
        ] {
            XCTAssertEqual(CandidateFileName.stem(left), CandidateFileName.stem(right),
                           "test is not exercising a collision")
            XCTAssertNotEqual(CandidateFileName.png(for: left), CandidateFileName.png(for: right))
        }
    }

    /// `match` and `apply` are separate process invocations, so the digest has
    /// to be stable — which is why it is FNV-1a and not `hashValue`.
    func testTheDigestIsStableAndNotSwiftsSeededHash() {
        XCTAssertEqual(CandidateFileName.digest("contact"), CandidateFileName.digest("contact"))
        XCTAssertEqual(CandidateFileName.digest(""), "cbf29ce484222325", "FNV-1a offset basis")
        XCTAssertEqual(CandidateFileName.digest("a"), "af63dc4c8601ec8c", "FNV-1a of \"a\"")
        XCTAssertEqual(CandidateFileName.digest("x").count, 16)
    }

    /// The traversal guard the stem has always carried, kept under test now
    /// that the rules live in the kit rather than in the executable target.
    func testStemIsAlwaysOneSafeComponent() {
        // `..-..-etc-passwd`, leading dots stripped to `-..-etc-passwd`, then
        // the surviving `..` rewritten — three dashes, not two.
        XCTAssertEqual(CandidateFileName.stem("../../etc/passwd"), "---etc-passwd")
        XCTAssertEqual(CandidateFileName.stem(""), "contact")
        XCTAssertEqual(CandidateFileName.stem("..."), "contact")
        XCTAssertFalse(CandidateFileName.stem("/tmp/x").contains("/"))
    }
}

@MainActor
final class ManualCandidateTests: XCTestCase {
    private func isolatedSession() -> ReviewSession {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ContactLogoQueue-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return ReviewSession(queueStore: ReviewQueueStore(
            directory: dir, currentChangeToken: { Data("test".utf8) }))
    }

    /// VISION's unsure-queue promise: the user's own image becomes the top
    /// candidate, already squared and padded.
    func testManualPickBecomesTheTopCandidate() throws {
        let session = isolatedSession()
        session.results = [MatchResult(contactID: "1", contactClass: .businessCard,
                                       candidates: [], confidence: .skip, flags: [])]
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 10 10\">"
            + "<circle cx=\"5\" cy=\"5\" r=\"4\" fill=\"#0033aa\"/></svg>"
        try session.setManualCandidate(for: "1", imageData: Data(svg.utf8))

        XCTAssertEqual(session.results[0].candidates.first?.source, .manual)
        XCTAssertEqual(session.results[0].candidates.first?.pixelWidth, 512)
        XCTAssertTrue(session.results[0].candidates.first?.isSquareish == true)
        XCTAssertEqual(session.chosenIndex["1"], 0)
        XCTAssertTrue(session.selected.contains("1"))
        XCTAssertEqual(session.results[0].candidates.first?.imageURL.scheme, "data")
    }

    func testUnusableManualBytesThrowAndChangeNothing() {
        let session = isolatedSession()
        session.results = [MatchResult(contactID: "1", contactClass: .businessCard,
                                       candidates: [], confidence: .skip, flags: [])]
        XCTAssertThrowsError(try session.setManualCandidate(for: "1", imageData: Data("nope".utf8)))
        XCTAssertTrue(session.results[0].candidates.isEmpty)
        XCTAssertFalse(session.selected.contains("1"))
    }

    func testUndoWithNoBatchIsReportedNotSilent() async {
        let session = isolatedSession()
        session.lastBatchID = nil
        await session.undoLast()
        XCTAssertEqual(session.lastError, ReviewSessionError.noBatchToUndo)
    }
}

@MainActor
final class RetryMatchTests: XCTestCase {
    struct HitSource: LogoSource {
        let kind = SourceKind.simpleIcons
        func candidates(forBrandName name: String) async throws -> [LogoCandidate] {
            [LogoCandidate(source: .simpleIcons,
                           imageURL: URL(string: "https://cdn.example.com/x.png")!,
                           pixelWidth: 400, pixelHeight: 400, assetType: "icon", hasAlpha: true)]
        }
        func candidates(forDomain domain: String) async throws -> [LogoCandidate] {
            try await candidates(forBrandName: domain)
        }
    }

    private func retryableResult(id: String = "1") -> MatchResult {
        MatchResult(
            contactID: id, contactClass: .businessCard, candidates: [],
            confidence: .skip, flags: ["source-error"],
            sourceErrors: [SourceFailure(source: .wikimedia, reason: "rate limited", rateLimited: true)]
        )
    }

    func testNeedsRetryStaysInsideNotFound() {
        let session = ReviewSession()
        let retry = retryableResult()
        let miss = MatchResult(contactID: "2", contactClass: .businessCard,
                               candidates: [], confidence: .skip)
        session.results = [retry, miss]
        XCTAssertEqual(session.notFound.map(\.contactID), ["1", "2"])
        XCTAssertEqual(session.needsRetry.map(\.contactID), ["1"])
        XCTAssertEqual(session.needsRetry[0].exhaustedLabel, nil)
        XCTAssertEqual(session.notFound[1].exhaustedLabel, "No logo found")
    }

    /// CONTACTLOGO-V — buckets are cached, so they must track every kind of
    /// `results` mutation (replace, element assignment, in-place edit).
    func testCachedBucketsTrackResultsMutations() {
        let session = ReviewSession()
        let high = MatchResult(contactID: "h", contactClass: .businessCard, candidates: [], confidence: .high)
        let medium = MatchResult(contactID: "m", contactClass: .businessCard, candidates: [], confidence: .medium)
        let low = MatchResult(contactID: "l", contactClass: .businessCard, candidates: [], confidence: .low)
        session.results = [high, medium, low, retryableResult(id: "r")]
        XCTAssertEqual(session.autoAccepted.map(\.contactID), ["h"])
        XCTAssertEqual(session.needsReview.map(\.contactID), ["m", "l"])
        XCTAssertEqual(session.notFound.map(\.contactID), ["r"])
        XCTAssertEqual(session.needsRetry.map(\.contactID), ["r"])

        session.results[1] = MatchResult(contactID: "m", contactClass: .businessCard, candidates: [], confidence: .high)
        XCTAssertEqual(session.autoAccepted.map(\.contactID), ["h", "m"])
        XCTAssertEqual(session.needsReview.map(\.contactID), ["l"])

        session.results[3].sourceErrors = []
        XCTAssertTrue(session.needsRetry.isEmpty)
        XCTAssertEqual(session.notFound.map(\.contactID), ["r"])

        session.results = []
        XCTAssertTrue(session.autoAccepted.isEmpty && session.needsReview.isEmpty && session.notFound.isEmpty)
    }

    func testRetryMatchReplacesTheRow() async {
        let session = ReviewSession()
        session.results = [retryableResult()]
        session.rememberIdentity(ContactIdentity(id: "1", displayName: "FedEx"))
        session.pipelineForTesting = MatchPipeline(sources: [HitSource()], fetchImage: { _ in Data() })

        await session.retryMatch(for: "1")

        XCTAssertFalse(session.results[0].isRetryable)
        XCTAssertTrue(session.needsRetry.isEmpty)
        XCTAssertFalse(session.results[0].candidates.isEmpty)
        XCTAssertEqual(session.results[0].candidates.first?.source, .simpleIcons)
        XCTAssertTrue(session.retryingIDs.isEmpty)
    }

    func testRetryWithoutAnIdentityIsANoOp() async {
        let session = ReviewSession()
        session.results = [retryableResult()]
        session.pipelineForTesting = MatchPipeline(sources: [HitSource()], fetchImage: { _ in Data() })
        await session.retryMatch(for: "1")
        XCTAssertTrue(session.results[0].isRetryable)
        XCTAssertTrue(session.results[0].candidates.isEmpty)
    }
}

final class AffiliatedContactTests: XCTestCase {
    let pipeline = MatchPipeline(sources: [], fetchImage: { _ in Data() })

    func testPurePersonalContactHasNoAffiliation() {
        let alice = ContactIdentity(id: "1", displayName: "Alice Smith", givenName: "Alice", familyName: "Smith",
                                    emailDomains: ["gmail.com"])
        XCTAssertNil(pipeline.affiliation(for: alice))
    }

    func testPersonWithOrganizationHasAffiliation() {
        let tim = ContactIdentity(id: "2", displayName: "Tim Cook", givenName: "Tim", familyName: "Cook",
                                  organization: "Apple")
        let aff = pipeline.affiliation(for: tim)
        XCTAssertNotNil(aff)
        XCTAssertEqual(aff?.brandName, "Apple")
        XCTAssertEqual(aff?.domain, "apple.com")
    }

    func testPersonWithWorkEmailHasAffiliation() {
        let john = ContactIdentity(id: "3", displayName: "John Doe", givenName: "John", familyName: "Doe",
                                   emailDomains: ["stripe.com"])
        let aff = pipeline.affiliation(for: john)
        XCTAssertNotNil(aff)
        XCTAssertEqual(aff?.domain, "stripe.com")
        XCTAssertEqual(aff?.brandName, "Stripe")
    }

    func testPersonWithBrandTailHasAffiliation() {
        let maya = ContactIdentity(id: "4", displayName: "Maya Chen - Root Insurance", givenName: "Maya", familyName: "Chen")
        let aff = pipeline.affiliation(for: maya)
        XCTAssertNotNil(aff)
        XCTAssertEqual(aff?.brandName, "Root Insurance")
    }

    func testLoneFirmNameIsAffiliatedToItself() {
        // 2026-09-20 audit: a lone-name business contact is its own
        // affiliation.  Without this, classifying as a business but then
        // failing to match leaves the row invisible — the bug that made
        // iOS report "only 25 of 15k contacts" for lone-name businesses.
        let target = ContactIdentity(id: "5", displayName: "Target", givenName: "Target")
        let aff = pipeline.affiliation(for: target)
        XCTAssertNotNil(aff)
        XCTAssertEqual(aff?.brandName, "Target")
        XCTAssertEqual(aff?.domain, "target.com")
    }

    func testLoneFirmNameNotInCatalogGetsGuessedDomain() {
        let plumbing = ContactIdentity(id: "10", displayName: "Joe's Plumbing", givenName: "Joe's Plumbing")
        let aff = pipeline.affiliation(for: plumbing)
        XCTAssertNotNil(aff)
        XCTAssertEqual(aff?.brandName, "Joe's Plumbing")
        XCTAssertEqual(aff?.domain, "joesplumbing.com")
    }

    func testLoneFirmNameWithFreemailStillCatalogWins() {
        // The old behavior blocked lone-firm-name inference for any contact
        // with a consumer email — the dominant "only 25" failure mode.
        let walgreens = ContactIdentity(id: "11", displayName: "Walgreens",
                                        givenName: "Walgreens",
                                        emailDomains: ["gmail.com"])
        let aff = pipeline.affiliation(for: walgreens)
        XCTAssertNotNil(aff)
        XCTAssertEqual(aff?.domain, "walgreens.com")
    }

    func testLimitedAccessStateEquatableAndSendable() {
        // 2026-09-21 follow-up — the new diagnostic state must be a
        // regular value type so the iOS UI can pattern-match on it.
        let a: LimitedAccessState = .open
        let b: LimitedAccessState = .open
        let c: LimitedAccessState = .definite
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
        let d: LimitedAccessState = .heuristic(25)
        let e: LimitedAccessState = .heuristic(25)
        let f: LimitedAccessState = .heuristic(15000)
        XCTAssertEqual(d, e)
        XCTAssertNotEqual(d, f)
    }

    func testSampleDroppedContactEquality() {
        // 2026-09-21 follow-up — the published sampleDroppedContacts must
        // be a regular value type so the iOS list can use the id-based
        // diff.  Two identical 'John Smith / no org' rows must NOT
        // collapse into one — distinct contactID keeps them distinct.
        let a = ReviewSession.SampleDroppedContact(
            contactID: "1",
            displayName: "Maya Chen", reason: "Person with no org",
            givenName: "Maya", familyName: "Chen", organization: nil
        )
        let b = ReviewSession.SampleDroppedContact(
            contactID: "1",
            displayName: "Maya Chen", reason: "Person with no org",
            givenName: "Maya", familyName: "Chen", organization: nil
        )
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.id, "1")
        let c = ReviewSession.SampleDroppedContact(
            contactID: "2",
            displayName: "Maya Chen", reason: "Person with no org",
            givenName: "Maya", familyName: "Chen", organization: nil
        )
        XCTAssertNotEqual(a, c, "duplicate display fields with distinct contactID must remain distinct")
    }

    func testPersonWithUnresolvableOrganizationFallsBackToOrgName() {
        // 2026-09-24: an iOS scan found 22 targets in 15k+ contacts.  A
        // business saved under a person's name with an org and only a phone
        // number was counted as a protected person and never reached Review.
        let mike = ContactIdentity(id: "20", displayName: "Mike Johnson", givenName: "Mike", familyName: "Johnson",
                                   organization: "Gulf Coast Roofing", phoneNumbers: ["+17135550100"])
        let aff = pipeline.affiliation(for: mike)
        XCTAssertNotNil(aff)
        XCTAssertEqual(aff?.brandName, "Gulf Coast Roofing")
        XCTAssertNil(aff?.domain, "no domain is guessed for an org-name-only affiliation")
    }

    func testLocalBusinessOrgWithPlaceWordStillFallsBack() {
        // `isRoleOrPlace` rejects any org with a single geo word ("Houston"),
        // which dropped most local businesses.  The fallback does not.
        let dana = ContactIdentity(id: "21", displayName: "Dana Lee", givenName: "Dana", familyName: "Lee",
                                   organization: "Houston Roofing", emailDomains: ["gmail.com"])
        let aff = pipeline.affiliation(for: dana)
        XCTAssertNotNil(aff)
        XCTAssertNil(aff?.domain)
    }

    func testOrgMadeOnlyOfRoleOrPlaceWordsIsNotAnAffiliation() {
        let a = ContactIdentity(id: "22", displayName: "Pat Kim", givenName: "Pat", familyName: "Kim",
                                organization: "Houston")
        XCTAssertNil(pipeline.affiliation(for: a))
        let b = ContactIdentity(id: "23", displayName: "Sam Ortiz", givenName: "Sam", familyName: "Ortiz",
                                organization: "Sales Manager")
        XCTAssertNil(pipeline.affiliation(for: b))
    }

    func testOrgNameOnlyAffiliationWithNoLogoStaysVisibleAsNotFound() async {
        let mike = ContactIdentity(id: "24", displayName: "Mike Johnson", givenName: "Mike", familyName: "Johnson",
                                   organization: "Gulf Coast Roofing", phoneNumbers: ["+17135550100"])
        let res = await pipeline.matchAffiliated(mike)
        XCTAssertNotNil(res, "an affiliated contact with no logo must not vanish from every tab")
        XCTAssertEqual(res?.confidence, .skip)
        XCTAssertEqual(res?.flags.contains("affiliated"), true)
        XCTAssertEqual(res?.flags.contains("org-name-only"), true)
    }

    @MainActor
    func testScanFailureSurfacesError() async {
        struct ThrowingProvider: ContactsProvider {
            struct Boom: Error {}
            func requestAccess() async throws -> Bool { true }
            func fetchCandidates() async throws -> [ContactIdentity] { throw Boom() }
            func imageData(forContactID id: String) async throws -> Data? { nil }
            func setImage(_ data: Data, forContactID id: String) async throws {}
            func removeImage(forContactID id: String) async throws {}
        }
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = ReviewQueueStore(directory: tempDir, currentChangeToken: { nil })
        let session = ReviewSession(queueStore: store)
        session.contactsProviderForTesting = ThrowingProvider()
        session.pipelineForTesting = MatchPipeline(sources: [], fetchImage: { _ in Data() })
        let completed = await session.scanAndMatch()
        XCTAssertFalse(completed)
        XCTAssertEqual(session.stage, .idle)
        guard case .scanFailed = session.lastError else {
            return XCTFail("a thrown scan must set lastError, got \(String(describing: session.lastError))")
        }
    }

    func testRoleOrTitleInOrganizationIsNotAnAffiliation() {
        let director = ContactIdentity(id: "6", displayName: "Jane Doe", givenName: "Jane", familyName: "Doe",
                                       organization: "Director")
        XCTAssertNil(pipeline.affiliation(for: director))

        let treasurer = ContactIdentity(id: "7", displayName: "Bob Smith", givenName: "Bob", familyName: "Smith",
                                        organization: "Hsa PTO - Asst Treasurer")
        XCTAssertNil(pipeline.affiliation(for: treasurer))
    }

    func testPersonWithOrganizationDoesNotAdoptUnrelatedPersonalWebsite() {
        let employee = ContactIdentity(id: "8", displayName: "Alex Rivera", givenName: "Alex", familyName: "Rivera",
                                       organization: "Apple",
                                       websiteHosts: ["consultant.example", "alexrivera.blog"])
        let aff = pipeline.affiliation(for: employee)
        XCTAssertNotNil(aff)
        XCTAssertEqual(aff?.brandName, "Apple")
        XCTAssertEqual(aff?.domain, "apple.com")
    }

    func testPersonWithCatalogOrganizationContainingGeoTokenResolves() {
        let engineer = ContactIdentity(id: "11", displayName: "David Clark", givenName: "David", familyName: "Clark",
                                       organization: "Texas Instruments")
        let aff = pipeline.affiliation(for: engineer)
        XCTAssertNotNil(aff)
        XCTAssertEqual(aff?.brandName, "Texas Instruments")
        XCTAssertEqual(aff?.domain, "ti.com")
    }

    @MainActor
    func testPersonWithExistingPhotoIsUnconditionallyProtected() async {
        let personWithHeadshot = ContactIdentity(id: "99", displayName: "Sarah Connor", givenName: "Sarah", familyName: "Connor",
                                                 organization: "Apple", hasImage: true)
        struct MockProvider: ContactsProvider {
            let contacts: [ContactIdentity]
            func requestAccess() async throws -> Bool { true }
            func fetchCandidates() async throws -> [ContactIdentity] { contacts }
            func fetchCandidate(id: String) async -> ContactIdentity? { contacts.first(where: { $0.id == id }) }
            func imageData(forContactID id: String) async throws -> Data? { nil }
            func setImage(_ data: Data, forContactID id: String) async throws {}
            func removeImage(forContactID id: String) async throws {}
        }
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = ReviewQueueStore(directory: tempDir, currentChangeToken: { nil })
        let session = ReviewSession(queueStore: store)
        session.contactsProviderForTesting = MockProvider(contacts: [personWithHeadshot])
        session.pipelineForTesting = MatchPipeline(sources: [], fetchImage: { _ in Data() })
        await session.scanAndMatch()
        XCTAssertEqual(session.protectedPersonCount, 1)
        XCTAssertEqual(session.affiliatedTargetsCount, 0)
        XCTAssertEqual(session.results.count, 0)
    }

    func testAffiliatedMatchWithTransientErrorsPreservesRetryability() async {
        struct FailingSource: LogoSource {
            let kind: SourceKind = .wikimedia
            func candidates(forBrandName name: String) async throws -> [LogoCandidate] {
                throw LogoSourceError.rateLimited(retryAfter: nil)
            }
            func candidates(forDomain domain: String) async throws -> [LogoCandidate] {
                throw LogoSourceError.rateLimited(retryAfter: nil)
            }
        }
        let failingPipeline = MatchPipeline(sources: [FailingSource()], fetchImage: { _ in Data() })
        let tim = ContactIdentity(id: "9", displayName: "Tim Cook", givenName: "Tim", familyName: "Cook",
                                  organization: "Apple")
        let res = await failingPipeline.matchAffiliated(tim)
        XCTAssertNotNil(res)
        XCTAssertTrue(res?.candidates.isEmpty ?? false)
        XCTAssertEqual(res?.sourceErrors.count, 1)
        XCTAssertTrue(res?.flags.contains("affiliated") ?? false)
        XCTAssertTrue(res?.flags.contains("opt-in-review") ?? false)
    }

    @MainActor
    func testPersistedReviewQueueSavesAndRestoresScanCounts() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = ReviewQueueStore(directory: tempDir, currentChangeToken: { Data([1, 2, 3]) })
        let session = ReviewSession(queueStore: store)
        session.results = [
            MatchResult(contactID: "10", contactClass: .businessCard,
                        candidates: [LogoCandidate(source: .simpleIcons, imageURL: URL(string: "https://example.com/logo.png")!, pixelWidth: 128, pixelHeight: 128, assetType: "icon", hasAlpha: true)],
                        confidence: .high)
        ]
        session.totalScannedCount = 7412
        session.protectedPersonCount = 7120
        session.businessTargetsCount = 200
        session.affiliatedTargetsCount = 92
        XCTAssertTrue(session.persistReviewQueue())

        let restoredSession = ReviewSession(queueStore: store)
        XCTAssertEqual(restoredSession.totalScannedCount, 7412)
        XCTAssertEqual(restoredSession.protectedPersonCount, 7120)
        XCTAssertEqual(restoredSession.businessTargetsCount, 200)
        XCTAssertEqual(restoredSession.affiliatedTargetsCount, 92)
    }

    @MainActor
    func testPersistedReviewQueueSavesAndRestoresDroppedSamples() throws {
        // PR #102 review — a restored background scan must keep the
        // Diagnostic screen's dropped-contact sample.
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = ReviewQueueStore(directory: tempDir, currentChangeToken: { Data([4, 5, 6]) })
        let session = ReviewSession(queueStore: store)
        session.results = [
            MatchResult(contactID: "10", contactClass: .businessCard,
                        candidates: [LogoCandidate(source: .simpleIcons, imageURL: URL(string: "https://example.com/logo.png")!, pixelWidth: 128, pixelHeight: 128, assetType: "icon", hasAlpha: true)],
                        confidence: .high)
        ]
        let samples = [
            ReviewSession.SampleDroppedContact(contactID: "a", displayName: "John Smith",
                                               reason: "Person with no org / work email / brand-tail",
                                               givenName: "John", familyName: "Smith", organization: nil),
            ReviewSession.SampleDroppedContact(contactID: "b", displayName: "Front Desk - Hospital",
                                               reason: "Generic non-brand name (e.g. Hospital, Gift Card, printer)",
                                               givenName: nil, familyName: nil, organization: nil)
        ]
        session.sampleDroppedContacts = samples
        XCTAssertTrue(session.persistReviewQueue())
        XCTAssertEqual(try store.load()?.sampleDroppedContacts, samples)

        let restoredSession = ReviewSession(queueStore: store)
        XCTAssertEqual(restoredSession.sampleDroppedContacts, samples)
    }

    func testPersistedReviewQueueWithoutDroppedSamplesStillDecodes() throws {
        // Older snapshots have no sampleDroppedContacts key.
        let json = #"{"schemaVersion":2,"scannedAt":"2026-09-20T00:00:00Z","results":[],"selected":[],"chosenIndex":{},"names":{}}"#
        let decoded = try ReviewQueueStore.makeDecoder().decode(PersistedReviewQueue.self, from: Data(json.utf8))
        XCTAssertNil(decoded.sampleDroppedContacts)
    }

    @MainActor
    func testNonBrandContactsAppearInDroppedSamples() async {
        // PR #102 review — .nonBrand contacts were dropped silently, never
        // reaching the Diagnostic sample.
        struct MockProvider: ContactsProvider {
            let contacts: [ContactIdentity]
            func requestAccess() async throws -> Bool { true }
            func fetchCandidates() async throws -> [ContactIdentity] { contacts }
            func fetchCandidate(id: String) async -> ContactIdentity? { contacts.first(where: { $0.id == id }) }
            func imageData(forContactID id: String) async throws -> Data? { nil }
            func setImage(_ data: Data, forContactID id: String) async throws {}
            func removeImage(forContactID id: String) async throws {}
        }
        let hospital = ContactIdentity(id: "h1", displayName: "Front Desk - Hospital")
        XCTAssertEqual(pipeline.classify(hospital), .nonBrand)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = ReviewQueueStore(directory: tempDir, currentChangeToken: { nil })
        let session = ReviewSession(queueStore: store)
        session.contactsProviderForTesting = MockProvider(contacts: [hospital])
        session.pipelineForTesting = MatchPipeline(sources: [], fetchImage: { _ in Data() })
        await session.scanAndMatch()
        XCTAssertEqual(session.sampleDroppedContacts.map(\.contactID), ["h1"])
        XCTAssertTrue(session.sampleDroppedContacts.first?.reason.contains("non-brand") ?? false)
    }

    // MARK: - 2026-09-27 full-access small address book

    /// Reports a fixed diagnosis and visible count so the session's mapping
    /// from authorization state to UI-facing flags can be exercised without
    /// a real address book.
    private struct DiagnosingProvider: ContactsProvider {
        let state: LimitedAccessState
        let visible: Int
        func requestAccess() async throws -> Bool { true }
        func fetchCandidates() async throws -> [ContactIdentity] { [] }
        func fetchCandidate(id: String) async -> ContactIdentity? { nil }
        func imageData(forContactID id: String) async throws -> Data? { nil }
        func setImage(_ data: Data, forContactID id: String) async throws {}
        func removeImage(forContactID id: String) async throws {}
        func limitedAccessDiagnosis() async -> LimitedAccessState { state }
        func visibleContactCount() async -> Int { visible }
    }

    @MainActor
    private func scannedSession(_ state: LimitedAccessState, _ visible: Int) async -> ReviewSession {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = ReviewQueueStore(directory: tempDir, currentChangeToken: { nil })
        let session = ReviewSession(queueStore: store)
        session.contactsProviderForTesting = DiagnosingProvider(state: state, visible: visible)
        session.pipelineForTesting = MatchPipeline(sources: [], fetchImage: { _ in Data() })
        await session.scanAndMatch()
        return session
    }

    func testOnlyDefiniteCountsAsAGenuineLimitedGrant() {
        // The whole point of the 2026-09-27 fix: only a proven `.limited`
        // grant justifies telling the user to switch to All Contacts.
        // `.heuristic` is unproven and `.fullAccessSmallDatabase` is
        // actively disproven, so neither may claim that fix applies.
        XCTAssertTrue(LimitedAccessState.definite.isGenuineLimitedGrant)
        XCTAssertFalse(LimitedAccessState.fullAccessSmallDatabase(22).isGenuineLimitedGrant)
        XCTAssertFalse(LimitedAccessState.heuristic(22).isGenuineLimitedGrant)
        XCTAssertFalse(LimitedAccessState.open.isGenuineLimitedGrant)
        XCTAssertFalse(LimitedAccessState.denied.isGenuineLimitedGrant)
        XCTAssertFalse(LimitedAccessState.restricted.isGenuineLimitedGrant)
    }

    func testFullAccessSmallDatabaseStateIsDistinctAndCarriesItsCount() {
        // Regression: the old code reported this situation as
        // `.heuristic(22)`, which the UI rendered as a limited grant and
        // "fixed" with a Settings toggle that cannot change anything.
        let small: LimitedAccessState = .fullAccessSmallDatabase(22)
        XCTAssertEqual(small, .fullAccessSmallDatabase(22))
        XCTAssertNotEqual(small, .fullAccessSmallDatabase(25))
        XCTAssertNotEqual(small, .heuristic(22))
        XCTAssertNotEqual(small, .definite)
    }

    @MainActor
    func testFullAccessSmallDatabaseIsNotFlaggedAsALimitedGrant() async {
        // 2026-09-27 — the exact state the owner was stuck in: iOS reports
        // FULL access and the device database holds 22 entries.  Flagging
        // this as a limited grant is what produced the dead-end "still only
        // 22" loop, so the boolean must stay false here.
        let session = await scannedSession(.fullAccessSmallDatabase(22), 22)
        XCTAssertEqual(session.limitedAccessState, .fullAccessSmallDatabase(22))
        XCTAssertFalse(session.limitedAccessGranted)
        XCTAssertEqual(session.visibleContactCount, 22)
    }

    @MainActor
    func testDefiniteLimitedGrantStillSetsTheBoolean() async {
        // The inverse guard, so the fix cannot regress the case that really
        // is a limited grant and really is fixed by All Contacts.
        let session = await scannedSession(.definite, 22)
        XCTAssertEqual(session.limitedAccessState, .definite)
        XCTAssertTrue(session.limitedAccessGranted)
    }

    @MainActor
    func testHeuristicLimitedGrantStillSetsTheBoolean() async {
        // Pre-iOS 18 has no `.limited` signal, so the heuristic keeps its
        // existing meaning and its existing copy.
        let session = await scannedSession(.heuristic(22), 22)
        XCTAssertEqual(session.limitedAccessState, .heuristic(22))
        XCTAssertTrue(session.limitedAccessGranted)
    }
}
#endif
