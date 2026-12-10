import XCTest
import Foundation

/// G-k079e6d8f: a configured custom URL scheme opens a Terminal tile running a host command. Only configured, valid,
/// non-reserved schemes match; the URL is checked for length and control characters; and it reaches the shell only
/// as one single-quoted word, whatever it holds.
final class URLHandlerPolicyTests: XCTestCase {
    private let handler = URLHandlerSpec(scheme: "myapp", host: nil, command: "/usr/local/bin/tool --open {url}", title: "Tool")

    func testOnlyAWellFormedUnreservedSchemeIsValid() {
        for good in ["myapp", "x-tool", "a1", "my.app+v2", "zz", String(repeating: "a", count: 32)] {
            XCTAssertTrue(URLHandlerPolicy.validScheme(good), good)
        }
        for bad in ["http", "https", "javascript", "file", "data", "about", "blob", "tel", "mailto", "ftp", "ws", "wss",
                    "vbscript", "a", "", "1app", "-app", "My", "MYAPP", "my_app", "my app", "my:app", "my/app",
                    String(repeating: "a", count: 33), "app\u{0}", "äpp"] {
            XCTAssertFalse(URLHandlerPolicy.validScheme(bad), bad)
        }
    }

    func testAURLMatchesOnlyAConfiguredSchemeCaseInsensitively() {
        let handlers = [handler]
        XCTAssertEqual(URLHandlerPolicy.match("myapp://open?id=1", handlers: handlers)?.url, "myapp://open?id=1")
        XCTAssertEqual(URLHandlerPolicy.match("MyApp://open", handlers: handlers)?.handler, handler)
        XCTAssertEqual(URLHandlerPolicy.match("myapp:bare", handlers: handlers)?.url, "myapp:bare")
        for bad: Any? in ["other://x", "https://example.com", "javascript:alert(1)", "file:///etc/passwd", "data:text/html,x",
                          "about:blank", "ftp://example.com", "myapp", "//myapp:x", " myapp://x", "myapp//x", "", nil, 42,
                          ["url": "myapp://x"]] {
            XCTAssertNil(URLHandlerPolicy.match(bad, handlers: handlers), String(describing: bad))
        }
        XCTAssertNil(URLHandlerPolicy.match("myapp://x", handlers: []), "nothing configured, nothing matches")
        let reserved = URLHandlerSpec(scheme: "javascript", host: nil, command: "x {url}", title: nil)
        XCTAssertNil(URLHandlerPolicy.match("javascript:alert(1)", handlers: [reserved]), "a reserved scheme never matches")
        let noPlaceholder = URLHandlerSpec(scheme: "myapp", host: nil, command: "tool --open", title: nil)
        XCTAssertNil(URLHandlerPolicy.match("myapp://x", handlers: [noPlaceholder]), "a command without {url} is unusable")
    }

    func testAURLWithControlCharactersOrTooLongIsRefused() {
        let handlers = [handler]
        for c in [0x00, 0x09, 0x0A, 0x0D, 0x1B, 0x1F, 0x7F] {
            let raw = "myapp://x" + String(UnicodeScalar(UInt8(c))) + "y"
            XCTAssertNil(URLHandlerPolicy.match(raw, handlers: handlers), "control 0x\(String(c, radix: 16))")
        }
        let limit = "myapp://" + String(repeating: "a", count: URLHandlerPolicy.maxURLBytes - 8)
        XCTAssertNotNil(URLHandlerPolicy.match(limit, handlers: handlers), "2048 bytes is allowed")
        XCTAssertNil(URLHandlerPolicy.match(limit + "a", handlers: handlers), "2049 bytes is not")
        XCTAssertNil(URLHandlerPolicy.match("myapp://" + String(repeating: "é", count: 1021), handlers: handlers),
                     "the limit counts UTF-8 bytes")
    }

    /// The POSIX shell's own reading of a command line made of plain words, single-quoted strings and backslash
    /// escapes and double-quoted strings without expansions. Any other shell syntax (unquoted `$`, backtick, `;`, `|`,
    /// `&`, `<`, `>`, `(`, `)`, newline, glob or comment)
    /// fails the test: in what the URL produces, none may appear outside quotes.
    private func words(_ line: String) throws -> [String] {
        var words: [String] = [], current = "", inWord = false
        var chars = Array(line)[...]
        while let c = chars.popFirst() {
            switch c {
            case " ":
                if inWord { words.append(current); current = ""; inWord = false }
            case "'":
                inWord = true
                guard let end = chars.firstIndex(of: "'") else { throw NSError(domain: "unterminated quote", code: 1) }
                current += String(chars[chars.startIndex..<end]); chars = chars[(end + 1)...]
            case "\\":
                inWord = true
                guard let next = chars.popFirst() else { throw NSError(domain: "trailing backslash", code: 2) }
                current.append(next)
            case "\"":
                inWord = true
                guard let end = chars.firstIndex(of: "\"") else { throw NSError(domain: "unterminated dquote", code: 4) }
                let inner = String(chars[chars.startIndex..<end]); chars = chars[(end + 1)...]
                if inner.contains(where: { "$`\\".contains($0) }) { throw NSError(domain: "expansion in dquote", code: 5) }
                current += inner
            case "$", "`", ";", "|", "&", "<", ">", "(", ")", "\n", "*", "?", "[", "#", "~":
                throw NSError(domain: "unquoted shell syntax \(c)", code: 3)
            default:
                inWord = true; current.append(c)
            }
        }
        if inWord { words.append(current) }
        return words
    }

    func testTheURLReachesTheShellAsExactlyOneWord() throws {
        let payloads = [
            "myapp://open?id=1&x=2", "myapp://x';rm -rf ~;'", "myapp://$(touch /tmp/pwned)", "myapp://`id`",
            "myapp://a\"b\"c", "myapp://a'b'c", "myapp://''", "myapp://'", "myapp://x;reboot", "myapp://x|cat /etc/passwd",
            "myapp://x&&id", "myapp://${HOME}", "myapp://x>out", "myapp://\\'", "myapp://x\\", "myapp://*?[a]#~",
            "myapp://'\\''$(id)'\\''", "myapp://ünï ćødé 🚀", "myapp://a b  c",
        ]
        for url in payloads {
            let match = try XCTUnwrap(URLHandlerPolicy.match(url, handlers: [handler]), url)
            let line = URLHandlerPolicy.command(for: match.handler, url: match.url)
            XCTAssertEqual(try words(line), ["/usr/local/bin/tool", "--open", url], line)
            // The Terminal runs it as `sh -lc '<line>'` on the host: both layers give the URL back as one word.
            let outer = try words(TUICommandBuilder.loginExecCommand(for: line))
            XCTAssertEqual(outer.count, 3, line)
            XCTAssertEqual(Array(outer.prefix(2)), ["sh", "-lc"])
            XCTAssertEqual(try words(outer[2]), ["/usr/local/bin/tool", "--open", url], line)
        }
        XCTAssertEqual(URLHandlerPolicy.quoted("a'b"), #"'a'\''b'"#)
        XCTAssertEqual(URLHandlerPolicy.quoted(""), "''")
    }

    func testEveryPlaceholderIsReplaced() throws {
        let twice = URLHandlerSpec(scheme: "myapp", host: nil, command: "tool {url} --log {url}", title: nil)
        let line = URLHandlerPolicy.command(for: twice, url: "myapp://x;id")
        XCTAssertEqual(try words(line), ["tool", "myapp://x;id", "--log", "myapp://x;id"])
    }

    func testTheConfigAcceptsHandlersAndRefusesBadOnes() throws {
        let good = #"{"urlHandlers":[{"scheme":"myapp","host":"box","command":"tool --open {url}","title":"Tool"}]}"#
        let config = try Config.decode(Data(good.utf8))
        XCTAssertEqual(config.urlHandlers, [URLHandlerSpec(scheme: "myapp", host: "box", command: "tool --open {url}", title: "Tool")])
        XCTAssertNil(try Config.decode(Data("{}".utf8)).urlHandlers, "none by default")
        for bad in [#"{"urlHandlers":[{"scheme":"https","command":"x {url}"}]}"#,
                    #"{"urlHandlers":[{"scheme":"javascript","command":"x {url}"}]}"#,
                    #"{"urlHandlers":[{"scheme":"MyApp","command":"x {url}"}]}"#,
                    #"{"urlHandlers":[{"scheme":"my app","command":"x {url}"}]}"#,
                    #"{"urlHandlers":[{"scheme":"myapp","command":"x"}]}"#,
                    #"{"urlHandlers":[{"scheme":"myapp","command":"x {url}"},{"scheme":"myapp","command":"y {url}"}]}"#] {
            XCTAssertThrowsError(try Config.decode(Data(bad.utf8)), bad)
        }
    }

    func testTheBridgeLearnsOnlyValidConfiguredSchemes() {
        let handlers = [handler, URLHandlerSpec(scheme: "javascript", host: nil, command: "x {url}", title: nil),
                        URLHandlerSpec(scheme: "other", host: nil, command: "y {url}", title: nil), handler]
        XCTAssertEqual(URLHandlerPolicy.schemes(handlers), ["myapp", "other"])
        XCTAssertTrue(URLHandlerPolicy.bridgeSchemesScript(handlers).contains(#"["myapp","other"]"#))
        XCTAssertTrue(URLHandlerPolicy.bridgeSchemesScript([]).contains("Object.freeze([])"))
    }
}
