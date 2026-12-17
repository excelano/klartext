// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Testing
@testable import Klartext

@Suite("Hidden elements")
struct HiddenElementsTests {

    private func reduce(_ html: String) -> String {
        Klartext.plainText(fromHTML: html)
    }

    private func interleaved(_ visible: String, style: String) -> String {
        visible.map { "\($0)<span style=\"\(style)\">invoice&#8204;</span>" }.joined()
    }

    @Test("A zero-size span after each letter leaves the visible word")
    func phish() {
        let html = "<p>" + interleaved("Webmail", style: "font-size:0px") + " login</p>"
        #expect(reduce(html) == "Webmail login")
    }

    @Test("display:none, visibility:hidden and opacity:0 hide an element")
    func invisibleDeclarations() {
        for style in [
            "display:none", "visibility:hidden", "opacity:0",
            "DISPLAY: None !important", "color:red; visibility : HIDDEN",
            "opacity:0.0", "opacity:0%", "opacity:-0",
        ] {
            #expect(reduce("<p>" + interleaved("Login", style: style) + "</p>") == "Login", "\(style)")
        }
    }

    @Test("A font size of zero hides an element, whatever its unit")
    func zeroFontSize() {
        for size in ["0", "0px", "0pt", "0em", "0rem", "0.0px", "0%", "0.00%", "-0px", "+0PX", "0px !important"] {
            #expect(reduce("<p>" + interleaved("Login", style: "font-size:\(size)") + "</p>") == "Login", "\(size)")
        }
    }

    @Test("A visible style hides nothing")
    func visibleStyles() {
        for style in ["font-size:1px", "font-size:0.5px", "opacity:0.01", "display:block", "visibility:visible", "font-size:px", ""] {
            #expect(reduce("<p>a<span style=\"\(style)\">b</span>c</p>") == "abc", "\(style)")
        }
    }

    @Test("The hidden attribute hides an element")
    func hiddenAttribute() {
        #expect(reduce("<p>W<span hidden>invoice</span>ebmail</p>") == "Webmail")
        #expect(reduce("<p>W<span HIDDEN=\"\">invoice</span>ebmail</p>") == "Webmail")
        #expect(reduce("<div hidden><p>Padding</p></div><p>Kept</p>") == "Kept")
    }

    @Test("Only the first style attribute counts, with its entities decoded")
    func firstStyle() {
        #expect(reduce("<p>a<span style=\"color:red\" style=\"display:none\">b</span>c</p>") == "abc")
        #expect(reduce("<p>a<span style=\"display:none\" style=\"color:red\">b</span>c</p>") == "ac")
        #expect(reduce("<p>a<span style=\"display&#58;none\">b</span>c</p>") == "ac")
        #expect(reduce("<p>a<span style=\"font-size&colon;0\">b</span>c</p>") == "ac")
    }

    @Test("A hidden element takes everything inside it, nested elements included")
    func nested() {
        let html = """
        <div>Before</div>\
        <div style="display:none"><div>Inner<span style="font-size:14px">more</span></div>still hidden</div>\
        <div>After</div>
        """
        #expect(reduce(html) == "Before\nAfter")
    }

    @Test("An end tag closes the most recent open element of its name and every element opened after it")
    func endTagClosesStack() {
        #expect(reduce("<p>a<span hidden>b<b>c<i>d</span>e</p>") == "ae")
        #expect(reduce("<p>a<span hidden>b<span>c</span>d</span>e</p>") == "ae")
    }

    @Test("An element no end tag closes hides nothing")
    func unclosed() {
        #expect(reduce("<p>Before <span style=\"display:none\">tail") == "Before tail")
        #expect(reduce("<div>keep <span hidden>shown</div>after") == "keep shown\nafter")
    }

    @Test("A void element is never opened, so it hides nothing")
    func voidElements() {
        #expect(reduce("<p>a<img src=\"x.png\" style=\"display:none\">b</p>") == "ab")
        #expect(reduce("<p>a<wbr hidden>b</wbr>c</p>") == "abc")
        #expect(reduce("<p>a<br hidden>b</br>c</p>") == "a\nb\nc")
    }

    @Test("Markup inside script, style and comments opens no element")
    func rawText() {
        #expect(reduce("<script>var s = \"<div hidden>\";</script><div>Shown</div></div>") == "Shown")
        #expect(reduce("<style>/* <span hidden> */</style><p>Kept</span></p>") == "Kept")
        #expect(reduce("<!-- <span hidden> --><p>Kept</span></p>") == "Kept")
    }

    @Test("A quoted attribute value may hold a closing bracket")
    func quotedBracket() {
        #expect(reduce("<p>a<span title=\"x>y\" hidden>b</span>c</p>") == "ac")
    }

    @Test("Format characters outside hidden elements stay in the text")
    func formatCharacters() {
        #expect(reduce("<p>Hi&#8204;there</p>") == "Hi\u{200C}there")
    }

    @Test("parse() leaves hidden elements out of the visible and quoted text")
    func parse() {
        let html = """
        <div>See <span style="font-size:0">noise</span>you</div>\
        <div class="gmail_quote">Old <span hidden>noise</span>news</div>
        """
        let parsed = Klartext.parse(html: html, options: .init(separateSignature: false))
        #expect(parsed.visible == "See you")
        #expect(parsed.quoted == "Old news")
        #expect(Klartext.parse(html: "<p>" + interleaved("Webmail", style: "font-size:0px") + "</p>").visible == "Webmail")
    }
}
