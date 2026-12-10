import Foundation

/// One WebKit content-blocker rule (`WKContentRuleList` JSON).
struct ContentRule: Codable, Hashable, Sendable {
    struct Trigger: Codable, Hashable, Sendable {
        var urlFilter: String
        var caseSensitive: Bool?
        var resourceType: [String]?
        var loadType: [String]?
        var loadContext: [String]?
        var ifDomain: [String]?
        var unlessDomain: [String]?
        enum CodingKeys: String, CodingKey {
            case urlFilter = "url-filter", caseSensitive = "url-filter-is-case-sensitive", resourceType = "resource-type"
            case loadType = "load-type", loadContext = "load-context", ifDomain = "if-domain", unlessDomain = "unless-domain"
        }
    }
    struct Action: Codable, Hashable, Sendable {
        var type: String
        var selector: String?
    }
    var trigger: Trigger
    var action: Action

    static func block(_ trigger: Trigger) -> Self { .init(trigger: trigger, action: .init(type: "block")) }
    static func allow(_ trigger: Trigger) -> Self { .init(trigger: trigger, action: .init(type: "ignore-previous-rules")) }
    static func hide(_ selector: String, ifDomain: [String]? = nil, unlessDomain: [String]? = nil) -> Self {
        .init(trigger: .init(urlFilter: ".*", ifDomain: ifDomain, unlessDomain: unlessDomain),
              action: .init(type: "css-display-none", selector: selector))
    }
}

/// Converts Adblock Plus / uBlock Origin filter lists (and hosts files) into WebKit content-blocker rules.
///
/// Written for OPad (MIT). It ships no filter data: the lists themselves are fetched on the device from their
/// publishers (see `FilterListCatalog`) and converted there. Anything WebKit can't express (regex filters, redirects,
/// scriptlets, procedural cosmetics, CSP/header rules) is skipped rather than approximated, so a converted rule
/// never blocks more than its filter meant to.
enum AdblockListParser {
    /// Bump when conversion changes, so devices recompile their cached lists.
    static let version = 2
    /// Preprocessor tokens that hold in OPad (WebKit on iPad, desktop mode). Every other `!#if` token is false.
    static let environment: Set<String> = ["env_safari"]

    struct Result: Sendable {
        var blocks: [ContentRule] = []
        var exceptions: [ContentRule] = []
        var cosmetics: [ContentRule] = []
        var skipped = 0
        var ruleCount: Int { blocks.count + exceptions.count + cosmetics.count }
    }

    // MARK: Preprocessing

    /// `!#include file` targets, in order.
    static func includes(in text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("!#include ") else { return nil }
            let file = trimmed.dropFirst("!#include ".count).trimmingCharacters(in: .whitespaces)
            return file.isEmpty ? nil : file
        }
    }

    /// Lines that survive `!#if` / `!#else` / `!#endif` for `environment`.
    static func activeLines(_ text: String, environment: Set<String> = environment) -> [Substring] {
        var stack: [Bool] = []
        var lines: [Substring] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("!#if ") {
                stack.append(evaluate(String(line.dropFirst(5)), environment))
            } else if line.hasPrefix("!#else") {
                if !stack.isEmpty { stack[stack.count - 1].toggle() }
            } else if line.hasPrefix("!#endif") {
                if !stack.isEmpty { stack.removeLast() }
            } else if stack.allSatisfy({ $0 }) {
                lines.append(Substring(line))
            }
        }
        return lines
    }

    static func evaluate(_ expression: String, _ environment: Set<String>) -> Bool {
        let cleaned = expression.replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
        return cleaned.components(separatedBy: "||").contains { clause in
            clause.components(separatedBy: "&&").allSatisfy { token in
                var name = token.trimmingCharacters(in: .whitespaces)
                var negated = false
                while name.hasPrefix("!") { negated.toggle(); name.removeFirst() }
                return environment.contains(name) != negated
            }
        }
    }

    // MARK: Conversion

    /// Parsed filters before cosmetic batching, so the app can drop selectors this WebKit can't parse first
    /// (one bad selector in a batch would void the whole batch).
    struct Parsed: Sendable {
        var blocks: [ContentRule] = []
        var exceptions: [ContentRule] = []
        var skipped = 0
        var genericHide: [String] = []
        var genericAllowed = Set<String>()
        var hideExceptions: [String: Set<String>] = [:]
        var specificOrder: [String] = []
        var specific: [String: [String]] = [:]
        var specificDomains: [String: [String]] = [:]
        var specificNegated = Set<String>()
        var selectors: Set<String> { Set(genericHide).union(specific.values.joined()) }
    }

    /// Convert whole lists. Duplicates across lists collapse; `$badfilter` lines cancel their target anywhere.
    static func convert(_ texts: [String], environment: Set<String> = environment, rejecting invalid: Set<String> = []) -> Result {
        assemble(parse(texts, environment: environment), rejecting: invalid)
    }

    static func parse(_ texts: [String], environment: Set<String> = environment) -> Parsed {
        let lines = texts.flatMap { activeLines($0, environment: environment) }
        var bad = Set<String>()
        for line in lines where line.contains("badfilter") {
            if let normalized = withoutBadfilter(String(line)) { bad.insert(normalized) }
        }
        var parsed = Parsed()
        var seen = Set<ContentRule>()
        var genericSeen = Set<String>()
        for line in lines {
            guard !line.isEmpty, !line.hasPrefix("!"), !line.hasPrefix("[") else { continue }
            let text = String(line)
            if bad.contains(text) { continue }
            if let cosmetic = cosmeticParts(text) {
                guard let selector = validSelector(cosmetic.selector),
                      let domains = domainList(cosmetic.domains, separator: ",") else { parsed.skipped += 1; continue }
                if cosmetic.exception {
                    if domains.positive.isEmpty { parsed.genericAllowed.insert(selector) }
                    else { parsed.hideExceptions[selector, default: []].formUnion(domains.positive) }
                    continue
                }
                if domains.positive.isEmpty && domains.negative.isEmpty {
                    if genericSeen.insert(selector).inserted { parsed.genericHide.append(selector) }
                } else {
                    let negated = domains.positive.isEmpty
                    let list = negated ? domains.negative : domains.positive
                    let key = (negated ? "-" : "") + list.joined(separator: ",")
                    if parsed.specific[key] == nil {
                        parsed.specificOrder.append(key)
                        parsed.specificDomains[key] = list
                        if negated { parsed.specificNegated.insert(key) }
                    }
                    parsed.specific[key, default: []].append(selector)
                }
                continue
            }
            if text.contains("#?#") || text.contains("#$#") || text.contains("#%#") || text.contains("#@?#") || text.contains("#@$#") {
                parsed.skipped += 1
                continue
            }
            guard let rules = networkRules(text) else { parsed.skipped += 1; continue }
            for rule in rules where seen.insert(rule).inserted {
                if rule.action.type == "block" { parsed.blocks.append(rule) } else { parsed.exceptions.append(rule) }
            }
        }
        return parsed
    }

    static func assemble(_ parsed: Parsed, rejecting invalid: Set<String> = []) -> Result {
        var result = Result(blocks: parsed.blocks, exceptions: parsed.exceptions, skipped: parsed.skipped + invalid.count)
        let blocked = parsed.genericAllowed.union(invalid)
        var batch: [String] = []
        func flush() {
            guard !batch.isEmpty else { return }
            result.cosmetics.append(.hide(batch.joined(separator: ", ")))
            batch.removeAll()
        }
        for selector in parsed.genericHide where !blocked.contains(selector) {
            if let except = parsed.hideExceptions[selector] {
                result.cosmetics.append(.hide(selector, unlessDomain: except.sorted().map { "*" + $0 }))
            } else {
                batch.append(selector)
                if batch.count == 200 { flush() }
            }
        }
        flush()
        for key in parsed.specificOrder {
            let domains = parsed.specificDomains[key]!.map { "*" + $0 }
            let negated = parsed.specificNegated.contains(key)
            let selectors = parsed.specific[key]!.filter { !blocked.contains($0) }
            for start in stride(from: 0, to: selectors.count, by: 200) {
                let chunk = selectors[start..<min(start + 200, selectors.count)].joined(separator: ", ")
                result.cosmetics.append(.hide(chunk, ifDomain: negated ? nil : domains, unlessDomain: negated ? domains : nil))
            }
        }
        return result
    }

    /// Group rules into compilable shards of at most `limit`. WebKit applies `ignore-previous-rules` only within its
    /// own list, so every shard carries all the exceptions after its blocks and cosmetics.
    static func shards(_ result: Result, limit: Int = 35_000) -> [[ContentRule]] {
        let room = max(1_000, limit - result.exceptions.count)
        let body = result.blocks + result.cosmetics
        guard !body.isEmpty else { return [] }
        return stride(from: 0, to: body.count, by: room).map { start in
            Array(body[start..<min(start + room, body.count)]) + result.exceptions
        }
    }

    static func encode(_ rules: [ContentRule]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(rules) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Network filters

    static let typeMap: [String: [String]] = [
        "script": ["script"], "image": ["image"], "stylesheet": ["style-sheet"], "css": ["style-sheet"],
        "font": ["font"], "media": ["media"], "object": ["media"], "xmlhttprequest": ["raw"], "xhr": ["raw"],
        "websocket": ["raw"], "ping": ["ping"], "beacon": ["ping"], "other": ["other"],
        "subdocument": ["document"], "frame": ["document"],
    ]
    static let allTypes = ["image", "style-sheet", "script", "font", "raw", "svg-document", "media", "ping", "other"]
    /// Options that change what a filter does in ways WebKit can't reproduce: the filter is dropped.
    static let unsupportedOptions: Set<String> = [
        "redirect", "redirect-rule", "csp", "removeparam", "queryprune", "rewrite", "replace", "header", "permissions",
        "to", "denyallow", "method", "cookie", "urlskip", "uritransform", "ipaddress", "popup", "popunder", "document", "doc",
        "generichide", "ghide", "elemhide", "ehide", "specifichide", "shide", "genericblock", "inline-script",
        "inline-font", "webrtc", "empty", "mp4", "jsonprune", "urltransform", "strict-first-party", "badfilter", "reason",
    ]

    static func networkRules(_ text: String) -> [ContentRule]? {
        var line = text
        let exception = line.hasPrefix("@@")
        if exception { line.removeFirst(2) }
        var options: [String] = []
        if let dollar = line.lastIndex(of: "$") {
            let tail = line[line.index(after: dollar)...]
            if !tail.isEmpty, !tail.contains("/") || tail.contains("domain=") {
                options = tail.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
                line = String(line[..<dollar])
            }
        }
        // Hosts-file lines: "0.0.0.0 ads.example.com".
        if let host = hostsEntry(line) { line = "||" + host + "^" }

        var types: Set<String>? = nil
        var negatedTypes = Set<String>()
        var loadType: [String]? = nil
        var caseSensitive: Bool? = nil
        var domains: (positive: [String], negative: [String]) = ([], [])
        var frame = false
        var pageAllow = false
        for option in options {
            let parts = option.split(separator: "=", maxSplits: 1).map(String.init)
            var name = parts[0].lowercased()
            let negated = name.hasPrefix("~")
            if negated { name.removeFirst() }
            switch name {
            case "third-party", "3p", "strict3p", "strict-third-party":
                loadType = [negated ? "first-party" : "third-party"]
            case "first-party", "1p", "strict1p":
                loadType = [negated ? "third-party" : "first-party"]
            case "match-case": caseSensitive = true
            case "important", "all": break
            case "domain", "from":
                guard parts.count == 2, let parsed = domainList(parts[1], separator: "|") else { return nil }
                domains = parsed
            case "document", "doc", "elemhide", "ehide", "generichide", "ghide":
                guard exception, !negated else { return nil }
                if name == "document" || name == "doc" { pageAllow = true } else { return nil }
            default:
                if unsupportedOptions.contains(name) { return nil }
                guard let mapped = typeMap[name] else { return nil }
                if name == "subdocument" || name == "frame" { if !negated { frame = true } }
                if negated { negatedTypes.formUnion(mapped) } else { types = (types ?? []).union(mapped) }
            }
        }
        if pageAllow {
            // "@@||site^$document": the whole site is allowlisted.
            guard let host = plainHost(line) else { return nil }
            return [.allow(.init(urlFilter: ".*", ifDomain: ["*" + host]))]
        }
        // A bare fragment like "ad" would match half the web; only keep short patterns that options scope.
        if options.isEmpty && !line.hasPrefix("|") && line.count < 4 { return nil }
        guard let filter = urlFilter(line) else { return nil }
        if filter == ".*" && types == nil && domains.positive.isEmpty && domains.negative.isEmpty && !exception { return nil }

        var resourceTypes: [String]?
        if let types {
            resourceTypes = allTypes.filter { types.contains($0) } + (types.contains("document") ? ["document"] : [])
        } else if !negatedTypes.isEmpty {
            resourceTypes = allTypes.filter { !negatedTypes.contains($0) }
        } else if exception {
            resourceTypes = allTypes   // an exception never reaches the page itself (that would undo its hiding)
        }
        if resourceTypes?.isEmpty == true { return nil }

        var trigger = ContentRule.Trigger(urlFilter: filter, caseSensitive: caseSensitive, resourceType: resourceTypes, loadType: loadType)
        if !domains.positive.isEmpty { trigger.ifDomain = domains.positive.map { "*" + $0 } }
        else if !domains.negative.isEmpty { trigger.unlessDomain = domains.negative.map { "*" + $0 } }

        var rules: [ContentRule] = []
        if frame, let types = resourceTypes, types.contains("document") {
            // Frames: "document" requests from child frames only, never the page's own load.
            var frames = trigger
            frames.resourceType = ["document"]
            frames.loadContext = ["child-frame"]
            rules.append(exception ? .allow(frames) : .block(frames))
            let rest = types.filter { $0 != "document" }
            if rest.isEmpty { return rules }
            trigger.resourceType = rest
        }
        rules.append(exception ? .allow(trigger) : .block(trigger))
        return rules
    }

    static func hostsEntry(_ line: String) -> String? {
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.count >= 2, ["0.0.0.0", "127.0.0.1", "::", "::1"].contains(String(parts[0])) else { return nil }
        let host = String(parts[1]).lowercased()
        guard host != "localhost", host != "0.0.0.0", isDomain(host) else { return nil }
        return host
    }

    /// `||example.com^` -> example.com
    static func plainHost(_ pattern: String) -> String? {
        guard pattern.hasPrefix("||") else { return nil }
        var host = String(pattern.dropFirst(2))
        if host.hasSuffix("^") { host.removeLast() }
        return isDomain(host.lowercased()) ? host.lowercased() : nil
    }

    /// Adblock pattern -> WebKit's regular-expression subset (no alternation, no counted repeats, ASCII only).
    static func urlFilter(_ pattern: String) -> String? {
        if pattern.count > 1 && pattern.hasPrefix("/") && pattern.hasSuffix("/") { return nil }
        guard pattern.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else { return nil }
        var rest = Substring(pattern)
        var out = ""
        if rest.hasPrefix("||") { out = "^[^:]+://+([^/]+\\.)?"; rest = rest.dropFirst(2) }
        else if rest.hasPrefix("|") { out = "^"; rest = rest.dropFirst() }
        var end = false
        if rest.hasSuffix("|") { end = true; rest = rest.dropLast() }
        while rest.hasPrefix("*") { rest = rest.dropFirst() }
        while rest.hasSuffix("*") && !end { rest = rest.dropLast() }
        for character in rest {
            switch character {
            case "*": out += ".*"
            case "^": out += "[^a-zA-Z0-9_.%-]"
            case ".", "+", "?", "(", ")", "[", "]", "{", "}", "\\", "$", "|": out += "\\" + String(character)
            default: out.append(character)
            }
        }
        if end { out += "$" }
        if out.isEmpty { return ".*" }
        if out == "^[^:]+://+([^/]+\\.)?" || out == "^" { return nil }
        return out
    }

    // MARK: Cosmetic filters

    struct Cosmetic { var domains: String; var selector: String; var exception: Bool }

    static func cosmeticParts(_ text: String) -> Cosmetic? {
        for (separator, exception) in [("#@#", true), ("##", false)] {
            guard let range = text.range(of: separator) else { continue }
            let domains = String(text[..<range.lowerBound])
            let selector = String(text[range.upperBound...])
            if domains.contains("#") { return nil }
            return Cosmetic(domains: domains, selector: selector, exception: exception)
        }
        return nil
    }

    static let proceduralMarkers = [
        ":-abp-", ":has-text(", ":contains(", ":xpath(", ":upward(", ":nth-ancestor(", ":remove(", ":remove-attr(",
        ":remove-class(", ":style(", ":matches-css", ":matches-attr(", ":matches-prop(", ":matches-media(",
        ":matches-path(", ":min-text-length(", ":watch-attr(", ":watch-attrs(", ":others(", ":if(", ":if-not(", ":spath(",
        ":-ext-", ">>>",
    ]

    static func validSelector(_ raw: String) -> String? {
        let selector = raw.trimmingCharacters(in: .whitespaces)
        guard !selector.isEmpty, !selector.hasPrefix("+js("), !selector.hasPrefix("^"), !selector.hasPrefix("%"),
              selector.allSatisfy({ $0.isASCII }), !selector.contains("{"), !selector.contains("}") else { return nil }
        let lower = selector.lowercased()
        if proceduralMarkers.contains(where: { lower.contains($0) }) { return nil }
        return selector
    }

    // MARK: Domains

    static func domainList(_ raw: String, separator: Character) -> (positive: [String], negative: [String])? {
        var positive: [String] = []
        var negative: [String] = []
        var dropped = false
        for item in raw.split(separator: separator) {
            var domain = item.trimmingCharacters(in: .whitespaces).lowercased()
            let negated = domain.hasPrefix("~")
            if negated { domain.removeFirst() }
            guard isDomain(domain) else { dropped = true; continue }
            if negated { negative.append(domain) } else { positive.append(domain) }
        }
        // Entity or regex domains (example.*, /re/) can't be expressed. Without a positive domain left the filter
        // would widen to every site (e.g. `*$script,1p,domain=~kat.ai|kat.*` -> all first-party scripts), so drop it.
        if dropped && positive.isEmpty { return nil }
        return (positive, negative)
    }

    static func isDomain(_ text: String) -> Bool {
        guard !text.isEmpty, text.count < 254, !text.hasPrefix("."), !text.hasSuffix("."), text.contains(".") || text == "localhost" else { return false }
        return text.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" || $0 == "." }
    }

    static func withoutBadfilter(_ line: String) -> String? {
        guard let dollar = line.lastIndex(of: "$") else { return nil }
        let options = line[line.index(after: dollar)...].split(separator: ",").map(String.init)
        guard options.contains("badfilter") else { return nil }
        let rest = options.filter { $0 != "badfilter" }
        return String(line[..<dollar]) + (rest.isEmpty ? "" : "$" + rest.joined(separator: ","))
    }
}
