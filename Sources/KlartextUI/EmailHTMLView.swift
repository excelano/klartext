// EmailHTMLView.swift
// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// Renders an email's HTML faithfully — the sender's own design — in a sandboxed
// web view. This is the rich path; `EmailTextView` is the compact one.
//
//   • `cid:` inline images are served from the message's own parts on device, so
//     embedded logos and screenshots render without any network access. They are
//     not http(s), so the remote block never touches them (see CIDSchemeHandler).
//   • The canvas is forced light. Email HTML is authored for a white background;
//     senders set dark text and rarely supply a background, so a dark-mode tray
//     would render plain mail dark-on-dark. We render the way Apple Mail does.
//
// View identity: the cid scheme handler is bound to the web view's configuration
// at creation, which cannot be re-registered. Callers showing a different message
// in the same place must give this view a stable `.id(messageIdentifier)` so
// SwiftUI rebuilds it (a fresh configuration + handler) when the message changes.
// `identity` names the message too, so a new page for the same message keeps the
// reader's scroll position.

#if canImport(UIKit)

import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit
import CryptoKit
import os
import Klartext

public struct EmailHTMLView: UIViewRepresentable {
    private let content: EmailContent
    private let images: ImagePolicy
    private let identity: AnyHashable?
    private let allowsTextSelection: Bool
    private let onLink: (@MainActor (EmailLink) -> Void)?
    private let onLoad: (@MainActor (EmailPage) -> Void)?
    private let onText: (@MainActor () -> Void)?
    private let onTrackers: (@MainActor (Int) -> Void)?
    private let onBlockRulesFailed: (@MainActor () -> Void)?

    public init(
        content: EmailContent,
        allowRemoteContent: Bool = false,
        identity: AnyHashable? = nil,
        allowsTextSelection: Bool = true,
        onLink: (@MainActor (EmailLink) -> Void)? = nil,
        onLoad: (@MainActor (EmailPage) -> Void)? = nil,
        onText: (@MainActor () -> Void)? = nil
    ) {
        self.init(
            content: content,
            images: .remoteContent(allowed: allowRemoteContent),
            identity: identity,
            allowsTextSelection: allowsTextSelection,
            onLink: onLink,
            onLoad: onLoad,
            onText: onText,
            onTrackers: nil,
            onBlockRulesFailed: nil
        )
    }

    public init(
        content: EmailContent,
        images: @escaping @Sendable (ImageElement) -> ImageDecision,
        loadsAll: Bool,
        blockRules: String? = nil,
        identity: AnyHashable? = nil,
        allowsTextSelection: Bool = true,
        onLink: (@MainActor (EmailLink) -> Void)? = nil,
        onLoad: (@MainActor (EmailPage) -> Void)? = nil,
        onText: (@MainActor () -> Void)? = nil,
        onTrackers: (@MainActor (Int) -> Void)? = nil,
        onBlockRulesFailed: (@MainActor () -> Void)? = nil
    ) {
        self.init(
            content: content,
            images: .perImage(images, loadsAll: loadsAll, blockRules: blockRules),
            identity: identity,
            allowsTextSelection: allowsTextSelection,
            onLink: onLink,
            onLoad: onLoad,
            onText: onText,
            onTrackers: onTrackers,
            onBlockRulesFailed: onBlockRulesFailed
        )
    }

    private init(
        content: EmailContent,
        images: ImagePolicy,
        identity: AnyHashable?,
        allowsTextSelection: Bool,
        onLink: (@MainActor (EmailLink) -> Void)?,
        onLoad: (@MainActor (EmailPage) -> Void)?,
        onText: (@MainActor () -> Void)?,
        onTrackers: (@MainActor (Int) -> Void)?,
        onBlockRulesFailed: (@MainActor () -> Void)?
    ) {
        self.content = content
        self.images = images
        self.identity = identity
        self.allowsTextSelection = allowsTextSelection
        self.onLink = onLink
        self.onLoad = onLoad
        self.onText = onText
        self.onTrackers = onTrackers
        self.onBlockRulesFailed = onBlockRulesFailed
    }

    struct ImagePolicy: Sendable {
        let decide: @Sendable (ImageElement) -> ImageDecision
        let loadsAll: Bool
        let blockRules: String?
        let remoteContent: Bool?

        static func remoteContent(allowed: Bool) -> ImagePolicy {
            ImagePolicy(decide: ImageDecision.remoteContent(allowed: allowed), loadsAll: allowed, blockRules: nil, remoteContent: allowed)
        }

        static func perImage(_ decide: @escaping @Sendable (ImageElement) -> ImageDecision, loadsAll: Bool, blockRules: String?) -> ImagePolicy {
            ImagePolicy(decide: decide, loadsAll: loadsAll, blockRules: blockRules, remoteContent: nil)
        }
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeUIView(context: Context) -> WKWebView {
        Self.makeWebView(parts: content.parts, textSelection: allowsTextSelection, coordinator: context.coordinator)
    }

    static func makeWebView(parts: [EmailPart], textSelection: Bool = true, coordinator: Coordinator) -> WKWebView {
        // The cid handler must be registered on the configuration before the web
        // view is created, and the configuration cannot be reused. Build both
        // fresh here and retain the handler on the coordinator for the view's life.
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.isTextInteractionEnabled = textSelection
        let cidHandler = CIDSchemeHandler(parts: parts)
        configuration.setURLSchemeHandler(cidHandler, forURLScheme: "cid")
        coordinator.cidHandler = cidHandler
        configuration.userContentController.addUserScript(WKUserScript(
            source: Coordinator.linkScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .defaultClient
        ))
        configuration.userContentController.add(coordinator, contentWorld: .defaultClient, name: Coordinator.linkMessage)
        configuration.userContentController.add(coordinator, contentWorld: .defaultClient, name: Coordinator.copyMessage)

        let webView = PageWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = coordinator
        webView.allowsLinkPreview = false
        webView.refuseDrags()
        // Force light: opaque white canvas in a forced-light context so plain
        // text-as-HTML can't come out dark-on-dark and a sender's own dark Web
        // View backdrop never shows through. The document declares
        // color-scheme: light too (see prepared()).
        webView.isOpaque = true
        webView.backgroundColor = .white
        webView.scrollView.backgroundColor = .white
        webView.overrideUserInterfaceStyle = .light
        return webView
    }

    public func updateUIView(_ webView: WKWebView, context: Context) {
        let preferences = webView.configuration.preferences
        if preferences.isTextInteractionEnabled != allowsTextSelection {
            preferences.isTextInteractionEnabled = allowsTextSelection
            if !allowsTextSelection {
                webView.evaluateJavaScript("getSelection().removeAllRanges()")
            }
        }
        context.coordinator.onLink = onLink
        context.coordinator.onLoad = onLoad
        context.coordinator.onText = onText
        context.coordinator.onTrackers = onTrackers
        context.coordinator.onBlockRulesFailed = onBlockRulesFailed
        context.coordinator.render(
            html: documentHTML,
            images: images,
            identity: identity,
            in: webView
        )
    }

    /// The HTML to render: the message's own HTML when present, otherwise its
    /// plain text wrapped in a minimal document so the rich view never shows blank
    /// for a text-only message. (`EmailTextView` is the better choice there.)
    private var documentHTML: String {
        if let html = content.html, !html.isEmpty { return html }
        return Self.textDocument(content.plainText ?? "")
    }

    nonisolated fileprivate static func textDocument(_ text: String) -> String {
        let escaped = text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return #"<pre style="white-space:pre-wrap;word-wrap:break-word;font:-apple-system-body;">"#
            + escaped + "</pre>"
    }

    /// Tracks the last render so an unrelated SwiftUI update doesn't reload the
    /// page when nothing it cares about changed. Only a new body, a flip of the
    /// remote-content gate, or a decision that changes the page or its rules
    /// reloads, and a reload for the same `identity` puts the reader back where
    /// they were.
    /// Also the navigation delegate, routing tapped links out to the browser.
    public final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        /// Retains the cid handler for the web view's lifetime. The configuration
        /// holds it weakly enough that losing this reference silently breaks
        /// inline images.
        var cidHandler: CIDSchemeHandler?
        var onLink: (@MainActor (EmailLink) -> Void)?
        var onLoad: (@MainActor (EmailPage) -> Void)?
        var onText: (@MainActor () -> Void)?
        var onTrackers: (@MainActor (Int) -> Void)?
        var onBlockRulesFailed: (@MainActor () -> Void)?
        var pasteboard = UIPasteboard.general

        private var lastHTML: String?
        private var lastImages: ImagePolicy?
        private var lastIdentity: AnyHashable?
        private var shown: Shown?
        private var reportedTrackers: Int?
        private var keptOffset: CGPoint?
        private var tappedLink: EmailLink?
        private(set) var load = 0
        private(set) var navigation: WKNavigation?
        private var terminations = 0
        private var lastTermination: TimeInterval?
        var crashWindow: TimeInterval = 60
        var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        private var preparing = 0

        /// Compiles the content rules a page loads under; tests can delay it.
        var compileRules: (_ identifier: String, _ rules: String, _ done: @escaping (WKContentRuleList?) -> Void) -> Void = {
            identifier, rules, done in
            nonisolated(unsafe) let done = done
            Task { @MainActor in
                await Coordinator.staleRulesSwept()
                WKContentRuleListStore.default().compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: rules) { list, error in
                    if let error {
                        Coordinator.log.error("Content rules \(identifier, privacy: .public) did not compile: \(error.localizedDescription, privacy: .public)")
                    }
                    done(list)
                }
            }
        }

        private static let log = Logger(subsystem: "Klartext", category: "EmailHTMLView")

        private enum Shown: Equatable {
            case page(PageBasis)
            case text(String)
            case textFor(PageBasis)
        }

        private struct PageBasis: Equatable {
            let page: String
            let loadsAll: Bool
            let hosts: [String]
            let blockRules: String?
        }

        private static func identifier(_ name: String, for rules: String) -> String {
            name + "-" + SHA256.hash(data: Data(rules.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        }

        static let maximumImageHosts = 100

        @MainActor static var staleRuleSweep: Task<Void, Never>?

        private static let hashedRulePrefixes = ["klartext-image-hosts-", "klartext-block-rules-"]

        @MainActor static func staleRulesSwept() async {
            if staleRuleSweep == nil {
                staleRuleSweep = Task { @MainActor in
                    let store = WKContentRuleListStore.default()!
                    let identifiers = await withCheckedContinuation { done in
                        store.getAvailableContentRuleListIdentifiers { done.resume(returning: $0 ?? []) }
                    }
                    for identifier in identifiers where hashedRulePrefixes.contains(where: identifier.hasPrefix) {
                        await withCheckedContinuation { done in
                            store.removeContentRuleList(forIdentifier: identifier) { _ in done.resume() }
                        }
                    }
                }
            }
            await staleRuleSweep?.value
        }

        static func allowedHosts(for sources: [String]) -> (hosts: [String], dropped: Int) {
            var hosts: [String] = []
            for source in sources where !source.unicodeScalars.contains(where: { $0 == "\\" || $0.properties.isWhitespace || $0.value < 0x20 }) {
                guard let url = URL(string: source),
                      let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                      url.user == nil, url.password == nil,
                      let host = url.host?.lowercased(), !host.isEmpty,
                      host.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "." || $0 == "-" }),
                      !hosts.contains(host) else { continue }
                hosts.append(host)
            }
            return (Array(hosts.prefix(maximumImageHosts)), max(0, hosts.count - maximumImageHosts))
        }

        static func hostRules(for hosts: [String]) -> [String] {
            hosts.flatMap { host -> [String] in
                let escaped = host.replacingOccurrences(of: ".", with: #"\\."#)
                return ["/", ":[0-9]+/"].map { end in
                    #"{"trigger":{"url-filter":"^https?://\#(escaped)\#(end)","resource-type":["image"]},"action":{"type":"ignore-previous-rules"}}"#
                }
            }
        }

        static let linkMessage = "klartextLink"
        static let copyMessage = "klartextCopy"

        /// Reports taps and copies to the app. Everything it calls is taken from the
        /// prototypes before the page exists, so a named element cannot shadow it.
        static let linkScript = """
        (function () {
          var closest = Element.prototype.closest;
          var getAttribute = Element.prototype.getAttribute;
          var querySelectorAll = Document.prototype.querySelectorAll;
          var forEach = Array.prototype.forEach;
          var push = Array.prototype.push;
          var preventDefault = Event.prototype.preventDefault;
          var addEventListener = EventTarget.prototype.addEventListener;
          var getter = function (type, name) { return Object.getOwnPropertyDescriptor(type.prototype, name).get; };
          var target = getter(Event, 'target');
          var baseURI = getter(Node, 'baseURI');
          var textContent = getter(Node, 'textContent');
          var innerText = getter(HTMLElement, 'innerText');
          var anchorHref = getter(HTMLAnchorElement, 'href');
          var svgHref = getter(SVGAElement, 'href');
          var animVal = getter(SVGAnimatedString, 'animVal');
          var getSelection = Document.prototype.getSelection;
          var selectionText = Selection.prototype.toString;
          var page = document;
          var links = window.webkit.messageHandlers.\(linkMessage);
          var copies = window.webkit.messageHandlers.\(copyMessage);
          var judgedName = '\(Klartext.judgedTextAttribute)';

          function link(anchor) {
            var raw = anchor instanceof HTMLAnchorElement ? anchorHref.call(anchor)
              : anchor instanceof SVGAElement ? animVal.call(svgHref.call(anchor))
              : getAttribute.call(anchor, 'href');
            var href;
            try { href = new URL(raw, baseURI.call(page)).href; } catch (error) { href = raw; }
            return { href: href, judged: getAttribute.call(anchor, judgedName) };
          }
          function report(event) {
            var element = target.call(event);
            var anchor = element instanceof Element ? closest.call(element, 'a[href]') : null;
            if (!anchor) { return; }
            var found = link(anchor);
            var shown = anchor instanceof HTMLElement ? innerText.call(anchor) : textContent.call(anchor);
            links.postMessage(found.judged !== null
              ? { href: found.href, text: found.judged, judged: true }
              : { href: found.href, text: shown || '', judged: false });
          }
          function copy(event) {
            preventDefault.call(event);
            copies.postMessage(selectionText.call(getSelection.call(page)));
          }
          addEventListener.call(page, 'click', report, true);
          addEventListener.call(page, 'auxclick', report, true);
          addEventListener.call(page, 'copy', copy, true);
          addEventListener.call(page, 'cut', copy, true);
          window.klartextJudgedTexts = function (address) {
            var texts = [];
            forEach.call(querySelectorAll.call(page, 'a[href]'), function (anchor) {
              var found = link(anchor);
              if (found.href === address) { push.call(texts, found.judged); }
            });
            return texts;
          };
        })();
        """

        private static let blockAllRules = """
        {"trigger":{"url-filter":".*"},"action":{"type":"block"}},\
        {"trigger":{"url-filter":"^about:"},"action":{"type":"ignore-previous-rules"}},\
        {"trigger":{"url-filter":"^cid:"},"action":{"type":"ignore-previous-rules"}},\
        {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}}
        """

        private static let remoteImagesRule = """
        {"trigger":{"url-filter":"^https?://","resource-type":["image"]},"action":{"type":"ignore-previous-rules"}}
        """

        func render(html: String, images: ImagePolicy, identity: AnyHashable? = nil, in webView: WKWebView) {
            if let allowed = images.remoteContent, lastHTML == html, lastImages?.remoteContent == allowed { return }
            if lastHTML != html || images.remoteContent != nil {
                terminations = 0
            } else if terminations >= 2 {
                return
            }
            lastHTML = html
            lastImages = images

            preparing += 1
            let ticket = preparing
            Task { [weak webView] in
                let page = await Task.detached(priority: .userInitiated) {
                    Self.prepared(html, images: images.decide)
                }.value
                guard let webView, ticket == self.preparing else { return }
                self.show(page, html: html, images: images, identity: identity, ticket: ticket, in: webView)
            }
        }

        /// Loads a prepared page under the content rules for remote images, or the
        /// message as text when it could not be prepared, unless a newer render took
        /// over while the rules compiled.
        private func show(_ page: PreparedPage?, html: String, images: ImagePolicy, identity: AnyHashable?, ticket: Int, in webView: WKWebView) {
            let perImage = images.remoteContent == nil
            guard let page else {
                if !(perImage && shown == .text(html)) {
                    showText(of: html, ticket: ticket, in: webView)
                }
                return
            }
            let (hosts, dropped) = images.loadsAll ? ([], 0) : Self.allowedHosts(for: page.loadedSources)
            let basis = PageBasis(page: page.html, loadsAll: images.loadsAll, hosts: hosts, blockRules: images.blockRules)
            if perImage, shown == .page(basis) {
                report(trackers: page.trackers)
                return
            }
            if perImage, shown == .textFor(basis) { return }
            if dropped > 0 {
                Self.log.notice("Images from \(dropped, privacy: .public) hosts past the first \(Self.maximumImageHosts, privacy: .public) stay blocked")
            }
            compileBlockRules(images.blockRules) { blockList, refused in
                guard ticket == self.preparing else { return }
                let exemptions = refused ? [] : images.loadsAll ? [Self.remoteImagesRule] : Self.hostRules(for: hosts)
                let rules = "[" + ([Self.blockAllRules] + exemptions).joined(separator: ",") + "]"
                let identifier = exemptions.isEmpty ? "klartext-block-remote"
                    : images.loadsAll ? "klartext-remote-images" : Self.identifier("klartext-image-hosts", for: rules)
                self.compileRules(identifier, rules) { ruleList in
                    guard ticket == self.preparing else { return }
                    guard let ruleList else {
                        self.showText(of: html, ticket: ticket, as: .textFor(basis), in: webView)
                        return
                    }
                    self.keptOffset = identity != nil && identity == self.lastIdentity && self.load > 0
                        ? Self.pageOffset(of: webView.scrollView) : nil
                    self.lastIdentity = identity
                    self.shown = .page(basis)
                    self.load += 1
                    let controller = webView.configuration.userContentController
                    controller.removeAllContentRuleLists()
                    controller.add(ruleList)
                    if let blockList {
                        controller.add(blockList)
                    }
                    self.navigation = webView.loadHTMLString(page.html, baseURL: nil)
                    self.reportedTrackers = nil
                    self.report(trackers: page.trackers)
                    if refused {
                        self.onBlockRulesFailed?()
                    }
                }
            }
        }

        private func report(trackers: Int) {
            guard trackers != reportedTrackers else { return }
            reportedTrackers = trackers
            onTrackers?(trackers)
        }

        private func compileBlockRules(_ blockRules: String?, _ done: @escaping (_ list: WKContentRuleList?, _ refused: Bool) -> Void) {
            guard let blockRules else {
                done(nil, false)
                return
            }
            compileRules(Self.identifier("klartext-block-rules", for: blockRules), blockRules) { list in
                done(list, list == nil)
            }
        }

        /// Loads the message as text, read from its HTML off the main thread, for the
        /// render `ticket` belongs to; a newer render wins.
        private func showText(of html: String, ticket: Int, as outcome: Shown? = nil, in webView: WKWebView) {
            Task { [weak webView] in
                let text = await Task.detached(priority: .userInitiated) {
                    EmailHTMLView.textDocument(Klartext.plainText(fromHTML: html))
                }.value
                guard let webView, ticket == self.preparing else { return }
                self.shown = outcome ?? .text(html)
                self.load += 1
                self.navigation = webView.loadHTMLString(text, baseURL: nil)
                self.onText?()
                self.reportedTrackers = nil
                self.report(trackers: 0)
            }
        }


        /// No font file loads, so a face the sender names after a family Klartext's
        /// marks use cannot draw them, and no style sheet loads from an address, so
        /// none arrives that the rewrite never read.
        nonisolated static let policy = #"<meta http-equiv="Content-Security-Policy" content="font-src 'none'; style-src 'unsafe-inline'">"#

        /// Email HTML often omits a mobile viewport, so WKWebView lays it out at a
        /// desktop width and it shows zoomed out and overflowing. Inject a
        /// device-width viewport (only when the mail doesn't set its own, so
        /// responsive emails keep theirs) plus a little CSS so wide images shrink
        /// to fit rather than spilling past the edge. Nil when the page cannot be
        /// parsed or prepared within the time limit, and the message is then shown
        /// as text. Runs off the main thread.
        nonisolated static func prepared(_ html: String, images: (ImageElement) -> ImageDecision) -> PreparedPage? {
            let head =
                // Render light: declare the page light-only so WebKit won't auto-
                // darken it and the sender's own prefers-color-scheme:dark rules stay
                // dormant, and default the canvas to white so a mail that sets text
                // color but no background reads as dark-on-white, not dark-on-dark. A
                // mail that supplies its own background still wins (no !important).
                #"<meta name="color-scheme" content="light">"#
                + "<style>img,video{max-width:100%;height:auto;}html,body{background:#fff;}body{margin:0;-webkit-text-size-adjust:100%;}</style>"
                + "<style>\(Klartext.readOnlySheet)</style>"
                + policy
            return try? Klartext.pageDocument(
                html,
                head: head,
                viewport: #"<meta name="viewport" content="width=device-width, initial-scale=1">"#,
                images: images
            )
        }

        /// Once the page is laid out, zoom it to fit when its content is wider than
        /// the view. The viewport injection handles emails that simply lacked one,
        /// but a fixed-width layout (a hard-coded wide table, common in order and
        /// newsletter mail) still overflows. Measuring the real content width and
        /// rewriting the viewport to lay out at that width and scale down zooms the
        /// whole page to fit without reflowing or distorting its layout. The page
        /// goes to `onLoad` once it fits.
        public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard navigation === self.navigation else { return }
            let kept = keptOffset
            keptOffset = nil
            let js = """
            (function() {
              var d = document.documentElement, b = document.body;
              var w = Math.max(d.scrollWidth, d.offsetWidth, b ? b.scrollWidth : 0, b ? b.offsetWidth : 0);
              var vw = window.innerWidth;
              if (w > vw + 1) {
                var m = document.querySelector('meta[name=viewport]');
                if (!m) { m = document.createElement('meta'); m.name = 'viewport'; document.head.appendChild(m); }
                m.setAttribute('content', 'width=' + w + ', initial-scale=' + (vw / w));
              }
            })();
            """
            (webView as? PageWebView)?.refuseDrags()
            let load = load
            webView.evaluateJavaScript(js) { [weak self, weak webView] _, _ in
                guard let self, let webView, self.load == load else { return }
                if let kept {
                    webView.evaluateJavaScript("window.scrollTo(\(kept.x), \(kept.y))")
                }
                self.onLoad?(EmailPage(webView: webView, coordinator: self, load: load))
            }
        }

        /// Where the reader is, in the page's own CSS pixels, which survive a reload
        /// at the same width; WebKit clamps it to the new page's end.
        private static func pageOffset(of view: UIScrollView) -> CGPoint {
            let inset = view.adjustedContentInset
            return CGPoint(
                x: max(0, (view.contentOffset.x + inset.left) / view.zoomScale),
                y: max(0, (view.contentOffset.y + inset.top) / view.zoomScale)
            )
        }

        public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            (webView as? PageWebView)?.refuseDrags()
        }

        /// WebKit rebuilds the page's interactions, drag included, when its process
        /// is relaunched, and shows nothing until the page is loaded again. A page
        /// that keeps killing its process is loaded again once, then shown as text;
        /// a kill long after the last one, as when iOS backgrounds the app, counts as
        /// the first.
        public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            (webView as? PageWebView)?.refuseDrags()
            guard let html = lastHTML, let images = lastImages else { return }
            let now = uptime()
            if let last = lastTermination, now - last > crashWindow { terminations = 0 }
            lastTermination = now
            terminations += 1
            switch terminations {
            case 1:
                lastHTML = nil
                shown = nil
                render(html: html, images: images, identity: lastIdentity, in: webView)
                terminations = 1
            case 2:
                preparing += 1
                showText(of: html, ticket: preparing, in: webView)
            default:
                break
            }
        }

        public func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            if message.name == Self.copyMessage {
                guard let text = message.body as? String else { return }
                pasteboard.setItems([[UTType.utf8PlainText.identifier: text]])
                return
            }
            guard let body = message.body as? [String: Any],
                  let href = body["href"] as? String,
                  let url = URL(string: href) else { return }
            let text = body["text"] as? String ?? ""
            if body["judged"] as? Bool == true {
                tappedLink = EmailLink(url: url, text: text)
            } else if isRewritten {
                tappedLink = EmailLink(url: url, text: "")
            } else {
                tappedLink = EmailLink(url: url, text: text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
            }
        }

        /// Whether the page is one `rewriteAnchors` wrote, whose every link holds the
        /// text it was judged by.
        private var isRewritten: Bool {
            lastHTML?.contains(Klartext.pageLayer) == true
        }

        /// The text every link to `url` was judged by, when they all agree; nil when
        /// no link goes there or links that do were judged by different texts.
        private static func judgedText(of url: URL, in webView: WKWebView) async -> String? {
            let found = try? await webView.callAsyncJavaScript(
                "return klartextJudgedTexts(address)",
                arguments: ["address": url.absoluteString],
                contentWorld: .defaultClient
            )
            guard let texts = (found as? [Any])?.map({ $0 as? String }),
                  let first = texts.first, let text = first,
                  texts.allSatisfy({ $0 == text }) else { return nil }
            return text
        }

        public func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            switch navigationAction.navigationType {
            case .linkActivated:
                decisionHandler(.cancel)
                let tapped = tappedLink
                tappedLink = nil
                guard let url = navigationAction.request.url else { return }
                guard let onLink else {
                    UIApplication.shared.open(url)
                    return
                }
                if let tapped, tapped.url == url {
                    onLink(tapped)
                } else if isRewritten {
                    Task { [weak webView] in
                        guard let webView, let text = await Self.judgedText(of: url, in: webView) else { return }
                        onLink(EmailLink(url: url, text: text))
                    }
                } else {
                    onLink(EmailLink(url: url, text: ""))
                }
            case .formSubmitted, .formResubmitted:
                decisionHandler(.cancel)
            default:
                decisionHandler(.allow)
            }
        }
    }
}

/// A web view nothing can be dragged out of: on iPad WebKit lets a link or image be
/// dragged to another app, which would open it without `onLink`. WebKit installs
/// its drag interaction when the view joins a window, so it is switched off then
/// and after each load.
final class PageWebView: WKWebView {
    override func didMoveToWindow() {
        super.didMoveToWindow()
        refuseDrags()
    }

    /// Share would hand a selected address to another app as a link.
    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        builder.remove(menu: .share)
    }

    func refuseDrags() {
        Self.refuseDrags(in: self)
    }

    private static func refuseDrags(in view: UIView) {
        for case let drag as UIDragInteraction in view.interactions {
            drag.isEnabled = false
        }
        view.subviews.forEach(refuseDrags)
    }
}

#endif
