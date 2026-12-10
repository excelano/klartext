// ImagesTests.swift
// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import Testing
import SwiftSoup
@testable import Klartext

@Suite("Per-image decision")
struct ImagesTests {

    private final class Asked: @unchecked Sendable {
        var images: [ImageElement] = []
    }

    private func prepared(_ html: String, _ decide: (ImageElement) -> ImageDecision) throws -> PreparedPage {
        try Klartext.pageDocument(html, head: "", viewport: "", images: decide)
    }

    private func element(_ page: PreparedPage, _ selector: String) throws -> Element {
        try #require(try SwiftSoup.parse(page.html).select(selector).first())
    }

    @Test("An img answered tracker loses src and srcset, keeps the rest, and counts once")
    func imgTracker() throws {
        let page = try prepared(#"<img id="a" alt="o" src="https://t.example/o.gif" srcset="https://t.example/o2.gif 2x" width="1">"#) { _ in .tracker }
        let image = try element(page, "#a")
        #expect(image.getAttributes()?.asList().map { $0.getKey() } == ["id", "alt", "width"])
        #expect(page.trackers == 1)
        #expect(page.loadedSources.isEmpty)
    }

    @Test("A picture is asked once with every source, and leave strips its sources and its img")
    func pictureLeave() throws {
        let asked = Asked()
        let html = #"<picture id="p"><source srcset="https://a.example/w.webp 1x, https://a.example/w2.webp 2x" type="image/webp"><source media="(min-width:600px)" srcset="https://a.example/big.jpg"><img id="i" src="https://a.example/s.jpg" srcset="https://a.example/s2.jpg 2x" width="300"></picture>"#
        let page = try prepared(html) { asked.images.append($0); return .leave }
        #expect(asked.images == [ImageElement(
            tag: "picture",
            attributes: ["id": "i", "src": "https://a.example/s.jpg", "srcset": "https://a.example/s2.jpg 2x", "width": "300"],
            sources: ["https://a.example/w.webp", "https://a.example/w2.webp", "https://a.example/big.jpg", "https://a.example/s.jpg", "https://a.example/s2.jpg"],
            parts: [
                ImagePart(tag: "source", attributes: ["srcset": "https://a.example/w.webp 1x, https://a.example/w2.webp 2x", "type": "image/webp"]),
                ImagePart(tag: "source", attributes: ["media": "(min-width:600px)", "srcset": "https://a.example/big.jpg"]),
                ImagePart(tag: "img", attributes: ["id": "i", "src": "https://a.example/s.jpg", "srcset": "https://a.example/s2.jpg 2x", "width": "300"]),
            ]
        )])
        #expect(!page.html.contains("a.example"))
        #expect(try element(page, "source[type]").attr("type") == "image/webp")
        #expect(try element(page, "#i").attr("width") == "300")
        #expect(page.trackers == 0)
    }

    @Test("A picture answered tracker counts as one tracker")
    func pictureTrackerCountsOnce() throws {
        let html = #"<picture><source srcset="https://t.example/a.gif"><source srcset="https://t.example/b.gif"><img src="https://t.example/c.gif"></picture>"#
        let page = try prepared(html) { _ in .tracker }
        #expect(page.trackers == 1)
        #expect(!page.html.contains("t.example"))
    }

    @Test("An SVG image answered tracker loses href and xlink:href")
    func svgImageTracker() throws {
        let asked = Asked()
        let html = #"<svg><image id="s" href="https://t.example/a.gif" xlink:href="https://t.example/b.gif" width="10"/></svg>"#
        let page = try prepared(html) { asked.images.append($0); return .tracker }
        #expect(asked.images.map(\.tag) == ["image"])
        #expect(asked.images.first?.sources == ["https://t.example/a.gif", "https://t.example/b.gif"])
        let image = try element(page, "image")
        #expect(!image.hasAttr("href") && !image.hasAttr("xlink:href"))
        #expect(try image.attr("width") == "10")
        #expect(page.trackers == 1)
    }

    @Test("Each tracker counts once, and loaded and left images do not count")
    func counts() throws {
        let html = #"<img src="https://t.example/1.gif"><img src="https://t.example/2.gif"><img src="https://a.example/x.png"><img src="https://b.example/y.png">"#
        let page = try prepared(html) { image in
            image.sources[0].contains("t.example") ? .tracker : image.sources[0].contains("a.example") ? .load : .leave
        }
        #expect(page.trackers == 2)
        #expect(page.loadedSources == ["https://a.example/x.png"])
    }

    @Test("A decision that loads one host's images keeps only that host's sources")
    func oneHost() throws {
        let html = #"<img src="https://a.example/1.png"><img src="https://b.example/2.png" srcset="https://b.example/2x.png 2x"><picture><source srcset="https://b.example/3.webp"><img src="https://a.example/3.png"></picture><svg><image href="https://b.example/4.png"/></svg><img srcset="https://a.example/5.png 1x, https://a.example/5b.png 2x">"#
        let page = try prepared(html) { image in
            image.sources.allSatisfy { URL(string: $0)?.host == "a.example" } ? .load : .leave
        }
        #expect(!page.html.contains("b.example"))
        for kept in ["https://a.example/1.png", "https://a.example/5.png 1x, https://a.example/5b.png 2x"] {
            #expect(page.html.contains(kept), "\(kept)")
        }
        #expect(!page.html.contains("a.example/3.png"))
        #expect(page.loadedSources == ["https://a.example/1.png", "https://a.example/5.png", "https://a.example/5b.png"])
    }

    @Test("Only embedded images are never asked and load as they are")
    func embedded() throws {
        let asked = Asked()
        let html = #"<img src="cid:logo@x"><img src=" DATA:image/gif;base64,R0lGOD" srcset="cid:a 2x"><svg><image href="cid:b"/></svg><img src="cid:c" srcset="https://t.example/c.gif 2x">"#
        let page = try prepared(html) { asked.images.append($0); return .leave }
        #expect(asked.images.map(\.sources) == [["cid:c", "https://t.example/c.gif"]])
        for kept in ["cid:logo@x", "R0lGOD", "cid:a 2x", "cid:b"] {
            #expect(page.html.contains(kept), "\(kept)")
        }
        #expect(!page.html.contains("cid:c") && !page.html.contains("t.example"))
        #expect(page.loadedSources.isEmpty)
    }

    @Test("An img inside a picture is not asked on its own, and one outside it is")
    func nestedImg() throws {
        let asked = Asked()
        let html = #"<picture><img src="https://a.example/1.png"></picture><img src="https://a.example/2.png">"#
        _ = try prepared(html) { asked.images.append($0); return .load }
        #expect(asked.images.map(\.tag) == ["picture", "img"])
    }

    @Test("A picture's parts are its sources and imgs in order, each with its own tag and attributes")
    func pictureParts() throws {
        let asked = Asked()
        let html = #"<picture><source srcset="https://news.example/o.gif?u=123" width="1" height="1"><img src="https://news.example/hero.jpg" width="600" height="300"></picture>"#
        _ = try prepared(html) { asked.images.append($0); return .load }
        #expect(asked.images.map(\.parts) == [[
            ImagePart(tag: "source", attributes: ["srcset": "https://news.example/o.gif?u=123", "width": "1", "height": "1"]),
            ImagePart(tag: "img", attributes: ["src": "https://news.example/hero.jpg", "width": "600", "height": "300"]),
        ]])
        #expect(asked.images.first?.attributes == ["src": "https://news.example/hero.jpg", "width": "600", "height": "300"])
    }

    @Test("A lone img or SVG image is its own single part")
    func singleParts() throws {
        let asked = Asked()
        let html = #"<img src="https://a.example/1.png" width="2"><svg><image href="https://a.example/2.png"/></svg>"#
        _ = try prepared(html) { asked.images.append($0); return .load }
        #expect(asked.images.map(\.parts) == [
            [ImagePart(tag: "img", attributes: ["src": "https://a.example/1.png", "width": "2"])],
            [ImagePart(tag: "image", attributes: ["href": "https://a.example/2.png"])],
        ])
    }

    @Test("The remote-content switch leaves out a picture whose source is a 1-pixel image")
    func pictureSourcePixel() throws {
        let html = #"<picture><source srcset="https://news.example/o.gif?u=123" width="1" height="1"><img src="https://news.example/hero.jpg" width="600" height="300"></picture>"#
        let page = try prepared(html, ImageDecision.remoteContent(allowed: true))
        #expect(page.trackers == 1)
        #expect(page.loadedSources.isEmpty)
        #expect(!page.html.contains("news.example"))
    }

    @Test("Every img in a picture belongs to it: asked once with the picture, and stripped with it")
    func pictureSecondImg() throws {
        let asked = Asked()
        let html = #"<picture><source srcset="https://a.example/s.webp"><img src="https://a.example/1.png"><img id="second" src="https://b.example/2.png" width="1" height="1"></picture>"#
        let page = try prepared(html) { asked.images.append($0); return .leave }
        #expect(asked.images.count == 1)
        #expect(asked.images.first?.tag == "picture")
        #expect(asked.images.first?.sources == ["https://a.example/s.webp", "https://a.example/1.png", "https://b.example/2.png"])
        #expect(asked.images.first?.parts.map(\.tag) == ["source", "img", "img"])
        #expect(asked.images.first?.attributes == ["src": "https://a.example/1.png"])
        #expect(!page.html.contains("a.example") && !page.html.contains("b.example"))
        #expect(try element(page, "#second").attr("width") == "1")
    }

    @Test("srcset candidates are read the way the HTML standard reads them", arguments: [
        ("https://a.example/a.png", ["https://a.example/a.png"]),
        ("a.png 1x, b.png 2x", ["a.png", "b.png"]),
        (" a.png  100w ,b.png 200w,  ", ["a.png", "b.png"]),
        ("https://a.example/x,y.png 2x, https://a.example/z.png", ["https://a.example/x,y.png", "https://a.example/z.png"]),
        ("a.png,b.png 2x", ["a.png,b.png"]),
        ("a.png, ,b.png", ["a.png", "b.png"]),
        ("a.png (1x, 2x), b.png", ["a.png", "b.png"]),
        ("a.png,,, b.png", ["a.png", "b.png"]),
        ("https://a.example/a.png,https://a.example/b.png", ["https://a.example/a.png,https://a.example/b.png"]),
        ("", []),
        (" , , ", []),
    ])
    func srcset(set: String, urls: [String]) {
        #expect(PageImages.candidates(set) == urls)
    }

    @Test("The remote-content switch maps to a decision: Klartext's pixel test first, then load or leave")
    func remoteContentSwitch() {
        let pixel = ImageElement(tag: "img", attributes: ["width": "1", "height": "1"], sources: ["https://t.example/p.gif"])
        let photo = ImageElement(tag: "img", attributes: ["width": "300"], sources: ["https://a.example/p.jpg"])
        #expect(ImageDecision.remoteContent(allowed: true)(pixel) == .tracker)
        #expect(ImageDecision.remoteContent(allowed: false)(pixel) == .tracker)
        #expect(ImageDecision.remoteContent(allowed: true)(photo) == .load)
        #expect(ImageDecision.remoteContent(allowed: false)(photo) == .leave)
    }
}
