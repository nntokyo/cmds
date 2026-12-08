import Foundation

// JSON-LD structured data checked the way Google Search documents it (#552), part of the SEO check (WebDevTools.swift).
// Only what Google's pages state as required or recommended; Google's Rich Results Test has the final word.
//
// General rules: https://developers.google.com/search/docs/appearance/structured-data/sd-policies (required properties:
// "Items that are missing required properties are not eligible for rich results"; recommended ones improve the result;
// image URLs must be crawlable) and https://developers.google.com/search/docs/appearance/structured-data/intro-structured-data
// (JSON-LD recommended, schema.org vocabulary). The types with a rich result:
// https://developers.google.com/search/docs/appearance/structured-data/search-gallery. Retired features:
// https://developers.google.com/search/updates (sitelinks search box 2024-11-29, How-to 2023-09, special announcements
// 2025-09-09, FAQ 2026-05-07; Dataset only used by Dataset Search since 2025-11-05).
//
// Page data is untrusted: blocks over `maxBlockCharacters` or nested deeper than `maxDepth` are not parsed, and the
// walk stops after `maxNodes` objects and `maxItems` items. Nothing is evaluated.

/// One JSON-LD item (a top-level object, a `@graph` member, or a rich-result type nested in one) and what is wrong with it.
public struct StructuredDataItem: Equatable, Sendable {
    /// Its `@type`s (empty: none).
    public var types: [String]
    /// 1-based number of the `<script type="application/ld+json">` block.
    public var block: Int
    public var problems: [StructuredDataProblem]

    public init(types: [String], block: Int, problems: [StructuredDataProblem]) {
        self.types = types
        self.block = block
        self.problems = problems
    }

    /// The worst of its problems (`pass` without any).
    public var status: SEOCheck.Status { problems.map(\.status).min() ?? .pass }
}

/// A feature Google Search no longer shows (https://developers.google.com/search/updates).
public enum RetiredRichResult: String, Equatable, Sendable {
    /// FAQPage: limited to well-known government and health sites in 2023, not shown since 2026-05-07.
    case faq
    /// HowTo: not shown since 2023-09.
    case howTo
    /// WebSite `potentialAction` SearchAction: removed 2024-11-29.
    case sitelinksSearchBox
    /// SpecialAnnouncement: removed 2025-09-09.
    case specialAnnouncement
}

public enum StructuredDataProblem: Equatable, Sendable {
    /// No `@context` (the item is not schema.org).
    case contextMissing
    /// A `@context` other than schema.org (http or https).
    case contextWrong(String)
    case typeMissing
    /// Google-required properties missing; alternatives as `a / b`.
    case requiredMissing([String])
    /// Google-recommended properties missing.
    case recommendedMissing([String])
    /// Required for merchant listings (not for product snippets).
    case merchantListingMissing([String])
    /// BreadcrumbList with fewer than two ListItems.
    case tooFewBreadcrumbs(Int)
    case relativeURL(property: String, value: String)
    /// Not an ISO 8601 date, date-time or (`duration`) duration.
    case notISO8601(property: String, value: String)
    /// A date-time without a time zone where Google recommends one.
    case noTimeZone(property: String)
    /// A date in the past where Google hides the result then (`priceValidUntil`).
    case pastDate(property: String, value: String)
    /// A text outside the length Google asks for.
    case length(property: String, characters: Int, range: ClosedRange<Int>)
    /// `itemReviewed` of a type review snippets do not support.
    case unsupportedItemReviewed(String)
    case retired(RetiredRichResult)
    /// Dataset: used by Dataset Search, not Google Search.
    case datasetSearchOnly
    /// A type Google Search shows no rich result for (fine to keep).
    case noRichResult
    /// The block was too large or too deeply nested to check.
    case blockSkipped

    public var status: SEOCheck.Status {
        switch self {
        case .contextMissing, .contextWrong, .typeMissing, .requiredMissing, .tooFewBreadcrumbs: .fail
        case .recommendedMissing, .relativeURL, .notISO8601, .noTimeZone, .pastDate, .length, .unsupportedItemReviewed,
             .retired: .warn
        case .merchantListingMissing, .datasetSearchOnly, .noRichResult, .blockSkipped: .info
        }
    }

    /// Property names for a message: the first six, then `+N`.
    public static func names(_ names: [String]) -> String {
        names.prefix(6).joined(separator: ", ") + (names.count > 6 ? " +\(names.count - 6)" : "")
    }
}

public enum StructuredDataAudit {
    /// The page script sends at most this many blocks; longer ones as null (not checked).
    public static let maxBlocks = 20
    public static let maxBlockCharacters = 200_000
    static let maxDepth = 32
    static let maxNodes = 5000
    static let maxItems = 100
    /// Problems kept per item.
    static let maxProblems = 8

    // MARK: Types

    static let articleTypes: Set = ["Article", "NewsArticle", "BlogPosting"]
    static let softwareTypes: Set = ["SoftwareApplication", "MobileApplication", "WebApplication"]
    /// schema.org Event and its subtypes.
    static let eventTypes: Set = ["Event", "BusinessEvent", "ChildrensEvent", "ComedyEvent", "CourseInstance", "DanceEvent",
                                  "DeliveryEvent", "EducationEvent", "EventSeries", "ExhibitionEvent", "Festival", "FoodEvent",
                                  "Hackathon", "LiteraryEvent", "MusicEvent", "PublicationEvent", "SaleEvent", "ScreeningEvent",
                                  "SocialEvent", "SportsEvent", "TheaterEvent", "VisualArtsEvent"]
    /// schema.org LocalBusiness and its common subtypes (Google: "Use the most specific LocalBusiness sub-type possible").
    static let localBusinessTypes: Set = [
        "LocalBusiness", "AnimalShelter", "ArchiveOrganization", "AutomotiveBusiness", "AutoDealer", "AutoRepair",
        "ChildCare", "Dentist", "DryCleaningOrLaundry", "EmergencyService", "EmploymentAgency", "EntertainmentBusiness",
        "FinancialService", "BankOrCreditUnion", "FoodEstablishment", "Bakery", "BarOrPub", "Brewery", "CafeOrCoffeeShop",
        "FastFoodRestaurant", "IceCreamShop", "Restaurant", "Winery", "GovernmentOffice", "HealthAndBeautyBusiness",
        "BeautySalon", "DaySpa", "HairSalon", "HealthClub", "NailSalon", "HomeAndConstructionBusiness", "Electrician",
        "GeneralContractor", "HVACBusiness", "Locksmith", "MovingCompany", "Plumber", "RoofingContractor",
        "InternetCafe", "LegalService", "Attorney", "Notary", "Library", "LodgingBusiness", "BedAndBreakfast",
        "Campground", "Hostel", "Hotel", "Motel", "Resort", "MedicalBusiness", "MedicalClinic", "Optician", "Pharmacy",
        "Physician", "ProfessionalService", "RadioStation", "RealEstateAgent", "RecyclingCenter", "SelfStorage",
        "ShoppingCenter", "SportsActivityLocation", "ExerciseGym", "GolfCourse", "SkiResort", "StadiumOrArena",
        "Store", "AutoPartsStore", "BikeStore", "BookStore", "ClothingStore", "ComputerStore", "ConvenienceStore",
        "DepartmentStore", "ElectronicsStore", "Florist", "FurnitureStore", "GardenStore", "GroceryStore",
        "HardwareStore", "HobbyShop", "HomeGoodsStore", "JewelryStore", "LiquorStore", "MensClothingStore",
        "MobilePhoneStore", "MovieRentalStore", "MusicStore", "OfficeEquipmentStore", "OutletStore", "PawnShop",
        "PetStore", "ShoeStore", "SportingGoodsStore", "TireShop", "ToyStore", "WholesaleStore",
        "TelevisionStation", "TouristInformationCenter", "TravelAgency",
    ]
    static let organizationTypes: Set = ["Organization", "Corporation", "OnlineStore", "OnlineBusiness", "NGO",
                                         "NewsMediaOrganization", "EducationalOrganization", "CollegeOrUniversity",
                                         "GovernmentOrganization", "MedicalOrganization", "SportsOrganization",
                                         "Airline", "Consortium", "LibrarySystem", "PerformingGroup", "ResearchOrganization",
                                         "WorkersUnion", "FundingScheme", "Cooperative", "PoliticalParty", "SearchRescueOrganization"]
    /// Types of the search gallery this check does not look into (no rules here, no note either).
    static let otherGalleryTypes: Set = [
        "ImageObject", "ProfilePage", "DiscussionForumPosting", "SocialMediaPosting", "QAPage", "Quiz", "Course",
        "ItemList", "Movie", "ClaimReview", "Book", "EmployerAggregateRating", "VacationRental", "MathSolver",
        "LearningResource", "ProductGroup", "MerchantReturnPolicy", "MemberProgram", "Car", "Vehicle", "Clip",
        "BroadcastEvent", "SeekToAction",
    ]
    /// Review snippet: the types `itemReviewed` may be
    /// (https://developers.google.com/search/docs/appearance/structured-data/review-snippet).
    /// With their schema.org subtypes.
    static let reviewableTypes = Set(["Book", "Course", "CreativeWorkSeason", "CreativeWorkSeries", "Episode", "Event", "Game",
                                      "HowTo", "LocalBusiness", "MediaObject", "Movie", "MusicPlaylist", "MusicRecording",
                                      "Organization", "Product", "Recipe", "SoftwareApplication"])
        .union(eventTypes).union(localBusinessTypes).union(organizationTypes).union(softwareTypes)
        .union(["VideoObject", "AudioObject", "ImageObject", "VideoGame", "TVSeries", "TVSeason", "TVEpisode", "Car",
                "Vehicle", "ProductModel", "IndividualProduct"])

    /// Types checked as items of their own wherever they are nested (other types only at the top or in `@graph`).
    static let richTypes: Set = articleTypes.union(softwareTypes).union(eventTypes).union(localBusinessTypes)
        .union(["BreadcrumbList", "Product", "VideoObject", "Recipe", "JobPosting", "Dataset", "FAQPage", "HowTo",
                "SpecialAnnouncement"])
    /// Properties whose nested items the parent's rules check (a nested Organization or Review is not an item).
    static let ownedProperties: Set = ["offers", "review", "reviews", "aggregateRating", "author", "creator", "publisher",
                                       "itemReviewed", "hiringOrganization", "location", "organizer", "performer", "brand",
                                       "itemListElement", "department", "subOrganization", "parentOrganization",
                                       "provider", "seller", "sourceOrganization", "isPartOf", "about"]

    static let urlProperties: Set = ["url", "image", "logo", "thumbnailUrl", "contentUrl", "embedUrl", "sameAs", "item"]
    static let dateProperties: Set = ["datePublished", "dateModified", "uploadDate", "startDate", "endDate", "datePosted",
                                      "validThrough", "validFrom", "priceValidUntil", "expires", "previousStartDate"]
    static let durationProperties: Set = ["duration", "cookTime", "prepTime", "totalTime"]

    // MARK: Entry

    /// Checks the page's JSON-LD blocks (`nil`: a block too large to be sent). Blocks that are not JSON are skipped (the
    /// page script counts them). `now`: for dates in the past.
    public static func items(blocks: [String?], now: Date = Date()) -> [StructuredDataItem] {
        var walker = Walker(now: now)
        for (index, block) in blocks.prefix(maxBlocks).enumerated() {
            guard let block, block.utf16.count <= maxBlockCharacters, nestingDepth(block) <= maxDepth else {
                walker.items.append(StructuredDataItem(types: [], block: index + 1, problems: [.blockSkipped]))
                continue
            }
            guard let value = try? JSONSerialization.jsonObject(with: Data(block.utf8), options: [.fragmentsAllowed]) else { continue }
            walker.block = index + 1
            walker.top(value, context: nil)
        }
        return walker.items
    }

    /// The deepest nesting of `[` and `{` outside strings (checked before parsing).
    static func nestingDepth(_ text: String) -> Int {
        var depth = 0, deepest = 0, inString = false, escaped = false
        for byte in text.utf8 {
            if inString {
                if escaped {
                    escaped = false
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == UInt8(ascii: "\"") {
                    inString = false
                }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): inString = true
            case UInt8(ascii: "["), UInt8(ascii: "{"): depth += 1; deepest = max(deepest, depth)
            case UInt8(ascii: "]"), UInt8(ascii: "}"): depth -= 1
            default: break
            }
        }
        return deepest
    }

    /// `https://schema.org` or `http://schema.org` (with or without `/`), also in an array or as `@vocab`.
    static func isSchemaOrg(_ context: Any) -> Bool {
        if let text = context as? String {
            var value = text.trimmingCharacters(in: .whitespaces).lowercased()
            while value.hasSuffix("/") { value.removeLast() }
            return ["https://schema.org", "http://schema.org", "https://schema.org/docs/jsonldcontext.json",
                    "https://schema.org/docs/jsonldcontext.jsonld"].contains(value)
        }
        if let list = context as? [Any] { return list.contains(where: isSchemaOrg) }
        if let object = context as? [String: Any], let vocab = object["@vocab"] { return isSchemaOrg(vocab) }
        return false
    }

    static func types(_ object: [String: Any]) -> [String] {
        if let type = object["@type"] as? String { return [type] }
        return (object["@type"] as? [Any])?.compactMap { $0 as? String } ?? []
    }

    // MARK: Values

    /// The values of `key` (an array flattened).
    static func values(_ object: [String: Any], _ key: String) -> [Any] {
        guard let value = object[key] else { return [] }
        return (value as? [Any]) ?? [value]
    }

    static func objects(_ object: [String: Any], _ key: String) -> [[String: Any]] {
        values(object, key).compactMap { $0 as? [String: Any] }
    }

    static func filled(_ value: Any) -> Bool {
        switch value {
        case let text as String: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case let list as [Any]: list.contains(where: filled)
        case let object as [String: Any]: !object.isEmpty
        case is NSNull: false
        default: true
        }
    }

    /// Whether `path` (`a.b.c`) has a value; through arrays, any element counts.
    static func has(_ object: [String: Any], _ path: String) -> Bool {
        let parts = path.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return values(object, parts[0]).contains(where: filled) }
        return objects(object, parts[0]).contains { has($0, parts[1]) }
    }

    static func text(_ value: Any) -> String? {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    static func short(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        return flat.count > 80 ? String(flat.prefix(79)) + "…" : flat
    }

    // MARK: Formats

    static let dateRegex = try! NSRegularExpression(
        pattern: #"^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])(T([01]\d|2[0-4]):[0-5]\d(:[0-5]\d(\.\d+)?)?(Z|[+-]([01]\d|2[0-3]):?[0-5]\d)?)?$"#)
    static let durationRegex = try! NSRegularExpression(
        pattern: #"^P(?=\d|T\d)(\d+(\.\d+)?Y)?(\d+(\.\d+)?M)?(\d+(\.\d+)?W)?(\d+(\.\d+)?D)?(T(?=\d)(\d+(\.\d+)?H)?(\d+(\.\d+)?M)?(\d+(\.\d+)?S)?)?$"#)

    static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func isISO8601Date(_ text: String) -> Bool { matches(dateRegex, text.trimmingCharacters(in: .whitespaces)) }
    static func isISO8601Duration(_ text: String) -> Bool { matches(durationRegex, text.trimmingCharacters(in: .whitespaces)) }

    /// A date-time (with `T`) and no `Z` or offset.
    static func lacksTimeZone(_ text: String) -> Bool {
        guard let t = text.firstIndex(of: "T") else { return false }
        let time = text[t...]
        return !(time.hasSuffix("Z") || time.contains("+") || time.contains("-"))
    }

    /// Has a scheme (`https:`, `data:`…); everything else is relative (also `//host/…`).
    static func isAbsoluteURL(_ text: String) -> Bool {
        text.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) != nil
    }

    // MARK: - Walker

    struct Walker {
        let now: Date
        var block = 0
        var items: [StructuredDataItem] = []
        var nodes = 0

        init(now: Date) { self.now = now }

        /// A block's value or a `@graph` member: an item of its own.
        mutating func top(_ value: Any, context: Any?, depth: Int = 0) {
            guard depth < 4, items.count < StructuredDataAudit.maxItems else { return }
            if let list = value as? [Any] {
                for element in list { top(element, context: context, depth: depth + 1) }
                return
            }
            guard let object = value as? [String: Any] else { return }
            let context = object["@context"] ?? context
            if let graph = object["@graph"] {
                top(graph, context: context, depth: depth + 1)
                // A `@graph` wrapper is no item unless it is typed too.
                if StructuredDataAudit.types(object).isEmpty { return }
            }
            // A reference to a node described elsewhere (`{"@id": …}`).
            if object.keys.allSatisfy({ $0 == "@id" || $0 == "@context" }) { return }
            var problems: [StructuredDataProblem] = []
            if let context {
                if !StructuredDataAudit.isSchemaOrg(context) {
                    problems.append(.contextWrong(StructuredDataAudit.short(StructuredDataAudit.text(context) ?? "{…}")))
                }
            } else {
                problems.append(.contextMissing)
            }
            item(object, problems: problems, topLevel: true)
        }

        /// Checks `object` as an item, then the rich-result items nested in it.
        mutating func item(_ object: [String: Any], problems: [StructuredDataProblem], topLevel: Bool) {
            guard items.count < StructuredDataAudit.maxItems else { return }
            let types = StructuredDataAudit.types(object)
            var problems = problems
            if types.isEmpty {
                problems.append(.typeMissing)
            } else {
                var rules = Rules(object: object, types: Set(types), topLevel: topLevel, now: now)
                problems += rules.problems()
            }
            var nested: [[String: Any]] = []
            problems += generic(object, path: "", depth: 0, nested: &nested)
            var unique: [StructuredDataProblem] = []
            for problem in problems where !unique.contains(problem) { unique.append(problem) }
            items.append(StructuredDataItem(types: types, block: block,
                                            problems: Array(unique.prefix(StructuredDataAudit.maxProblems))))
            for child in nested { item(child, problems: [], topLevel: false) }
        }

        /// Relative URLs and dates that are not ISO 8601 anywhere in the item; collects nested rich-result items
        /// (not looked into here: they are items of their own).
        mutating func generic(_ object: [String: Any], path: String, depth: Int,
                              nested: inout [[String: Any]]) -> [StructuredDataProblem] {
            var problems: [StructuredDataProblem] = []
            nodes += 1
            guard depth < StructuredDataAudit.maxDepth, nodes < StructuredDataAudit.maxNodes else { return problems }
            for key in object.keys.sorted() where !key.hasPrefix("@") {
                let name = path.isEmpty ? key : path + "." + key
                for value in StructuredDataAudit.values(object, key) {
                    if let child = value as? [String: Any] {
                        let childTypes = Set(StructuredDataAudit.types(child))
                        if !StructuredDataAudit.ownedProperties.contains(key),
                           !childTypes.isDisjoint(with: StructuredDataAudit.richTypes) {
                            nested.append(child)
                            continue
                        }
                        problems += generic(child, path: name, depth: depth + 1, nested: &nested)
                        // A breadcrumb's `item` given as a Thing: its `@id` is the URL.
                        if key == "item", let id = child["@id"] as? String, !StructuredDataAudit.isAbsoluteURL(id) {
                            problems.append(.relativeURL(property: name, value: StructuredDataAudit.short(id)))
                        }
                        continue
                    }
                    guard let text = value as? String else { continue }
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if StructuredDataAudit.urlProperties.contains(key), !trimmed.isEmpty, !StructuredDataAudit.isAbsoluteURL(trimmed) {
                        problems.append(.relativeURL(property: name, value: StructuredDataAudit.short(trimmed)))
                    }
                    if StructuredDataAudit.dateProperties.contains(key), !StructuredDataAudit.isISO8601Date(trimmed) {
                        problems.append(.notISO8601(property: name, value: StructuredDataAudit.short(trimmed)))
                    }
                    if StructuredDataAudit.durationProperties.contains(key), !StructuredDataAudit.isISO8601Duration(trimmed) {
                        problems.append(.notISO8601(property: name, value: StructuredDataAudit.short(trimmed)))
                    }
                }
            }
            return problems
        }
    }

    // MARK: - Rules per type

    struct Rules {
        let object: [String: Any]
        let types: Set<String>
        let topLevel: Bool
        let now: Date
        var required: [String] = []
        var recommended: [String] = []
        var merchant: [String] = []
        var other: [StructuredDataProblem] = []

        init(object: [String: Any], types: Set<String>, topLevel: Bool, now: Date) {
            self.object = object
            self.types = types
            self.topLevel = topLevel
            self.now = now
        }

        func has(_ path: String) -> Bool { StructuredDataAudit.has(object, path) }

        mutating func require(_ paths: String...) {
            if !paths.contains(where: has) { required.append(paths.joined(separator: " / ")) }
        }

        mutating func recommend(_ paths: String...) {
            for path in paths where !has(path) { recommended.append(path) }
        }

        func isAny(_ set: Set<String>) -> Bool { !types.isDisjoint(with: set) }

        mutating func problems() -> [StructuredDataProblem] {
            var known = false
            if isAny(StructuredDataAudit.articleTypes) { known = true; article() }
            if types.contains("BreadcrumbList") { known = true; breadcrumbs() }
            if types.contains("Product") { known = true; product() }
            if isAny(StructuredDataAudit.softwareTypes) { known = true; software() }
            if isAny(StructuredDataAudit.eventTypes) { known = true; event() }
            if isAny(StructuredDataAudit.localBusinessTypes) {
                known = true; localBusiness()
            } else if isAny(StructuredDataAudit.organizationTypes) {
                known = true; if topLevel { organization() }
            }
            if types.contains("VideoObject") { known = true; video() }
            if types.contains("Recipe") { known = true; recipe() }
            if types.contains("JobPosting") { known = true; jobPosting() }
            if types.contains("Dataset") { known = true; dataset() }
            if types.contains("Review") { known = true; if topLevel { review() } }
            if types.contains("AggregateRating") { known = true; if topLevel { aggregateRating() } }
            if types.contains("WebSite") { known = true; webSite() }
            if types.contains("FAQPage") { known = true; other.append(.retired(.faq)) }
            if types.contains("HowTo") { known = true; other.append(.retired(.howTo)) }
            if types.contains("SpecialAnnouncement") { known = true; other.append(.retired(.specialAnnouncement)) }
            if isAny(StructuredDataAudit.otherGalleryTypes) { known = true }
            // Paywalled content and speakable are marked on any CreativeWork, a WebPage too.
            if has("isAccessibleForFree") || has("speakable") { known = true }
            if !known, topLevel { other.append(.noRichResult) }
            var problems: [StructuredDataProblem] = []
            if !required.isEmpty { problems.append(.requiredMissing(required)) }
            problems += other
            if !recommended.isEmpty { problems.append(.recommendedMissing(recommended)) }
            if !merchant.isEmpty { problems.append(.merchantListingMissing(merchant)) }
            return problems
        }

        /// https://developers.google.com/search/docs/appearance/structured-data/article: no required properties;
        /// recommended author (author.name, author.url), dateModified, datePublished (ISO 8601, a time zone
        /// recommended), headline, image.
        mutating func article() {
            recommend("author", "dateModified", "datePublished", "headline", "image")
            let authors = StructuredDataAudit.objects(object, "author")
            if !authors.isEmpty {
                if !authors.allSatisfy({ StructuredDataAudit.has($0, "name") }) { recommended.append("author.name") }
                if !authors.allSatisfy({ StructuredDataAudit.has($0, "url") || StructuredDataAudit.has($0, "sameAs") }) {
                    recommended.append("author.url")
                }
            }
            timeZone("datePublished", "dateModified")
        }

        /// https://developers.google.com/search/docs/appearance/structured-data/breadcrumb: itemListElement (at least
        /// two ListItems), each with position, name and item (item not on the last one; name may come from an item Thing).
        mutating func breadcrumbs() {
            require("itemListElement")
            let list = StructuredDataAudit.objects(object, "itemListElement")
            guard has("itemListElement") else { return }
            if list.count < 2 { other.append(.tooFewBreadcrumbs(list.count)) }
            var missing: [String] = []
            for (index, element) in list.enumerated() {
                let item = StructuredDataAudit.objects(element, "item").first
                if !StructuredDataAudit.has(element, "position") { missing.append("itemListElement.position") }
                if !StructuredDataAudit.has(element, "name"), !(item.map { StructuredDataAudit.has($0, "name") } ?? false) {
                    missing.append("itemListElement.name")
                }
                if index < list.count - 1, !StructuredDataAudit.has(element, "item") { missing.append("itemListElement.item") }
            }
            for name in missing where !required.contains(name) { required.append(name) }
        }

        /// https://developers.google.com/search/docs/appearance/structured-data/product-snippet: name, and one of
        /// review, aggregateRating or offers; an Offer needs price (or priceSpecification.price), recommended
        /// availability and priceCurrency (required for merchant listings); priceValidUntil an ISO 8601 date (a past
        /// one may hide the snippet).
        /// https://developers.google.com/search/docs/appearance/structured-data/merchant-listing: also image and offers
        /// (an Offer).
        mutating func product() {
            require("name")
            require("review", "aggregateRating", "offers")
            let offers = StructuredDataAudit.objects(object, "offers")
            let plain = offers.filter { !StructuredDataAudit.types($0).contains("AggregateOffer") }
            if !plain.isEmpty {
                offerRules(plain)
                recommend("offers.availability")
                if !plain.allSatisfy({ StructuredDataAudit.has($0, "priceCurrency")
                                        || StructuredDataAudit.has($0, "priceSpecification.priceCurrency") }) {
                    // Recommended for product snippets, required for merchant listings.
                    recommended.append("offers.priceCurrency")
                }
                for offer in plain {
                    for value in StructuredDataAudit.values(offer, "priceValidUntil").compactMap({ $0 as? String })
                    where StructuredDataAudit.isISO8601Date(value) && isPast(value) {
                        other.append(.pastDate(property: "offers.priceValidUntil", value: StructuredDataAudit.short(value)))
                    }
                }
            }
            if !has("offers") { merchant.append("offers") }
            if !has("image") { merchant.insert("image", at: 0) }
            nestedRatings()
        }

        mutating func offerRules(_ offers: [[String: Any]]) {
            if !offers.allSatisfy({ StructuredDataAudit.has($0, "price") || StructuredDataAudit.has($0, "priceSpecification.price") }) {
                required.append("offers.price / offers.priceSpecification.price")
            }
        }

        /// Review and AggregateRating nested in the item they are about
        /// (https://developers.google.com/search/docs/appearance/structured-data/review-snippet): no itemReviewed then;
        /// a Review needs author and reviewRating.ratingValue, an AggregateRating ratingValue and ratingCount or reviewCount.
        mutating func nestedRatings() {
            let reviews = StructuredDataAudit.objects(object, "review")
            if !reviews.allSatisfy({ StructuredDataAudit.has($0, "author") }) { required.append("review.author") }
            if !reviews.allSatisfy({ StructuredDataAudit.has($0, "reviewRating.ratingValue") }) {
                required.append("review.reviewRating.ratingValue")
            }
            let ratings = StructuredDataAudit.objects(object, "aggregateRating")
            if !ratings.allSatisfy({ StructuredDataAudit.has($0, "ratingValue") }) { required.append("aggregateRating.ratingValue") }
            if !ratings.allSatisfy({ StructuredDataAudit.has($0, "ratingCount") || StructuredDataAudit.has($0, "reviewCount") }) {
                required.append("aggregateRating.ratingCount / aggregateRating.reviewCount")
            }
        }

        /// https://developers.google.com/search/docs/appearance/structured-data/software-app: name, offers.price, and
        /// aggregateRating or review; recommended applicationCategory, operatingSystem.
        mutating func software() {
            require("name")
            require("offers.price")
            require("aggregateRating", "review")
            recommend("applicationCategory", "operatingSystem")
            nestedRatings()
        }

        /// https://developers.google.com/search/docs/appearance/structured-data/event: location (a Place),
        /// location.address, name, startDate (ISO 8601); recommended description, endDate, eventStatus, image, offers,
        /// organizer, performer.
        mutating func event() {
            require("location")
            if has("location") { require("location.address") }
            require("name")
            require("startDate")
            recommend("description", "endDate", "eventStatus", "image", "offers", "organizer", "performer")
        }

        /// https://developers.google.com/search/docs/appearance/structured-data/local-business: address, name;
        /// recommended geo, openingHoursSpecification, priceRange, telephone, url (a fully-qualified URL).
        mutating func localBusiness() {
            require("address")
            require("name")
            recommend("geo", "openingHoursSpecification", "priceRange", "telephone", "url")
            nestedRatings()
        }

        /// https://developers.google.com/search/docs/appearance/structured-data/organization (also the logo guide): no
        /// required properties; of the recommended ones name, url and logo are checked.
        mutating func organization() {
            recommend("name", "url", "logo")
        }

        /// https://developers.google.com/search/docs/appearance/structured-data/video: name, thumbnailUrl, uploadDate
        /// (ISO 8601, a time zone recommended); recommended description, duration (ISO 8601), contentUrl, embedUrl.
        mutating func video() {
            require("name")
            require("thumbnailUrl")
            require("uploadDate")
            recommend("description", "duration", "contentUrl", "embedUrl")
            timeZone("uploadDate")
        }

        /// https://developers.google.com/search/docs/appearance/structured-data/recipe: image, name; recommended
        /// aggregateRating, author, cookTime, datePublished, description, keywords, nutrition.calories, prepTime,
        /// recipeCategory, recipeCuisine, recipeIngredient, recipeInstructions, recipeYield, totalTime, video
        /// (durations in ISO 8601).
        mutating func recipe() {
            require("image")
            require("name")
            recommend("recipeIngredient", "recipeInstructions", "author", "datePublished", "description", "aggregateRating",
                      "keywords", "recipeCategory", "recipeCuisine", "recipeYield", "nutrition.calories", "video")
            if !has("totalTime"), !(has("cookTime") && has("prepTime")) { recommended.append("totalTime / cookTime + prepTime") }
            nestedRatings()
        }

        /// https://developers.google.com/search/docs/appearance/structured-data/job-posting: datePosted (ISO 8601),
        /// description, hiringOrganization, jobLocation (with address.addressCountry; not needed with
        /// applicantLocationRequirements for remote jobs), title; recommended baseSalary, directApply, employmentType,
        /// identifier, validThrough (ISO 8601).
        mutating func jobPosting() {
            require("datePosted")
            require("description")
            require("hiringOrganization")
            require("jobLocation", "applicantLocationRequirements")
            if has("jobLocation") { require("jobLocation.address.addressCountry") }
            require("title")
            recommend("baseSalary", "directApply", "employmentType", "identifier", "validThrough")
        }

        /// https://developers.google.com/search/docs/appearance/structured-data/dataset: description (50 to 5000
        /// characters), name. Used by Dataset Search, not Google Search (https://developers.google.com/search/updates).
        mutating func dataset() {
            require("description")
            require("name")
            if let description = object["description"] as? String {
                let count = description.count
                if !(50...5000).contains(count) { other.append(.length(property: "description", characters: count, range: 50...5000)) }
            }
            other.append(.datasetSearchOnly)
        }

        /// https://developers.google.com/search/docs/appearance/structured-data/review-snippet: author, itemReviewed
        /// (with a name, of a supported type), reviewRating.ratingValue; recommended datePublished.
        mutating func review() {
            require("author")
            require("itemReviewed")
            if has("itemReviewed") { require("itemReviewed.name") }
            require("reviewRating.ratingValue")
            recommend("datePublished")
            reviewedType()
        }

        /// Same page: itemReviewed (with a name), ratingValue, and ratingCount or reviewCount.
        mutating func aggregateRating() {
            require("itemReviewed")
            if has("itemReviewed") { require("itemReviewed.name") }
            require("ratingValue")
            require("ratingCount", "reviewCount")
            reviewedType()
        }

        mutating func reviewedType() {
            for item in StructuredDataAudit.objects(object, "itemReviewed") {
                let types = StructuredDataAudit.types(item)
                if !types.isEmpty, Set(types).isDisjoint(with: StructuredDataAudit.reviewableTypes) {
                    other.append(.unsupportedItemReviewed(types.joined(separator: ", ")))
                }
            }
        }

        /// https://developers.google.com/search/docs/appearance/site-names: name and url (on the home page). A
        /// SearchAction (sitelinks search box) is no longer used.
        mutating func webSite() {
            require("name")
            require("url")
            let actions = StructuredDataAudit.objects(object, "potentialAction")
            if actions.contains(where: { StructuredDataAudit.types($0).contains("SearchAction") }) {
                other.append(.retired(.sitelinksSearchBox))
            }
        }

        mutating func timeZone(_ properties: String...) {
            for property in properties {
                for value in StructuredDataAudit.values(object, property).compactMap({ $0 as? String })
                where StructuredDataAudit.isISO8601Date(value) && StructuredDataAudit.lacksTimeZone(value) {
                    other.append(.noTimeZone(property: property))
                }
            }
        }

        /// Whether the date part of `value` is before today (UTC).
        func isPast(_ value: String) -> Bool {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyy-MM-dd"
            let today = formatter.string(from: now)
            return String(value.prefix(10)) < today
        }
    }
}
