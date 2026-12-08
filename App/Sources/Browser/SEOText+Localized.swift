import Foundation
import CmdsCore

/// The SEO report in the app's language (the report tab); the API, CLI and MCP keep `SEOText.english`.
extension SEOText {
    static let localized = SEOText(message: { message in
        switch message {
        case .httpStatus(let status): return String(localized: "the page answered HTTP \(status)", comment: "SEO report")
        case .titleMissing: return String(localized: "no <title>", comment: "SEO report")
        case .titleLength(let characters, let width, let range, let title):
            return String(localized: "\(characters) characters, width \(width) (aim for \(range.lowerBound)–\(range.upperBound); wide characters count 2): \(title)", comment: "SEO report")
        case .titleOK(let characters, let title): return String(localized: "\(characters) characters: \(title)", comment: "SEO report")
        case .descriptionMissing: return String(localized: "no <meta name=\"description\">", comment: "SEO report")
        case .descriptionLength(let characters, let width, let range):
            return String(localized: "\(characters) characters, width \(width) (aim for \(range.lowerBound)–\(range.upperBound); wide characters count 2)", comment: "SEO report")
        case .descriptionOK(let characters): return String(localized: "\(characters) characters", comment: "SEO report")
        case .h1Missing: return String(localized: "no <h1>", comment: "SEO report")
        case .h1OK(let text): return String(localized: "one <h1>: \(text)", comment: "SEO report")
        case .h1Many(let count): return String(localized: "\(count) <h1> headings (one is usual)", comment: "SEO report")
        case .headingsSkipped(let skips): return String(localized: "heading levels skipped: \(skips)", comment: "SEO report")
        case .headingsOK(let count): return String(localized: "\(count) headings in order", comment: "SEO report")
        case .robotsNoindex(let robots):
            return String(localized: "<meta name=\"robots\"> asks search engines not to index the page (\(robots))", comment: "SEO report")
        case .robotsNofollow(let robots):
            return String(localized: "<meta name=\"robots\"> asks not to follow the links (\(robots))", comment: "SEO report")
        case .robotsIndexable(let robots):
            return robots.map { String(localized: "indexable (\($0))", comment: "SEO report") }
                ?? String(localized: "indexable (no robots meta tag)", comment: "SEO report")
        case .robotsTxtDisallowsAll: return String(localized: "robots.txt disallows the whole site for every crawler", comment: "SEO report")
        case .robotsTxtSitemaps(let count):
            return count == 1 ? String(localized: "robots.txt names a sitemap", comment: "SEO report")
                : String(localized: "robots.txt names \(count) sitemaps", comment: "SEO report")
        case .robotsTxtNoSitemap: return String(localized: "robots.txt has no Sitemap: line", comment: "SEO report")
        case .robotsTxtMissing: return String(localized: "no robots.txt (everything may be crawled)", comment: "SEO report")
        case .canonicalOtherHost(let canonical): return String(localized: "points to another host: \(canonical)", comment: "SEO report")
        case .canonicalMissing: return String(localized: "no <link rel=\"canonical\">", comment: "SEO report")
        case .langMissing: return String(localized: "no lang attribute on <html>", comment: "SEO report")
        case .viewportMissing: return String(localized: "no <meta name=\"viewport\"> (the page is not set up for phones)", comment: "SEO report")
        case .openGraphOK: return String(localized: "og:title, og:description and og:image set", comment: "SEO report")
        case .openGraphMissing(let keys): return String(localized: "missing \(keys) (link previews)", comment: "SEO report")
        case .twitterCardMissing: return String(localized: "no twitter:card", comment: "SEO report")
        case .altMissing(let missing, let images, let examples):
            let base = String(localized: "\(missing) of \(images) images without alt", comment: "SEO report")
            return examples.isEmpty ? base : base + ": " + examples
        case .altOK(let images): return String(localized: "all \(images) images have alt", comment: "SEO report")
        case .linksEmpty(let count): return String(localized: "\(count) links without text or label", comment: "SEO report")
        case .structuredDataInvalid(let count):
            return count == 1 ? String(localized: "a JSON-LD block is not valid JSON", comment: "SEO report")
                : String(localized: "\(count) JSON-LD blocks are not valid JSON", comment: "SEO report")
        case .structuredDataMissing: return String(localized: "no JSON-LD structured data", comment: "SEO report")
        case .jsonLDItem(let types, let block, let problems):
            return String(localized: "\(types) (block \(block)): \(problems)", comment: "SEO report: a JSON-LD item (its types), its <script> block, its findings")
        case .jsonLDMore(let count):
            return String(localized: "\(count) more JSON-LD items with findings not listed", comment: "SEO report")
        case .jsonLDNoRichResult(let types):
            return String(localized: "no Google Search rich result for \(types) (fine to keep)", comment: "SEO report: schema.org types")
        case .jsonLDProblem(let problem): return Self.localizedText(problem)
        case .httpOnly: return String(localized: "served over http, not https", comment: "SEO report")
        case .mixedContent(let count): return String(localized: "\(count) http: resources on an https page", comment: "SEO report")
        case .thinContent(let words): return String(localized: "\(words) words of text (thin pages rank poorly)", comment: "SEO report")
        case .faviconMissing: return String(localized: "no <link rel=\"icon\">", comment: "SEO report")
        case .charsetMissing: return String(localized: "no <meta charset>", comment: "SEO report")
        case .hreflangNoSelf: return String(localized: "the hreflang alternates do not include this page", comment: "SEO report")
        case .sitemapStatus(let status): return String(localized: "the sitemap robots.txt names answered HTTP \(status)", comment: "SEO report")
        case .sitemapMissingPage: return String(localized: "the sitemap does not list this page", comment: "SEO report")
        case .sitemapListsPage: return String(localized: "the sitemap lists this page", comment: "SEO report")
        case .lcp(let ms): return String(localized: "Largest Contentful Paint \(ms) ms (good: 2500 or less)", comment: "SEO report")
        case .cls(let value): return String(localized: "Cumulative Layout Shift \(value) (good: 0.1 or less)", comment: "SEO report")
        case .ttfb(let ms): return String(localized: "the server answered after \(ms) ms", comment: "SEO report")
        case .domSize(let nodes): return String(localized: "\(nodes) elements on the page", comment: "SEO report")
        case .pageWeight(let kb): return String(localized: "\(kb) KB transferred", comment: "SEO report")
        case .crawlDuplicateTitles(let count): return String(localized: "\(count) pages share a title with another page", comment: "SEO report")
        case .crawlDuplicateDescriptions(let count):
            return String(localized: "\(count) pages share a description with another page", comment: "SEO report")
        case .crawlMissing(let count, let what):
            let thing = what == "a description" ? String(localized: "a description", comment: "SEO report: pages without …") : what
            return String(localized: "\(count) pages without \(thing)", comment: "SEO report")
        case .crawlNoindex(let count): return String(localized: "\(count) pages ask not to be indexed", comment: "SEO report")
        case .crawlErrors(let count): return String(localized: "\(count) pages answered with an error", comment: "SEO report")
        case .crawlOK(let count): return String(localized: "\(count) linked pages checked", comment: "SEO report")
        case .crawlNothing:
            return String(localized: "No links to other pages of this site to check (or robots.txt disallows them)", comment: "SEO report")
        case .value(let value): return value
        case .linkCounts(let total, let inside, let outside, let nofollow):
            return String(localized: "\(total) (\(inside) internal, \(outside) external, \(nofollow) nofollow)", comment: "SEO report")
        case .imageCounts(let total, let withoutAlt): return String(localized: "\(total) (\(withoutAlt) without alt)", comment: "SEO report")
        }
    }, label: { label in
        switch label {
        case .report: return String(localized: "SEO Report")
        case .problems: return String(localized: "Problems", comment: "SEO report")
        case .warnings: return String(localized: "Warnings", comment: "SEO report")
        case .notes: return String(localized: "Notes", comment: "SEO report")
        case .passed: return String(localized: "Passed", comment: "SEO report")
        case .page: return String(localized: "Page", comment: "SEO report")
        case .title: return String(localized: "Title", comment: "SEO report")
        case .description: return String(localized: "Description", comment: "SEO report")
        case .language: return String(localized: "Language", comment: "SEO report")
        case .structuredData: return String(localized: "Structured data", comment: "SEO report")
        case .links: return String(localized: "Links", comment: "SEO report")
        case .images: return String(localized: "Images", comment: "SEO report")
        case .words: return String(localized: "Words", comment: "SEO report")
        case .headings: return String(localized: "Headings", comment: "SEO report")
        case .pages: return String(localized: "Linked pages", comment: "SEO report")
        case .richResultsTest:
            return String(localized: "Google's Rich Results Test has the final word on structured data: https://search.google.com/test/rich-results",
                          comment: "SEO report: last line")
        }
    })

    /// A finding about a JSON-LD item (property names and values stay as they are).
    private static func localizedText(_ problem: StructuredDataProblem) -> String {
        switch problem {
        case .contextMissing: return String(localized: "no @context (use https://schema.org)", comment: "SEO report: JSON-LD")
        case .contextWrong: return String(localized: "@context is not https://schema.org", comment: "SEO report: JSON-LD")
        case .typeMissing: return String(localized: "no @type", comment: "SEO report: JSON-LD")
        case .requiredMissing(let names):
            return String(localized: "missing required \(StructuredDataProblem.names(names))", comment: "SEO report: JSON-LD property names")
        case .recommendedMissing(let names):
            return String(localized: "missing recommended \(StructuredDataProblem.names(names))", comment: "SEO report: JSON-LD property names")
        case .merchantListingMissing(let names):
            return String(localized: "merchant listings also need \(StructuredDataProblem.names(names))",
                          comment: "SEO report: JSON-LD property names (Google's merchant listing rich result)")
        case .tooFewBreadcrumbs(let count):
            return count == 1 ? String(localized: "1 breadcrumb (at least 2 needed)", comment: "SEO report: JSON-LD")
                : String(localized: "\(count) breadcrumbs (at least 2 needed)", comment: "SEO report: JSON-LD")
        case .relativeURL(let property, let value):
            return String(localized: "\(property) is a relative URL (\(value)); use a full URL", comment: "SEO report: JSON-LD property, its value")
        case .notISO8601(let property, let value):
            return String(localized: "\(property) is not ISO 8601: \(value)", comment: "SEO report: JSON-LD property, its value")
        case .noTimeZone(let property): return String(localized: "\(property) has no time zone", comment: "SEO report: JSON-LD property")
        case .pastDate(let property, let value):
            return String(localized: "\(property) is in the past (\(value)); the snippet may not show", comment: "SEO report: JSON-LD property, its value")
        case .length(let property, let characters, let range):
            return String(localized: "\(property) has \(characters) characters (\(range.lowerBound)–\(range.upperBound) expected)",
                          comment: "SEO report: JSON-LD property")
        case .unsupportedItemReviewed(let types):
            return String(localized: "review snippets do not support itemReviewed \(types)", comment: "SEO report: schema.org types")
        case .retired(.faq):
            return String(localized: "FAQ rich results are no longer shown in Google Search (since May 2026)", comment: "SEO report: JSON-LD")
        case .retired(.howTo):
            return String(localized: "How-to rich results are no longer shown in Google Search (since September 2023)", comment: "SEO report: JSON-LD")
        case .retired(.sitelinksSearchBox):
            return String(localized: "the sitelinks search box (SearchAction) is no longer shown in Google Search (since November 2024)",
                          comment: "SEO report: JSON-LD")
        case .retired(.specialAnnouncement):
            return String(localized: "special announcements are no longer shown in Google Search (since September 2025)", comment: "SEO report: JSON-LD")
        case .datasetSearchOnly: return String(localized: "used by Google Dataset Search, not Google Search", comment: "SEO report: JSON-LD")
        case .noRichResult: return String(localized: "no Google Search rich result for this type", comment: "SEO report: JSON-LD")
        case .blockSkipped: return String(localized: "too large or too deeply nested to check", comment: "SEO report: a JSON-LD block")
        case .onlineOnlyEvent:
            return String(localized: "online-only events (VirtualLocation) get no event rich result in Google Search",
                          comment: "SEO report: JSON-LD")
        case .checkCut:
            return String(localized: "the JSON-LD check stopped early (over 20 blocks, 100 items or its size limits); the rest is not checked",
                          comment: "SEO report: JSON-LD")
        }
    }
}
