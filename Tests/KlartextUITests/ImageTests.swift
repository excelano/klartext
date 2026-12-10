// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

#if canImport(UIKit)

import Foundation
import Network
import Testing
import UIKit
import WebKit
@testable import KlartextUI
import Klartext

@MainActor
@Suite("Images", .serialized)
struct ImageTests {

    private final class ImageServer: @unchecked Sendable {
        private let listener: NWListener
        private let lock = NSLock()
        private var paths: [String] = []
        private static let gif = Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")!

        init() throws {
            listener = try NWListener(using: .tcp, on: .any)
            listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
            listener.start(queue: .global())
        }

        deinit { listener.cancel() }

        var requested: [String] { lock.withLock { paths.sorted() } }

        func port() async throws -> UInt16 {
            for _ in 0..<100 {
                if let port = listener.port?.rawValue, port != 0 { return port }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw CancellationError()
        }

        private func serve(_ connection: NWConnection) {
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
                let request = String(decoding: data ?? Data(), as: UTF8.self)
                let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                self?.lock.withLock { self?.paths.append(path) }
                let response: Data
                if let query = path.split(separator: "?to=", maxSplits: 1).dropFirst().first, let target = query.removingPercentEncoding {
                    response = Data("HTTP/1.1 302 Found\r\nLocation: \(target)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                } else {
                    response = Data("HTTP/1.1 200 OK\r\nContent-Type: image/gif\r\nContent-Length: \(Self.gif.count)\r\nConnection: close\r\n\r\n".utf8) + Self.gif
                }
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    private final class Seen {
        var loads = 0
        var texts = 0
        var trackers: [Int] = []
        var blockRulesFailed = 0
        var window: UIWindow?
    }

    private func view() -> (WKWebView, EmailHTMLView.Coordinator, Seen) {
        let coordinator = EmailHTMLView.Coordinator()
        let seen = Seen()
        coordinator.onLoad = { _ in seen.loads += 1 }
        coordinator.onText = { seen.texts += 1 }
        coordinator.onTrackers = { seen.trackers.append($0) }
        coordinator.onBlockRulesFailed = { seen.blockRulesFailed += 1 }
        let webView = EmailHTMLView.makeWebView(parts: [], coordinator: coordinator)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        window.isHidden = false
        window.addSubview(webView)
        webView.frame = window.bounds
        seen.window = window
        return (webView, coordinator, seen)
    }

    private func waitUntil(_ webView: WKWebView, _ condition: () async throws -> Bool) async throws {
        for _ in 0..<100 {
            if (try? await condition()) == true { return }
            _ = try? await webView.evaluateJavaScript("0")
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func loaded(_ html: String, images: EmailHTMLView.ImagePolicy, server: ImageServer) async throws -> (requested: [String], seen: Seen, webView: WKWebView) {
        let (webView, coordinator, seen) = view()
        coordinator.render(html: html, images: images, in: webView)
        try await waitUntil(webView) { seen.loads > 0 }
        try await Task.sleep(for: .seconds(1.5))
        return (server.requested, seen, webView)
    }

    nonisolated private static func host(_ source: String) -> String? { URL(string: source)?.host }

    @Test("A decision that loads one host's images loads only that host's")
    func oneHost() async throws {
        let server = try ImageServer()
        let port = try await server.port()
        let html = """
        <img src="http://127.0.0.1:\(port)/a.gif"><img src="http://localhost:\(port)/b.gif">
        <picture><source srcset="http://localhost:\(port)/c.gif"><img src="http://localhost:\(port)/d.gif"></picture>
        <img srcset="http://127.0.0.1:\(port)/e.gif 1x">
        """
        let images = EmailHTMLView.ImagePolicy.perImage({ image in
            image.sources.allSatisfy { Self.host($0) == "127.0.0.1" } ? .load : .leave
        }, loadsAll: false, blockRules: nil)
        let result = try await loaded(html, images: images, server: server)
        #expect(result.requested == ["/a.gif", "/e.gif"])
        #expect(result.seen.texts == 0)
    }

    private static func redirect(_ from: String, to target: String) -> String {
        from + "?to=" + target.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    }

    @Test("Loading some images allows only their hosts: same-host redirects follow, other hosts and CSS backgrounds stay blocked")
    func loadedHostsOnly() async throws {
        let server = try ImageServer()
        let port = try await server.port()
        let near = "http://127.0.0.1:\(port)", far = "http://localhost:\(port)"
        let html = """
        <img src="\(near)/a.gif">
        <div style="width:50px;height:50px;background-image:url(\(far)/bg.gif)"></div>
        <img src="\(Self.redirect(near + "/same", to: near + "/same-target.gif"))">
        <img src="\(Self.redirect(near + "/cross", to: far + "/cross-target.gif"))">
        """
        let images = EmailHTMLView.ImagePolicy.perImage({ image in
            image.sources.allSatisfy { Self.host($0) == "127.0.0.1" } ? .load : .leave
        }, loadsAll: false, blockRules: nil)
        let result = try await loaded(html, images: images, server: server)
        #expect(result.requested.map { $0.split(separator: "?").first.map(String.init) ?? $0 }.sorted() == ["/a.gif", "/cross", "/same", "/same-target.gif"])
    }

    @Test("When the app loads all, a CSS background on another host loads as before")
    func loadsAllBackground() async throws {
        let server = try ImageServer()
        let port = try await server.port()
        let html = #"<img src="http://127.0.0.1:\#(port)/a.gif"><div style="width:50px;height:50px;background-image:url(http://localhost:\#(port)/bg.gif)"></div>"#
        let result = try await loaded(html, images: .perImage({ _ in .load }, loadsAll: true, blockRules: nil), server: server)
        #expect(result.requested == ["/a.gif", "/bg.gif"])
    }

    @Test("Image hosts are taken only from plain URLs, lowercased, deduplicated and capped")
    func allowedHosts() {
        let hosts = EmailHTMLView.Coordinator.allowedHosts(for: [
            "https://img.a.example/x.png", "https://IMG.A.EXAMPLE:8443/y.png", "http://b.example/z.png",
            "cid:x", "https://bad host/", "https://xn--bcher-kva.example/q.png", "https://[::1]/v.png",
            "https://user@c.example/u.png", "https://u:p@d.example/p.png", #"https://e.example\f.example/b.png"#,
            "https://g.example/a b.png", "https://h.example/\tx.png", "ftp://i.example/x.png",
        ])
        #expect(hosts.hosts == ["img.a.example", "b.example", "xn--bcher-kva.example"])
        #expect(hosts.dropped == 0)
        let many = EmailHTMLView.Coordinator.allowedHosts(for: (0..<500).map { "https://h\($0).example/x.png" })
        #expect(many.hosts.count == EmailHTMLView.Coordinator.maximumImageHosts)
        #expect(many.dropped == 500 - EmailHTMLView.Coordinator.maximumImageHosts)
    }

    @Test("Image host rules escape the host and match it exactly, never a longer host or one behind a user name")
    func hostRules() {
        #expect(EmailHTMLView.Coordinator.hostRules(for: ["img.a.example"]) == [
            #"{"trigger":{"url-filter":"^https?://img\\.a\\.example/","resource-type":["image"]},"action":{"type":"ignore-previous-rules"}}"#,
            #"{"trigger":{"url-filter":"^https?://img\\.a\\.example:[0-9]+/","resource-type":["image"]},"action":{"type":"ignore-previous-rules"}}"#,
        ])
    }

    @Test("Block rules that ignore every rule before them cannot lift Klartext's blocks")
    func blockRulesCannotLift() async throws {
        let server = try ImageServer()
        let port = try await server.port()
        let html = #"<img src="http://127.0.0.1:\#(port)/a.gif"><img src="http://localhost:\#(port)/left.gif"><div style="width:50px;height:50px;background-image:url(http://localhost:\#(port)/bg.gif)"></div>"#
        let rules = #"[{"trigger":{"url-filter":"never-matches"},"action":{"type":"block"}},{"trigger":{"url-filter":".*"},"action":{"type":"ignore-previous-rules"}}]"#
        let images = EmailHTMLView.ImagePolicy.perImage({ image in
            image.sources.allSatisfy { Self.host($0) == "127.0.0.1" } ? .load : .leave
        }, loadsAll: false, blockRules: rules)
        let result = try await loaded(html, images: images, server: server)
        #expect(result.requested == ["/a.gif"])
    }

    @Test("Rendering again with the same inputs neither reloads, recompiles nor reports the count again")
    func sameInputs() async throws {
        let (webView, coordinator, seen) = view()
        var compiled = 0
        let compile = coordinator.compileRules
        coordinator.compileRules = { identifier, rules, done in
            compiled += 1
            compile(identifier, rules, done)
        }
        let html = #"<p>Hi</p><img src="https://a.example/x.png"><img src="https://t.example/o.gif">"#
        let images = EmailHTMLView.ImagePolicy.perImage({ $0.sources[0].contains("t.example") ? .tracker : .load }, loadsAll: false, blockRules: "[]")
        coordinator.render(html: html, images: images, in: webView)
        try await waitUntil(webView) { seen.loads == 1 }
        let compiledFirst = compiled
        for _ in 0..<5 {
            coordinator.render(html: html, images: images, in: webView)
        }
        try await Task.sleep(for: .seconds(1.5))
        #expect(seen.loads == 1)
        #expect(seen.trackers == [1])
        #expect(compiled == compiledFirst)
    }

    @Test("When Klartext's rules do not compile, rendering the same inputs again shows the text once and compiles nothing more")
    func compileFailureOnce() async throws {
        let (webView, coordinator, seen) = view()
        var compiled = 0
        coordinator.compileRules = { _, _, done in
            compiled += 1
            done(nil)
        }
        let html = #"<p>Hi</p><img src="https://a.example/x.png">"#
        let images = EmailHTMLView.ImagePolicy.perImage({ _ in .load }, loadsAll: false, blockRules: nil)
        coordinator.render(html: html, images: images, in: webView)
        try await waitUntil(webView) { seen.loads == 1 }
        let compiledFirst = compiled
        for _ in 0..<5 {
            coordinator.render(html: html, images: images, in: webView)
        }
        try await Task.sleep(for: .seconds(1.5))
        #expect(seen.loads == 1)
        #expect(seen.texts == 1)
        #expect(seen.trackers == [0])
        #expect(compiled == compiledFirst)
    }

    private static func identifiers() async -> [String] {
        await withCheckedContinuation { done in
            WKContentRuleListStore.default().getAvailableContentRuleListIdentifiers { done.resume(returning: $0 ?? []) }
        }
    }

    private static func compile(_ identifier: String) async -> Bool {
        await withCheckedContinuation { done in
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: identifier,
                encodedContentRuleList: #"[{"trigger":{"url-filter":"never-matches"},"action":{"type":"block"}}]"#
            ) { list, _ in done.resume(returning: list != nil) }
        }
    }

    @Test("The first render of a process removes stale hash-named rule lists and still blocks as before")
    func staleRulesSwept() async throws {
        for identifier in ["klartext-image-hosts-stale", "klartext-block-rules-stale", "klartext-test-kept"] {
            #expect(await Self.compile(identifier))
        }
        EmailHTMLView.Coordinator.staleRuleSweep = nil
        let server = try ImageServer()
        let port = try await server.port()
        let html = #"<img src="http://127.0.0.1:\#(port)/a.gif"><div style="width:50px;height:50px;background-image:url(http://localhost:\#(port)/bg.gif)"></div>"#
        let rules = #"[{"trigger":{"url-filter":"never-matches"},"action":{"type":"block"}}]"#
        let images = EmailHTMLView.ImagePolicy.perImage({ _ in .load }, loadsAll: false, blockRules: rules)
        let result = try await loaded(html, images: images, server: server)
        #expect(result.requested == ["/a.gif"])
        let left = await Self.identifiers()
        #expect(!left.contains("klartext-image-hosts-stale"))
        #expect(!left.contains("klartext-block-rules-stale"))
        #expect(left.contains("klartext-test-kept"))
        #expect(left.contains { $0.hasPrefix("klartext-image-hosts-") })
        WKContentRuleListStore.default().removeContentRuleList(forIdentifier: "klartext-test-kept") { _ in }
    }

    @Test("A per-image page whose process dies twice is shown as text, however often it is rendered again between deaths")
    func relaunchLimit() async throws {
        let (webView, coordinator, seen) = view()
        let html = #"<p id="p">Hello <b>there</b></p>"#
        let images = EmailHTMLView.ImagePolicy.perImage({ _ in .load }, loadsAll: false, blockRules: nil)
        coordinator.render(html: html, images: images, in: webView)
        for expected in [1, 2, 3] {
            if expected > 1 {
                coordinator.render(html: html, images: images, in: webView)
                try await Task.sleep(for: .milliseconds(300))
                webView.perform(NSSelectorFromString("_killWebContentProcess"))
            }
            try await waitUntil(webView) { seen.loads == expected }
            #expect(seen.loads == expected)
        }
        for _ in 0..<3 {
            coordinator.render(html: html, images: images, in: webView)
        }
        try await Task.sleep(for: .seconds(1.5))
        #expect(seen.loads == 3)
        #expect(seen.texts == 1)
        #expect(try await webView.evaluateJavaScript("document.getElementById('p') === null && document.querySelector('pre').textContent.indexOf('Hello there') >= 0") as? Bool == true)
    }

    @Test("Trackers are left out and their count reaches the callback")
    func trackerCount() async throws {
        let server = try ImageServer()
        let port = try await server.port()
        let html = #"<img src="http://127.0.0.1:\#(port)/photo.gif"><img src="http://127.0.0.1:\#(port)/open.gif">"#
        let images = EmailHTMLView.ImagePolicy.perImage({ $0.sources.first?.hasSuffix("open.gif") == true ? .tracker : .load }, loadsAll: false, blockRules: nil)
        let result = try await loaded(html, images: images, server: server)
        #expect(result.requested == ["/photo.gif"])
        #expect(result.seen.trackers == [1])
    }

    @Test("The app's block rules stop an image the decision loads")
    func blockRules() async throws {
        let server = try ImageServer()
        let port = try await server.port()
        let html = #"<img src="http://127.0.0.1:\#(port)/photo.gif"><img src="http://127.0.0.1:\#(port)/hop/t.gif">"#
        let rules = #"[{"trigger":{"url-filter":"/hop/"},"action":{"type":"block"}}]"#
        let result = try await loaded(html, images: .perImage({ _ in .load }, loadsAll: false, blockRules: rules), server: server)
        #expect(result.requested == ["/photo.gif"])
        #expect(result.seen.blockRulesFailed == 0)
    }

    @Test("Block rules that do not compile render the page with every remote load blocked, and the app hears of it")
    func brokenBlockRules() async throws {
        let server = try ImageServer()
        let port = try await server.port()
        let html = #"<p id="p">Hello</p><img src="http://127.0.0.1:\#(port)/photo.gif">"#
        let result = try await loaded(html, images: .perImage({ _ in .load }, loadsAll: false, blockRules: "not rules"), server: server)
        #expect(result.requested.isEmpty)
        #expect(result.seen.texts == 0)
        #expect(result.seen.blockRulesFailed == 1)
        #expect(try await result.webView.evaluateJavaScript("document.getElementById('p') !== null") as? Bool == true)
    }

    @Test("The remote-content switch loads every image but Klartext's pixels when on, and none when off")
    func remoteContentSwitch() async throws {
        let server = try ImageServer()
        let port = try await server.port()
        let html = #"<img src="http://127.0.0.1:\#(port)/a.gif"><img src="http://localhost:\#(port)/b.gif"><img src="http://localhost:\#(port)/p.gif" width="1" height="1">"#
        let on = try await loaded(html, images: .remoteContent(allowed: true), server: server)
        #expect(on.requested == ["/a.gif", "/b.gif"])
        let off = try await loaded(html.replacingOccurrences(of: ".gif", with: ".png"), images: .remoteContent(allowed: false), server: server)
        #expect(off.requested == ["/a.gif", "/b.gif"])
    }

    @Test("A new decision that changes the page reloads it, and one that does not leaves it")
    func reloadOnChange() async throws {
        let (webView, coordinator, seen) = view()
        let html = #"<p>Hi</p><img src="https://a.example/x.png">"#
        coordinator.render(html: html, images: .perImage({ _ in .leave }, loadsAll: false, blockRules: nil), in: webView)
        try await waitUntil(webView) { seen.loads == 1 }
        coordinator.render(html: html, images: .perImage({ _ in .tracker }, loadsAll: false, blockRules: nil), in: webView)
        try await Task.sleep(for: .seconds(1))
        #expect(seen.loads == 1)
        #expect(seen.trackers == [0, 1])
        coordinator.render(html: html, images: .perImage({ _ in .load }, loadsAll: false, blockRules: nil), in: webView)
        try await waitUntil(webView) { seen.loads == 2 }
        #expect(seen.loads == 2)
        #expect(seen.trackers == [0, 1, 0])
    }
}

#endif
