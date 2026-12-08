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
// Page data is untrusted: blocks over `maxBlockCharacters` or nested deeper than `maxDepth` are not parsed; the walk
// looks at no more than `maxNodes` objects, `maxValues` values (`maxValuesPerKey` per property) and `maxItems` items, and
// says so when it stopped early. Every page string in a finding goes through `clean` (no line breaks, controls or bidi
// marks; cut). Nothing is evaluated.

/// One JSON-LD item (a top-level object or `@graph` member, nodes with the same `@id` merged, or a rich-result type
/// nested in one) and what is wrong with it.
public struct StructuredDataItem: Equatable, Sendable {
    /// Its `@type`s (empty: none), cleaned.
    public var types: [String]
    /// 1-based number of the `<script type="application/ld+json">` block (0: the whole check, `checkCut`).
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
public enum RetiredRichResult: String, Hashable, Sendable {
    /// FAQPage: limited to well-known government and health sites in 2023, not shown since 2026-05-07.
    case faq
    /// HowTo: not shown since 2023-09.
    case howTo
    /// WebSite `potentialAction` SearchAction: removed 2024-11-29.
    case sitelinksSearchBox
    /// SpecialAnnouncement: removed 2025-09-09.
    case specialAnnouncement
}

/// A finding; page strings in it (property paths, values, types) are already `StructuredDataAudit.clean`.
public enum StructuredDataProblem: Hashable, Sendable {
    /// No `@context` (the item is not schema.org).
    case contextMissing
    /// A `@context` other than schema.org (http or https); not repeated, it is page text.
    case contextWrong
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
    /// An Event whose locations are all VirtualLocation ("Events must take place in a physical location").
    case onlineOnlyEvent
    /// A type Google Search shows no rich result for (fine to keep).
    case noRichResult
    /// The block was too large or too deeply nested to check.
    case blockSkipped
    /// The check stopped early (more blocks, items or values than it looks at); on an item of its own (block 0).
    case checkCut

    public var status: SEOCheck.Status {
        switch self {
        case .contextMissing, .contextWrong, .typeMissing, .requiredMissing, .tooFewBreadcrumbs: .fail
        case .recommendedMissing, .relativeURL, .notISO8601, .noTimeZone, .pastDate, .length, .unsupportedItemReviewed,
             .retired: .warn
        case .merchantListingMissing, .datasetSearchOnly, .onlineOnlyEvent, .noRichResult, .blockSkipped, .checkCut: .info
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
    /// Objects walked, values looked at (all of them, and per property of an object), items reported, top-level nodes.
    static let maxNodes = 5000
    static let maxValues = 20_000
    static let maxValuesPerKey = 200
    static let maxKeysPerObject = 500
    static let maxItems = 100
    static let maxTopNodes = 1000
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
    /// (https://developers.google.com/search/docs/appearance/structured-data/review-snippet), with their schema.org subtypes.
    static let reviewableTypes = Set(["Book", "Course", "CreativeWorkSeason", "CreativeWorkSeries", "Episode", "Event", "Game",
                                      "HowTo", "LocalBusiness", "MediaObject", "Movie", "MusicPlaylist", "MusicRecording",
                                      "Organization", "Product", "Recipe", "SoftwareApplication"])
        .union(eventTypes).union(localBusinessTypes).union(organizationTypes).union(softwareTypes)
        .union(["VideoObject", "AudioObject", "ImageObject", "VideoGame", "TVSeries", "TVSeason", "TVEpisode", "Car",
                "Vehicle", "ProductModel", "IndividualProduct"])

    /// Types checked as items of their own when nested under `nestingProperties` (others only at the top or in `@graph`).
    static let richTypes: Set = articleTypes.union(softwareTypes).union(eventTypes).union(localBusinessTypes)
        .union(["BreadcrumbList", "Product", "VideoObject", "Recipe", "JobPosting", "Dataset", "FAQPage", "HowTo",
                "SpecialAnnouncement"])
    /// Properties whose nested rich-result items Google reads as items of their own (a page's main entity, a video of a
    /// recipe or article, a WebPage's breadcrumb). Elsewhere (`worksFor`, `itemOffered`…) a nested item is not checked
    /// as one: the parent's rules cover what Google asks there.
    static let nestingProperties: Set = ["mainEntity", "mainEntityOfPage", "hasPart", "subjectOf", "video", "breadcrumb",
                                         "workExample"]

    static let urlProperties: Set = ["url", "image", "logo", "thumbnailUrl", "contentUrl", "embedUrl", "sameAs", "item"]
    static let dateProperties: Set = ["datePublished", "dateModified", "uploadDate", "startDate", "endDate", "datePosted",
                                      "validThrough", "validFrom", "priceValidUntil", "expires", "previousStartDate"]
    static let durationProperties: Set = ["duration", "cookTime", "prepTime", "totalTime"]
    static let checkedProperties = urlProperties.union(dateProperties).union(durationProperties)

    // MARK: Entry

    /// Checks the page's JSON-LD blocks (`nil`: a block too large to be sent; `total`: how many the page has, when it
    /// sent fewer). Blocks that are not JSON are skipped (the page script counts them). Nodes with the same `@id` are
    /// one item. `now`: for dates in the past. Pure; the app runs it off the main thread.
    public static func items(blocks: [String?], total: Int? = nil, now: Date = Date()) -> [StructuredDataItem] {
        var walker = Walker(now: now)
        var skipped: [StructuredDataItem] = []
        var nodes: [Node] = []
        for (index, block) in blocks.prefix(maxBlocks).enumerated() {
            guard let block, block.utf16.count <= maxBlockCharacters, nestingDepth(block) <= maxDepth else {
                skipped.append(StructuredDataItem(types: [], block: index + 1, problems: [.blockSkipped]))
                continue
            }
            guard let value = try? JSONSerialization.jsonObject(with: Data(block.utf8), options: [.fragmentsAllowed]) else { continue }
            walker.collect(value, context: nil, contextSet: false, block: index + 1, into: &nodes)
        }
        let merged = merge(nodes)
        for node in merged where node.object["@id"] is String {
            walker.index[node.object["@id"] as! String] = node.object
        }
        for node in merged { walker.top(node) }
        var items = (skipped + walker.items).enumerated().sorted { lhs, rhs in
            lhs.element.block == rhs.element.block ? lhs.offset < rhs.offset : lhs.element.block < rhs.element.block
        }.map(\.element)
        if walker.cut || max(total ?? 0, blocks.count) > maxBlocks {
            items.append(StructuredDataItem(types: [], block: 0, problems: [.checkCut]))
        }
        return items
    }

    /// A top-level object or `@graph` member.
    struct Node {
        var object: [String: Any]
        var context: Any?
        /// Whether a `@context` applies (also an explicit null).
        var hasContext: Bool
        var block: Int
    }

    /// Nodes with the same `@id` as one (in the place of the first): values of both, `@type`s of both (Yoast and a shop
    /// plugin often describe one Product in two places).
    static func merge(_ nodes: [Node]) -> [Node] {
        var merged: [Node] = []
        var at: [String: Int] = [:]
        for node in nodes {
            guard let id = node.object["@id"] as? String, let index = at[id] else {
                if let id = node.object["@id"] as? String { at[id] = merged.count }
                merged.append(node)
                continue
            }
            var object = merged[index].object
            for (key, value) in node.object where key != "@id" && key != "@context" {
                guard let existing = object[key] else { object[key] = value; continue }
                if key == "@type" {
                    var both = StructuredDataAudit.types(object)
                    for type in StructuredDataAudit.types(node.object) where !both.contains(type) { both.append(type) }
                    object[key] = Array(both.prefix(10))
                } else {
                    let both = ((existing as? [Any]) ?? [existing]) + ((value as? [Any]) ?? [value])
                    object[key] = Array(both.prefix(maxValuesPerKey))
                }
            }
            merged[index].object = object
            if !merged[index].hasContext, node.hasContext {
                merged[index].context = node.context
                merged[index].hasContext = true
            }
        }
        return merged
    }

    /// The deepest nesting of `[` and `{` outside strings (checked before parsing).
    static func nestingDepth(_ text: String) -> Int {
        var text = text
        return text.withUTF8 { bytes in
            var depth = 0, deepest = 0, inString = false, escaped = false
            for byte in bytes {
                if inString {
                    if escaped {
                        escaped = false
                    } else if byte == 0x5C { // \
                        escaped = true
                    } else if byte == 0x22 { // "
                        inString = false
                    }
                    continue
                }
                switch byte {
                case 0x22: inString = true
                case 0x5B, 0x7B: depth += 1; deepest = max(deepest, depth) // [ {
                case 0x5D, 0x7D: depth -= 1 // ] }
                default: break
                }
            }
            return deepest
        }
    }

    /// `https://schema.org` or `http://schema.org` (with or without `/`), also in an array or as `@vocab`.
    static func isSchemaOrg(_ context: Any) -> Bool {
        if let text = context as? String {
            var value = text.trimmingCharacters(in: .whitespaces).lowercased()
            while value.hasSuffix("/") { value.removeLast() }
            return ["https://schema.org", "http://schema.org", "https://schema.org/docs/jsonldcontext.json",
                    "https://schema.org/docs/jsonldcontext.jsonld"].contains(value)
        }
        if let list = context as? [Any] { return list.prefix(20).contains(where: isSchemaOrg) }
        if let object = context as? [String: Any], let vocab = object["@vocab"] { return isSchemaOrg(vocab) }
        return false
    }

    /// The `@type`s as written (at most 10).
    static func types(_ object: [String: Any]) -> [String] {
        if let type = object["@type"] as? String { return [type] }
        return (object["@type"] as? [Any])?.prefix(10).compactMap { $0 as? String } ?? []
    }

    /// `{"@id": …}`, maybe with a `@type`: a node described elsewhere.
    static func isReference(_ object: [String: Any]) -> Bool {
        object["@id"] != nil && object.keys.allSatisfy { $0 == "@id" || $0 == "@type" || $0 == "@context" }
    }

    // MARK: Values

    /// The values of `key` (an array flattened; at most `maxValuesPerKey`).
    static func values(_ object: [String: Any], _ key: String) -> ArraySlice<Any> {
        guard let value = object[key] else { return [] }
        return ((value as? [Any]) ?? [value]).prefix(maxValuesPerKey)
    }

    /// The objects of `key`, references to nodes described elsewhere left out.
    static func objects(_ object: [String: Any], _ key: String) -> [[String: Any]] {
        values(object, key).compactMap { $0 as? [String: Any] }.filter { !isReference($0) }
    }

    static func filled(_ value: Any) -> Bool {
        switch value {
        case let text as String: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case let list as [Any]: list.prefix(maxValuesPerKey).contains(where: filled)
        case let object as [String: Any]: !object.isEmpty
        case is NSNull: false
        default: true
        }
    }

    /// Whether `path` (`a.b.c`) has a value; through arrays, any element counts. A reference to a node described
    /// elsewhere counts as having it (it cannot be checked here).
    static func has(_ object: [String: Any], _ path: String) -> Bool {
        let parts = path.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return values(object, parts[0]).contains(where: filled) }
        let children = values(object, parts[0]).compactMap { $0 as? [String: Any] }
        return children.contains { isReference($0) || has($0, parts[1]) }
    }

    /// Page text for a finding: line breaks, other controls, format characters (bidi, zero-width) and runs of spaces
    /// become one space; at most `limit` Unicode scalars (then `…`).
    public static func clean(_ text: String, limit: Int = 80) -> String {
        var out = String.UnicodeScalarView()
        var count = 0, pendingSpace = false
        for scalar in text.unicodeScalars {
            let category = scalar.properties.generalCategory
            if scalar.properties.isWhitespace || category == .control || category == .format
                || category == .lineSeparator || category == .paragraphSeparator {
                pendingSpace = true
                continue
            }
            if pendingSpace, count > 0 {
                if count >= limit { return String(out) + "…" }
                out.append(" ")
                count += 1
            }
            pendingSpace = false
            if count >= limit { return String(out) + "…" }
            out.append(scalar)
            count += 1
        }
        return String(out)
    }

    // MARK: Formats

    /// Date, or date-time with an optional `Z` or offset (`+09`, `+0900`, `+09:00`); hours 00–23.
    static let dateRegex = try! NSRegularExpression(
        pattern: #"^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])(T([01]\d|2[0-3]):[0-5]\d(:[0-5]\d(\.\d+)?)?(Z|[+-]([01]\d|2[0-3])(:?[0-5]\d)?)?)?$"#)
    static let durationRegex = try! NSRegularExpression(
        pattern: #"^P(?=\d|T\d)(\d+(\.\d+)?Y)?(\d+(\.\d+)?M)?(\d+(\.\d+)?W)?(\d+(\.\d+)?D)?(T(?=\d)(\d+(\.\d+)?H)?(\d+(\.\d+)?M)?(\d+(\.\d+)?S)?)?$"#)

    static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        // Longer than any date or duration: not one (and not worth a regex).
        guard text.utf16.count <= 64 else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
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
        text.prefix(40).range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) != nil
    }

    // MARK: - Walker

    /// The findings of one item: deduplicated, at most `maxProblems`.
    struct Findings {
        var list: [StructuredDataProblem] = []
        var seen: Set<StructuredDataProblem> = []
        var full: Bool { list.count >= StructuredDataAudit.maxProblems }

        mutating func add(_ problem: StructuredDataProblem) {
            guard !full, seen.insert(problem).inserted else { return }
            list.append(problem)
        }
    }

    struct Walker {
        let now: Date
        var items: [StructuredDataItem] = []
        /// Merged top-level nodes by `@id`, to look into references.
        var index: [String: [String: Any]] = [:]
        var nodes = 0
        var values = 0
        /// A limit was reached: the report says the check stopped early.
        var cut = false

        init(now: Date) { self.now = now }

        /// The top-level nodes of a block (its value, array elements, `@graph` members).
        mutating func collect(_ value: Any, context: Any?, contextSet: Bool, block: Int, into nodes: inout [Node], depth: Int = 0) {
            guard depth < 4 else { return }
            if let list = value as? [Any] {
                for element in list {
                    guard nodes.count < StructuredDataAudit.maxTopNodes else { cut = true; return }
                    collect(element, context: context, contextSet: contextSet, block: block, into: &nodes, depth: depth + 1)
                }
                return
            }
            guard var object = value as? [String: Any] else { return }
            let hasContext = contextSet || object.keys.contains("@context")
            let context = object["@context"] ?? context
            if let graph = object.removeValue(forKey: "@graph") {
                collect(graph, context: context, contextSet: hasContext, block: block, into: &nodes, depth: depth + 1)
                // A `@graph` wrapper is no item unless it is typed too.
                if StructuredDataAudit.types(object).isEmpty { return }
            }
            guard nodes.count < StructuredDataAudit.maxTopNodes else { cut = true; return }
            nodes.append(Node(object: object, context: context, hasContext: hasContext, block: block))
        }

        /// A top-level node: an item, unless it only refers to a node described elsewhere.
        mutating func top(_ node: Node) {
            let object = node.object
            if object.keys.allSatisfy({ $0 == "@id" || $0 == "@context" }) || StructuredDataAudit.isReference(object) { return }
            var problems: [StructuredDataProblem] = []
            if let context = node.context, !(context is NSNull) {
                if !StructuredDataAudit.isSchemaOrg(context) { problems.append(.contextWrong) }
            } else {
                problems.append(.contextMissing)
            }
            item(object, problems: problems, topLevel: true, block: node.block)
        }

        /// `object` with its references to other nodes (one level) replaced by those nodes, for the rules.
        func resolved(_ object: [String: Any]) -> [String: Any] {
            guard !index.isEmpty else { return object }
            var out = object
            for (key, value) in object where !key.hasPrefix("@") {
                let list = (value as? [Any]) ?? [value]
                guard list.contains(where: { ($0 as? [String: Any]).map(StructuredDataAudit.isReference) ?? false }) else { continue }
                out[key] = list.prefix(StructuredDataAudit.maxValuesPerKey).map { element -> Any in
                    guard let child = element as? [String: Any], StructuredDataAudit.isReference(child),
                          let id = child["@id"] as? String, let node = index[id] else { return element }
                    return node
                }
            }
            return out
        }

        /// Checks `object` as an item, then the rich-result items nested in it.
        mutating func item(_ object: [String: Any], problems: [StructuredDataProblem], topLevel: Bool, block: Int) {
            guard items.count < StructuredDataAudit.maxItems else { cut = true; return }
            let types = StructuredDataAudit.types(object)
            var findings = Findings()
            problems.forEach { findings.add($0) }
            if types.isEmpty {
                findings.add(.typeMissing)
            } else {
                var rules = Rules(object: resolved(object), types: Set(types), topLevel: topLevel, now: now)
                rules.problems().forEach { findings.add($0) }
            }
            var nested: [[String: Any]] = []
            generic(object, path: "", depth: 0, findings: &findings, nested: &nested)
            items.append(StructuredDataItem(types: types.map { StructuredDataAudit.clean($0, limit: 60) }, block: block,
                                            problems: findings.list))
            for child in nested { item(child, problems: [], topLevel: false, block: block) }
        }

        /// Relative URLs and dates that are not ISO 8601 anywhere in the item; collects the rich-result items nested
        /// under `nestingProperties` (not looked into here: they are items of their own).
        mutating func generic(_ object: [String: Any], path: String, depth: Int, findings: inout Findings,
                              nested: inout [[String: Any]]) {
            nodes += 1
            guard nodes <= StructuredDataAudit.maxNodes else { cut = true; return }
            guard depth < StructuredDataAudit.maxDepth else { return }
            if object.count > StructuredDataAudit.maxKeysPerObject { cut = true }
            for key in object.keys.sorted().prefix(StructuredDataAudit.maxKeysPerObject) where !key.hasPrefix("@") {
                if let list = object[key] as? [Any], list.count > StructuredDataAudit.maxValuesPerKey { cut = true }
                // A plain value of a property not checked here.
                if !(object[key] is [Any] || object[key] is [String: Any]),
                   !StructuredDataAudit.checkedProperties.contains(key) { continue }
                let name = StructuredDataAudit.clean(path.isEmpty ? key : path + "." + key, limit: 100)
                for value in StructuredDataAudit.values(object, key) {
                    values += 1
                    guard values <= StructuredDataAudit.maxValues else { cut = true; return }
                    if let child = value as? [String: Any] {
                        let childTypes = Set(StructuredDataAudit.types(child))
                        if StructuredDataAudit.nestingProperties.contains(key), !StructuredDataAudit.isReference(child),
                           !childTypes.isDisjoint(with: StructuredDataAudit.richTypes) {
                            nested.append(child)
                            continue
                        }
                        generic(child, path: name, depth: depth + 1, findings: &findings, nested: &nested)
                        // A breadcrumb's `item` given as a Thing: its `@id` is the URL.
                        if key == "item", let id = child["@id"] as? String, !StructuredDataAudit.isAbsoluteURL(id) {
                            findings.add(.relativeURL(property: name, value: StructuredDataAudit.clean(id)))
                        }
                        continue
                    }
                    // Full: only nested items are still looked for.
                    guard !findings.full, let text = value as? String else { continue }
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if StructuredDataAudit.urlProperties.contains(key), !trimmed.isEmpty, !StructuredDataAudit.isAbsoluteURL(trimmed) {
                        findings.add(.relativeURL(property: name, value: StructuredDataAudit.clean(trimmed)))
                    }
                    if StructuredDataAudit.dateProperties.contains(key), !StructuredDataAudit.isISO8601Date(trimmed) {
                        findings.add(.notISO8601(property: name, value: StructuredDataAudit.clean(trimmed)))
                    }
                    if StructuredDataAudit.durationProperties.contains(key), !StructuredDataAudit.isISO8601Duration(trimmed) {
                        findings.add(.notISO8601(property: name, value: StructuredDataAudit.clean(trimmed)))
                    }
                }
            }
        }
    }

    // MARK: - Rules per type

    struct Rules {
        let object: [String: Any]
        let types: Set<String>
        let topLevel: Bool
        /// Today as `yyyy-MM-dd` (UTC), for dates in the past.
        let today: String
        var required: [String] = []
        var recommended: [String] = []
        var merchant: [String] = []
        var other: [StructuredDataProblem] = []

        init(object: [String: Any], types: Set<String>, topLevel: Bool, now: Date) {
            self.object = object
            self.types = types
            self.topLevel = topLevel
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyy-MM-dd"
            today = formatter.string(from: now)
        }

        func has(_ path: String) -> Bool { StructuredDataAudit.has(object, path) }

        mutating func require(_ paths: String...) {
            if !paths.contains(where: has), !required.contains(paths.joined(separator: " / ")) {
                required.append(paths.joined(separator: " / "))
            }
        }

        mutating func recommend(_ paths: String...) {
            for path in paths where !has(path) && !recommended.contains(path) { recommended.append(path) }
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
            guard has("itemListElement") else { return }
            let list = StructuredDataAudit.objects(object, "itemListElement")
            if list.count < 2 { other.append(.tooFewBreadcrumbs(list.count)) }
            var missing: [String] = []
            func miss(_ name: String) { if !missing.contains(name) { missing.append(name) } }
            for (index, element) in list.enumerated() {
                let item = StructuredDataAudit.objects(element, "item").first
                if !StructuredDataAudit.has(element, "position") { miss("itemListElement.position") }
                if !StructuredDataAudit.has(element, "name"), !(item.map { StructuredDataAudit.has($0, "name") } ?? false) {
                    miss("itemListElement.name")
                }
                if index < list.count - 1, !StructuredDataAudit.has(element, "item") { miss("itemListElement.item") }
            }
            for name in missing where !required.contains(name) { required.append(name) }
        }

        /// https://developers.google.com/search/docs/appearance/structured-data/product-snippet: name, and one of
        /// review, aggregateRating or offers; an Offer needs price (or priceSpecification.price), recommended
        /// availability and priceCurrency (required for merchant listings); priceValidUntil an ISO 8601 date (a past
        /// one may hide the snippet). An AggregateOffer needs lowPrice and priceCurrency; recommended highPrice and
        /// offerCount.
        /// https://developers.google.com/search/docs/appearance/structured-data/merchant-listing: also image and offers
        /// (an Offer).
        mutating func product() {
            require("name")
            require("review", "aggregateRating", "offers")
            let offers = StructuredDataAudit.objects(object, "offers")
            let aggregate = offers.filter { StructuredDataAudit.types($0).contains("AggregateOffer") }
            let plain = offers.filter { !StructuredDataAudit.types($0).contains("AggregateOffer") }
            if !plain.isEmpty {
                if !plain.allSatisfy({ StructuredDataAudit.has($0, "price") || StructuredDataAudit.has($0, "priceSpecification.price") }) {
                    required.append("offers.price / offers.priceSpecification.price")
                }
                if !plain.allSatisfy({ StructuredDataAudit.has($0, "availability") }) { recommended.append("offers.availability") }
                // Recommended for product snippets, required for merchant listings.
                if !plain.allSatisfy({ StructuredDataAudit.has($0, "priceCurrency")
                                        || StructuredDataAudit.has($0, "priceSpecification.priceCurrency") }) {
                    recommended.append("offers.priceCurrency")
                }
                for offer in plain {
                    for value in StructuredDataAudit.values(offer, "priceValidUntil").compactMap({ $0 as? String })
                    where StructuredDataAudit.isISO8601Date(value) && String(value.prefix(10)) < today {
                        other.append(.pastDate(property: "offers.priceValidUntil", value: StructuredDataAudit.clean(value)))
                        break
                    }
                }
            }
            if !aggregate.isEmpty {
                if !aggregate.allSatisfy({ StructuredDataAudit.has($0, "lowPrice") }) { required.append("offers.lowPrice") }
                if !aggregate.allSatisfy({ StructuredDataAudit.has($0, "priceCurrency") }) { required.append("offers.priceCurrency") }
                if !aggregate.allSatisfy({ StructuredDataAudit.has($0, "highPrice") }) { recommended.append("offers.highPrice") }
                if !aggregate.allSatisfy({ StructuredDataAudit.has($0, "offerCount") }) { recommended.append("offers.offerCount") }
            }
            if !has("image") { merchant.append("image") }
            if !has("offers") { merchant.append("offers") }
            nestedRatings()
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

        /// https://developers.google.com/search/docs/appearance/structured-data/software-app: name, offers.price (an
        /// AggregateOffer's lowPrice too), and aggregateRating or review; recommended applicationCategory, operatingSystem.
        mutating func software() {
            require("name")
            require("offers.price", "offers.lowPrice")
            require("aggregateRating", "review")
            recommend("applicationCategory", "operatingSystem")
            nestedRatings()
        }

        /// https://developers.google.com/search/docs/appearance/structured-data/event: location (a Place),
        /// location.address, name, startDate (ISO 8601); recommended description, endDate, eventStatus, image, offers,
        /// organizer, performer. "Events must take place in a physical location": only VirtualLocations is a note.
        mutating func event() {
            require("location")
            let locations = StructuredDataAudit.objects(object, "location")
            let online = !locations.isEmpty && locations.allSatisfy { StructuredDataAudit.types($0).contains("VirtualLocation") }
            if online {
                other.append(.onlineOnlyEvent)
            } else if has("location") {
                let places = locations.filter { !StructuredDataAudit.types($0).contains("VirtualLocation") }
                if !places.isEmpty ? !places.contains(where: { StructuredDataAudit.has($0, "address") }) : !has("location.address") {
                    required.append("location.address")
                }
            }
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
                    other.append(.unsupportedItemReviewed(StructuredDataAudit.clean(types.joined(separator: ", "))))
                    return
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
                if StructuredDataAudit.values(object, property).compactMap({ $0 as? String })
                    .contains(where: { StructuredDataAudit.isISO8601Date($0) && StructuredDataAudit.lacksTimeZone($0) }) {
                    other.append(.noTimeZone(property: property))
                }
            }
        }
    }
}
