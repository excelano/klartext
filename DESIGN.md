# Klartext — design

Klartext is a shared Swift package that turns a raw, already fetched email body into
clean, display ready pieces. It is consumed by two apps with different goals: **Blick**
(a Microsoft 365 companion that surfaces Calendar, Teams, and Email at a glance) and
**Zirbe** (a general email client with a texting feel). The two apps deliberately feel
different. Klartext is the common floor of basic email content handling they both stand on.

The name is the German word for plain text, and idiomatically for plain speaking. That is
what the package does: it takes messy HTML and quoted clutter and returns the clear version
of the message. It sits beside Blick and Zirbe as a short German noun.

This document is the original design for the **Klartext** content-parsing core, which is now
built and shipped (tagged releases through `v0.3.1`). Sections 1 through 11 describe that core
and remain accurate for it. A second product, **KlartextUI**, was added later: an iOS-only
rendering layer that turns a parsed body into drop-in SwiftUI views. It deliberately supersedes
the original "Klartext does not render" scope. Section 12 documents it, and the affected lines
below carry a pointer to it.

---

## 1. The one line that governs everything

**Klartext handles email content. It never fetches email.**

The two apps reach their mail through completely different pipes. Blick talks to Microsoft
Graph over REST with MSAL; Zirbe talks IMAP over SwiftMail and parses raw MIME. Those
transport layers cannot and must not be shared inside Klartext. What the apps share is
everything above the wire: given a body that has already arrived, do the text work.

| Inside Klartext (shared) | Stays in each app (per consumer) |
|---|---|
| HTML to text reduction | Fetch and transport (Graph client, IMAP engine) |
| Quote and history detection (the seam) | Authentication and tokens (MSAL, IMAP credentials) |
| `fold` (keep both sides) and `extract` / `preview` (gist only) | Conversation and thread grouping (Graph server side; Zirbe from IMAP) |
| Signature detection and separation | Attachment byte download (Graph `$value`, IMAP `FETCH BODY[part]`) |
| Reply quote trailer construction | All UI chrome, navigation, and rendering |
| Normalized attachment model and inline classification | Each app's own bubble and sheet styling |

If transport logic ever creeps into Klartext it becomes a tangle of Graph mode versus IMAP
mode branches and the value evaporates. The rule that protects the boundary: a thing goes
into Klartext only when it has two real consumers and is genuinely consumer neutral.

---

## 2. Glossary

The shared vocabulary, so the two codebases stop inventing parallel names.

| Term | Definition |
|---|---|
| **Quoted text / history** | Content from earlier messages reproduced in a reply for context. |
| **Quote prefix / depth** | Leading `>` characters in plain text (RFC 3676); count is the depth (`>>` is depth 2). |
| **Blockquote** | The HTML container for quoted content; nesting maps to quote depth. |
| **Attribution line** | The "On \<date\>, \<person\> wrote:" credit immediately above a quoted block. Often spans multiple lines. |
| **Signature block** | The author trailer at message end. |
| **Signature delimiter** | The conventional `"-- \n"` (dash dash space newline). The trailing space is load bearing and frequently mangled. |
| **The seam** | The boundary between the new message and everything that follows it (quote plus signature). |
| **Fold** | Split at the seam, keep both sides, hide the lower one. Zirbe's reader behavior; lossless. |
| **Extract / preview** | Cut at the seam, keep only the top, then strip salutation and signature for a glance. Lossy. Blick's list behavior. |
| **Truly inline** | An attachment part whose Content-ID is actually referenced by a `cid:` URL in the displayed HTML. Anything else is a real attachment, even if its disposition says inline. |
| **`uniqueBody`** | Microsoft Graph's server side best effort "new content only" field. A heuristic, not a contract. |

---

## 3. Architecture and principles

**Encapsulation: SwiftSoup is an implementation detail.** Klartext uses SwiftSoup (a
mature, MIT, pure on device DOM parser) for HTML, because detecting quotes by container
(`blockquote` nesting, `div.gmail_quote`, `div#divRplyFwdMsg`) is a DOM selector job that
regex does badly. But SwiftSoup is a private dependency. Nothing outside Klartext may
`import SwiftSoup`, and no SwiftSoup type (`Document`, `Element`, `Node`) ever crosses the
public API. The public surface is our own value types and plain Swift strings. Done this
way, swapping SwiftSoup out later, for a hand rolled parser or the iOS 26 on device model,
is a one package change with zero churn in Blick or Zirbe.

**Avoid `NSAttributedString(html:)`.** It is WebKit backed, effectively main thread bound,
slow, and crashes off the main thread. Both apps correctly avoid it today. Klartext must
never reach for it as a "simpler" path. This is stated so nobody simplifies into the trap
later.

**No fetch, no UI.** Klartext takes strings and structured inputs and returns structured
values. It opens no sockets, touches no Keychain, and renders no views.

**One parse, two consumption modes.** The extract/fold duality is not two algorithms. It is
one seam detection followed by two ways of consuming the result. Zirbe reads `visible` plus
`quoted`; Blick reads `preview()` for the glance and the same `visible` / `quoted` for the
full sheet.

**The attachment seam is designed in, built later.** The content model carries an
attachments list from day one so we never reshape it, but the first build of attachment
handling is small (Blick's accurate paperclip) and Zirbe's full handling lands when its
roadmap reaches it.

---

## 4. Public API (SwiftSoup free)

```swift
// A fully parsed, display ready view of one message body.
public struct ParsedBody: Sendable, Equatable {
    public var visible: String          // the new content (the sender's reply)
    public var quoted: String?          // history and everything below the seam; nil if none
    public var signature: String?       // detected signature block, if separated out
    public var sourceFormat: BodyFormat // .plainText or .html (what was parsed)
    public var attachments: [Attachment]
}

public enum BodyFormat: Sendable { case plainText, html }

public enum Klartext {
    /// Parse a raw body into structured pieces. Pass whichever representations you
    /// have. HTML is preferred when present because container based quote detection
    /// is more reliable than text heuristics.
    public static func parse(
        plainText: String? = nil,
        html: String? = nil,
        attachments: [RawAttachmentInput] = [],
        options: Options = .init()
    ) -> ParsedBody

    /// Reduce HTML to readable plain text: block aware line breaks, entities decoded.
    /// Used internally by parse(); exposed for callers that only need text.
    public static func plainText(fromHTML html: String) -> String

    /// Build a conventional reply quote trailer ("On <date>, <sender> wrote:" plus
    /// > prefixed lines). Used by Zirbe today; available to Blick if it gains reply.
    public static func replyQuoteTrailer(
        body: String, from sender: String, date: Date,
        locale: Locale = .current, timeZone: TimeZone = .current
    ) -> String
}

public struct Options: Sendable {
    public var separateSignature: Bool = true  // split signature into ParsedBody.signature
    public var maxScanLines: Int? = nil         // bound signature/marker search for huge bodies
    public init() {}
}

public extension ParsedBody {
    /// Aggressively cleaned single glance preview of the new content: salutation,
    /// signature, and trailing valediction removed. Lossy by design. Blick's unread
    /// list and the default of its preview sheet use this; the full `visible` and
    /// `quoted` stay available for "Show full message".
    func preview(maxLength: Int? = nil) -> String
}
```

### Hidden elements

The text an HTML body becomes, through `plainText(fromHTML:)` and both halves of `parse()`, leaves
out what a reader of the rendered mail does not see. Before the markup is parsed, an element is cut
with everything inside it, its own tags included, when its first `style` attribute, entities
decoded, declares `display:none`, `visibility:hidden`, `opacity:0` or a `font-size` of zero (a
number equal to zero once any unit or `%` is cut), or when it has the `hidden` attribute. An element
runs from its start tag to the end tag of the same name that closes it, matched as a stack: an end
tag closes the most recent open element of its name and every element opened after it. An element
no end tag closes hides nothing, void elements (`area base br col embed hr img input link meta
source track wbr`) are never opened, and markup inside comments and the contents of `script` and
`style` opens nothing. Format characters (Unicode Cf) stay in the text. This is the rule of
zirbe-desktop's TRUST.md ("Junk"), so a phish that follows each visible letter with a zero-size span
holding another word reads as the word the rendered mail shows.

### Attachment model

Each app builds `RawAttachmentInput` values from its own transport (Graph JSON or the MIME
tree). Klartext does the cid join against the HTML body and returns resolved `Attachment`
values. Byte download stays in the app.

Because byte download stays in the app, the app needs to correlate a resolved `Attachment`
back to its transport identity to fetch it on demand. `sourceId` is that hook: an opaque
token the app fills (Blick uses the Graph attachment id) that Klartext copies from input to
output **untouched and never interprets**. It carries no transport logic into the package, so
the boundary holds; it just spares every consumer the fragile `filename + mimeType` join that
collides when a message carries two identically-named parts.

```swift
public enum Disposition: Sendable { case inline, attachment, unknown }

public struct RawAttachmentInput: Sendable {
    public var filename: String?
    public var mimeType: String
    public var size: Int?            // bytes, if the transport knows
    public var contentID: String?
    public var disposition: Disposition
    public var sourceId: String?     // opaque transport id, carried through untouched
    public init(filename: String?, mimeType: String, size: Int?,
                contentID: String?, disposition: Disposition, sourceId: String? = nil)
}

public struct Attachment: Sendable, Equatable, Identifiable {
    public var id: String            // contentID, or a stable synthesized id
    public var filename: String?
    public var mimeType: String
    public var size: Int?
    public var contentID: String?
    public var disposition: Disposition
    public var isTrulyInline: Bool   // contentID referenced by a cid: in the HTML body
    public var sourceId: String?     // the RawAttachmentInput.sourceId, unchanged
}

public extension Array where Element == Attachment {
    /// Attachments a human cares about: excludes truly inline images (signature
    /// logos, tracking pixels, embedded screenshots referenced from the body).
    var userFacing: [Attachment] { filter { !$0.isTrulyInline } }
    /// Blick's paperclip predicate. Accurate, unlike Graph's hasAttachments.
    var hasUserFacing: Bool { !userFacing.isEmpty }
}
```

The load bearing rule: a part is **truly inline only when its Content-ID is actually
referenced by a `cid:` URL in the displayed HTML**, regardless of what its disposition
header says. An "inline" part nobody references is a real attachment. No off the shelf
library does this HTML to parts join, and it is exactly what makes Blick's paperclip and
Zirbe's attachment list correct rather than approximately right.

### Marking links

An app that judges links can have the page show its verdict before the first paint. The judgment
stays in the app; Klartext does the DOM work and returns HTML for `EmailHTMLView`.

```swift
public struct AnchorFacts: Sendable, Equatable {
    public let index: Int          // place among the page's links, document order, from 0
    public let href: String        // the address WebKit will follow, see below
    public let text: String        // every text node inside, hidden ones and <style> text included
    public let holdsElement: Bool  // a child that is not a text node (an element or a comment)
    public let holdsImage: Bool    // an <img> at any depth
}

public enum AnchorRewrite: Sendable, Equatable {
    case leave
    case mark(after: String?)                      // marked, then `after` in the same style
    case lock                                      // marked, with a badge over its first image
    case replaceText(String, marked: Bool = false) // shows `text` in place of its content, pinned like the host
}

public struct AnchorMarkStyle: Sendable, Equatable {
    public var color: UInt32          // 0xRRGGBB, default 0xC62828
    public var afterMinimumSize: Int  // px, default 15
    public var badge: Badge           // size 20px, fill 0xFFD600, ink 0x212121 by default
}

public enum RewriteError: Error, Sendable, Equatable { case unreadableHTML }

public extension Klartext {
    static let defaultTimeLimit: Duration // two seconds

    static func rewriteAnchors(
        in html: String, style: AnchorMarkStyle = AnchorMarkStyle(),
        timeLimit: Duration = defaultTimeLimit,
        _ decide: (AnchorFacts) -> AnchorRewrite
    ) throws -> String

    static func insertLink(
        in html: String, afterImageWithSource source: String, href: String, text: String,
        timeLimit: Duration = defaultTimeLimit
    ) throws -> String
}
```
`rewriteAnchors` first makes the page one whose every followable link it can see, with the address
WebKit will follow. It removes `<base>`, so no relative address resolves anywhere; writes each
`<a>`'s `href` the way the URL parser reads it, without tab, line feed or carriage return and
without control characters or spaces at either end; turns an SVG link's `xlink:href` into `href`;
drops `href` from `<area>` and from MathML elements other than `<a>`, and `ismap` from images, which
would add the click's position to the address; and removes elements that make a second document or
replace this one: `iframe`, `frame`, `frameset`, `object`, `embed`, `applet`, `portal`,
`fencedframe`, `meta` with `http-equiv`, and an SVG `<use>` that refers outside the page. SVG
animation elements (`set`, `animate`, `animateMotion`, `animateTransform`, `animateColor`,
`discard`) are removed, since an animation can change a link's address, or a `<use>`'s reference,
after the rewrite; the page's drawings show their first frame. It also removes what would let WebKit
read the page differently from SwiftSoup: `usemap` on images, `shadowrootmode` on templates, and any
raw text element (`style`, `script`, `xmp`, `iframe`, `noembed`, `noframes`, `plaintext`) inside SVG
or MathML whose text holds a `<`, which WebKit would read as markup. A `plaintext` element becomes a
`pre`, so it cannot turn the rest of the page into text. The facts are then gathered for every
`<a href>`, in HTML, SVG or MathML, before anything changes, `decide` is asked once per link in
document order, and the page is returned re-serialized by SwiftSoup.

`rewriteAnchors` also removes the page's own fonts. Every `@font-face`, `@font-palette-values` and
`@import` rule is removed from every `<style>`, at any depth inside other rules, by the same
tokenizer that reads inline styles, read again after each removal until none is left; a `<style>`
anywhere under an `<svg>` or `<math>` that holds a `&` is removed whole, since WebKit decodes
character references in foreign content and the tokenizer would not, which also removes such sheets
under an integration point such as `<foreignObject>` or `<mtext>`, where WebKit would read them as
HTML. SVG's font elements are removed as well (`font-face`, `font-face-src`, `font-face-name`,
`font-face-uri`, `font-face-format`, `glyph`, `missing-glyph`, `hkern`, `vkern`, `altGlyphDef`,
`altGlyphItem`, `glyphRef` anywhere, and `font` under an `<svg>` or `<math>`; an `altGlyph` is
unwrapped, keeping its fallback text; HTML's `<font>` stays, except one inside a drawing, or one
SwiftSoup places inside one, even where WebKit would move it out, which is removed with its text),
since WebKit registers an SVG `<font-face>` as a font face, with glyphs drawn inline that no policy
can block. A face the sender named after a family the marks use, such as `-webkit-sans-serif`, the
name WebKit gives `sans-serif`, would otherwise draw the address and host in glyphs of the sender's
choosing, from `local()`, a `data:` file or an SVG font, and an import could bring such a face in. A
sheet is removed whole when removing its rules leaves text that would end it, such as
`</style@import x;>` becoming `</style >`, which would let the markup after it through. The view's
page preparation removes the same fonts again from the page it parses again, rewritten or not, so a
difference between the two parses cannot bring back the fonts the rewrite removed. Designed mail
therefore loses its embedded web fonts and is drawn in the system's.

A marked link and every element inside it get the mark colour as `color`, `-webkit-text-fill-color`
and `fill`, bold weight, and resets for what would repaint, hide or add to its text
(`-webkit-text-stroke`, `text-shadow`, `filter`, `mix-blend-mode`, `-webkit-text-security`,
`font-size-adjust`, `list-style`, `content`), move it off its line or cover it (`vertical-align`,
`letter-spacing`, `word-spacing`, `outline`), and a decoration of another colour, thickness or
offset than the text's own; the link itself gets `overflow: visible` and `text-overflow: clip`. All
are inline `!important` declarations appended to the element's own `style`. Before anything is
appended, the sender's `style` is read by a CSS Syntax Level 3 tokenizer, over Unicode scalars, with
newlines only LF, CR and FF; if it ends inside a string, comment, url, function or block, or on an
escape, it would swallow what follows, so it is dropped from that element, and a well-formed one is
kept with the appended declarations after it. The same holds for the `anchor-name` and
`anchor-scope` on a locked image and the `anchor-scope` on its ancestors. The text after a link is a
`<span>` placed right after it, or after the outermost `<svg>` or `<math>` for a link inside a
drawing or a formula, styled the same way and pinned to stay inline, visible, unmoved, left to
right, unbroken and at least `afterMinimumSize` pixels, with no background, border, outline or
decoration of its own. As a flex or grid item it keeps its content's size, its place in order and
its own grid area, and stays above its container's background. The size is in CSS pixels: WebKit
scales a page wider than its view down to fit the screen, so on screen the host and an address can
be drawn smaller than `afterMinimumSize` pixels.

A `replaceText` link holds one `<span>` in place of everything it held, marked as an address and
holding the text. A link inside a drawing or a formula is emptied instead, and its address span is
placed after the outermost `<svg>` or `<math>` as the host would be, since an HTML element inside
would end the drawing or formula when WebKit parses the page, and a drawing's own styles could hide
text inside it. Such a link, approved or marked, has nothing left to tap, so it is no longer
clickable and the app's link panel cannot be reached from it; the address after the drawing is
text, not a link. The address span is pinned as the host after a link is, but keeps the link's
colour and weight unless the link is marked, with a fill of the current colour. One placed after a
drawing is outside its link: for a marked link it is drawn in the mark colour and weight itself,
and for an approved link it takes the colour and weight of the text around it, not the link's. A
link holding its address, marked or approved, gets a mark of its own and inline declarations that
stop it hiding, moving, zooming, transforming, filtering, clipping, masking, blending, decorating,
outlining, spacing or shrinking what it holds: it stays inline, static, unfloated and unclipped,
with no margin, padding or border, a normal line height, a size of at least `afterMinimumSize`
pixels, and the host's flex and grid resets. WebKit draws every one of these properties, and a
decoration on the link would reach the text inside it, so the link's own is removed.

Inline declarations cannot reach pseudo-elements, so a marked page also gets a stylesheet, first in
`<head>`, whose rules sit in a cascade layer named with the process's random token: a layer
declared first wins over every other `!important` rule a sender writes, layered or not, whatever
its specificity. It gives first letters, first lines and placeholders the mark colour, removes
generated content and list markers from the marks, and sets `anchor-scope: none` everywhere. A page
with an address and no marked link gets the sheet too, which removes generated content from the
address and the link around it.

These declarations hold on the marks themselves. An element around a link can still filter, scale,
transform, clip, cover or fade it, or give it a background of the mark colour, and no declaration
inside can undo that; the app's check on a tapped link stays the guarantee. The position the marks
keep is likewise only what their own properties decide: a flex or grid container's template and
auto-placement can still put a link, its host or its address where it chooses, as any element around
a link can. Text beside a link can also imitate or extend its address or host: a red bold
"paypal.com/" just before it, a list marker, or a ruby annotation reads as part of what the marks
wrote, and no boundary around that text can be made unforgeable. The marks cover only the styling of
what Klartext writes; the link panel stays the guarantee.

A lock badge is a `<span>` at the end of `<body>`, drawn as a padlock in the badge colours, tied to
the image by CSS anchor positioning (the image gets an inline `anchor-name`, and it and each of its
ancestors `anchor-scope: none`, after any `anchor-scope` of the sender's, so no sender scope cuts
the badge off from the image) so it sits on the image's top left corner at any width without
changing the layout. Its inline declarations reset what would hide, shrink, clip, mask, cover or
blend it. When the image has no box, as with `display: none`, the badge falls back to a place
far above the page and is not seen. Taps pass through it to the link. Anchor positioning ignores
transforms, so an image moved by a transform on an element around it leaves its badge where the
image would have been. On a system without CSS anchor positioning the badge sits at the end of
the page.

Every mark is named by an attribute whose name holds the process's random token. Before marking,
`rewriteAnchors` removes every `data-klartext-*` attribute a sender wrote, so a message can
neither forge a mark nor reach one with a selector. Every `<a href>` then gets a token-named
attribute holding its `AnchorFacts.text`, whatever `decide` returns, and `EmailHTMLView` reports
that text on a tap, so the app judges a tap by the same text, hidden parts included, that it
judged the link by on the page. For a `replaceText` link that is the text it held before. For an
SVG or MathML link the tap reports the address its `href` holds.

`insertLink` adds `⧉ ` and a link after every image whose `src`, trimmed, matches `source`,
inside a block `<span>`. An image inside a link gets the chip after its outermost link, and
copies of the image sharing one link get one chip. It accepts only an `http` or `https` address
and returns the page unchanged for any other, and when no image matches. Its link is an ordinary
one, so a caller that judges links inserts first and rewrites after, and the rewrite is what
makes the page safe to show.

Both functions throw `RewriteError.unreadableHTML` when SwiftSoup fails on the page, or when an
element or comment in it is nested deeper than the 512 levels WebKit's parser builds, so a caller
never shows a page that was not rewritten; Zirbe then shows the message as text. They throw it too
for a page they cannot finish within `timeLimit`, two seconds unless the caller passes another
(`Klartext.defaultTimeLimit`), not counting time the device spends asleep: SwiftSoup walks from a
node to the root on each change, so the work grows with the depth of what is changed and with links
nested inside links, and every loop over the page's elements, attributes, links, text and style
checks the clock and stops at the first check past it. With nesting capped at 512 levels no single
step between checks is long, so a page is refused within milliseconds of the limit, and the text
copied for links nested inside links stops growing when it is. Parsing the page and writing it out
at the end are single steps the clock does not interrupt. A page written out more than 64 times the
size it came in at, plus 64 KB for the sheets, or larger than 16 MB, is refused as well: a mark
style on each of many small elements makes it cheap to write but slow to lay out. SwiftSoup parses
and walks the page recursively, so a page nested thousands of elements deep can exhaust the
thread's stack and crash rather than throw; `plainText(fromHTML:)` shares that limit.

---

## 5. Seam detection: the markers

Plain text and HTML use different mechanisms. The text heuristics are ported (logic, not
code) primarily from `mail-parser-reply` (Python, MIT, actively maintained, multilingual),
with the Talon and email_reply_parser families as supporting references.

### HTML (container based, via SwiftSoup)

| Signal | Reliability | Note |
|---|---|---|
| `div.gmail_quote` / `blockquote.gmail_quote` | High | Most dependable single signal. |
| `<blockquote>` nesting | High | Structural; nesting equals depth. |
| `div#divRplyFwdMsg` preceded by `<hr>` | Medium | Modern Outlook / OWA reply header. |
| `blockquote[type=cite]`, `div.moz-cite-prefix` | Positive hint only | Apple Mail and Thunderbird; absence proves nothing. |
| `*_quote` substring match | Required guard | New Outlook.com rewrites classes with an `x_` prefix, so match the substring, never the exact class. |
| `<hr>` alone | Low | Ambiguous with body content; usable only with an adjacent header block. |

### Plain text

| Marker | Reliability | Note |
|---|---|---|
| `>` prefix and depth | High under `format=flowed`, otherwise medium | Hard wrapped non flowed lines can lose the leading `>`. **Blick does not detect this today; Klartext gives it to Blick.** |
| `-----Original Message-----` | High | Fixed ASCII, low false positive. |
| `Begin forwarded message:` | High | Apple forward marker. |
| Attribution line ("On … wrote:") | Medium | Walk backward to wrap the full multi line attribution (Zirbe already does this; Blick does not). Localized verbs (schrieb, escribió, a écrit) need the multilingual table. |
| `From:` / `Sent:` / `To:` / `Subject:` header block | Medium | Outlook reply header; require two or more labels. **Zirbe does not detect this today; Klartext gives it to Zirbe.** |
| Signature delimiter `-- ` | Medium | Trailing space often stripped in the wild. |
| Mobile signature ("Sent from my …") | Medium | Open ended per vendor and locale list. |
| Valediction on its own line ("Thanks,", "Regards,") | Low, preview only | Used only by `preview()`'s aggressive cleanup, never by `fold`, because a mid message valediction is a real false positive risk. |

Detection takes the earliest valid seam. The mirror of Talon's strategy applies: when HTML
container detection yields nothing, reduce to text and rerun the text markers, so the HTML
path still benefits from the text heuristics on top posted mail with no container.

---

## 6. How each app consumes Klartext

### Blick (the M365 companion)

The unread list stays a lossy glance: `parsed.preview(maxLength:)`. Folding is meaningless
in a one line cell.

The MessagePreviewSheet changes, and this is the fix that matters. Today it fetches the full
body and then runs the aggressive cleaner, destroying part of it with no way to get it back;
a wrong cut means the user reads a silently truncated message. Klartext makes the sheet a
hybrid: `parsed.preview()` is the default visible text (clean, gist), and a "Show full
message" affordance reveals `parsed.visible` plus the foldable `parsed.quoted`. Glance clean
by default, full text on demand, nothing ever destroyed. Blick keeps its character without
the truncation bug.

Attachments: Blick's first cut is an accurate paperclip via `attachments.hasUserFacing`,
which excludes inline signature logos that make Graph's `hasAttachments` lie. Nothing more
for now; this stays inside "M365 at a glance," not a full reader.

Out of scope for this plan and decided separately: rendering formatted HTML in Blick (it
forces plain text from Graph today), and surrounding thread context (a Graph conversation
feature that flirts with reader territory).

### Zirbe (the email client)

Zirbe's behavior is preserved, moved onto the shared core. `QuotedText.fold` becomes
`Klartext.parse(...).visible` / `.quoted`; `QuotedText.replyBody` / `quoteTrailer` becomes
`Klartext.replyQuoteTrailer`; `HTMLText.plainText` becomes `Klartext.plainText(fromHTML:)`.
The WKWebView "Web View" that renders raw HTML stays in Zirbe; Klartext does not render.

Zirbe gains the Outlook `From:` header block detection and the SwiftSoup based HTML
container detection it lacks today. Full attachment handling (list, open, save, attach on
compose) lands when Zirbe's roadmap reaches it, on the model Klartext already exposes.

---

## 7. Migration map

| App | Today | Becomes |
|---|---|---|
| Blick | `PreviewCleaner.cleanEmailPreview` (`CheckIn/Utilities/PreviewCleaner.swift:84`) | `ParsedBody.preview()` (list) and `parse()` (sheet) |
| Blick | `HTMLStripper.stripHTML` (`CheckIn/Utilities/HTMLStripper.swift:30`) | `Klartext.plainText(fromHTML:)` |
| Blick | (no `>` quote detection) | gained via Klartext text markers |
| Blick | `hasAttachments` paperclip | `attachments.hasUserFacing` |
| Zirbe | `QuotedText.fold` (`Packages/ZirbeCore/.../QuotedText.swift:117`) | `Klartext.parse(...).visible` / `.quoted` |
| Zirbe | `QuotedText.replyBody` / `quoteTrailer` | `Klartext.replyQuoteTrailer` |
| Zirbe | `HTMLText.plainText` (`Packages/ZirbeMail/.../HTMLText.swift`) | `Klartext.plainText(fromHTML:)` |
| Zirbe | (no Outlook `From:` block, regex only HTML) | gained via Klartext markers and SwiftSoup |

**Behavior preservation.** Before migrating either app, capture golden tests from the
current outputs of both `PreviewCleaner` and `QuotedText` against a shared corpus of real
sample bodies (plain and HTML, Gmail, Outlook, Apple Mail, forwarded, top posted, nested).
Klartext must match those outputs, or any intentional improvement (Blick gaining `>`
detection, Zirbe gaining `From:` detection) is documented as a deliberate diff with its own
test. The corpus lives in the Klartext repo and is the regression suite for both apps.

---

## 8. Packaging, dependency, and privacy

Standalone SPM package in its own repo, `excelano/klartext`, **public, MIT**. Zirbe is
already public and MIT and would hold this logic anyway, so extracting it to a public package
adds zero new exposure; Blick simply links it, and linking a public package does not publish
Blick's source. Platform floor iOS 17+ (matching both apps). Single third party dependency:
SwiftSoup (MIT). Both apps add Klartext as an SPM dependency and pin to a released version.

**Privacy posture.** Klartext is pure on device string and DOM work. It opens no network
connection, defines no new external destination, moves no token, and ships no analytics,
telemetry, or off device logger. SwiftSoup is a pure on device MIT library with no network
behavior; David explicitly approved it as the one new dependency. Nothing about Klartext
moves data off the device that obtained it. It respects Blick's token on device boundary in
full, because it never touches tokens or the network at all.

---

## 9. Suggested build order

The first concrete step is this document. When build starts, the order that proves the
package early and keeps both apps shippable throughout:

1. **Stand up the package.** `excelano/klartext`, SPM, MIT, iOS 17+, SwiftSoup pinned. Define
   `ParsedBody`, `Attachment`, `RawAttachmentInput`, `Options`, the public `Klartext` enum
   skeleton. Test scaffolding and the sample corpus.
2. **HTML reducer.** Implement `plainText(fromHTML:)` over SwiftSoup with a custom node
   visitor that emits newlines on block and `<br>` boundaries (SwiftSoup's `.text()` flattens
   line breaks, so this is required). Golden test against both apps' current strippers. This
   alone retires the duplicated `HTMLStripper` / `HTMLText` code and proves the sharing model.
3. **Seam and parse.** Implement seam detection (HTML containers, then text markers) and
   `parse()` producing `visible` / `quoted`. Port Zirbe's multi line attribution wrapping and
   Blick's marker set, unify, add the two cross gains (`>` for Blick, `From:` for Zirbe).
4. **Signature and preview.** Signature separation behind `Options.separateSignature`, then
   `ParsedBody.preview()` carrying Blick's aggressive glance cleanup as a layer over `visible`.
5. **Attachments.** `classifyAttachments` cid join and `Attachment` / `userFacing`.
6. **Migrate.** Zirbe first (behavior preserving, it has the richer existing tests), then
   Blick's sheet to the hybrid and list to `preview()`, then Blick's accurate paperclip.

---

## 10. Out of scope, and the future

Named here so they do not quietly creep into Klartext or get lost.

A future **transport** module is a separate question from Klartext. If Zirbe's backlog
reaches M365 or Google, the shareable thing becomes Blick's Graph client, and that would be
its own shared package governed by the same two consumer rule. Content and transport stay
distinct modules. Design for it; do not build it now.

The **HTML render view** (WKWebView) stays Zirbe's. Klartext does not render. ~~Revisit only if
Blick decides to show formatted HTML, which is a real product step separate from fixing
truncation.~~ **Superseded (see section 12): this scope was reversed. Both apps need faithful
HTML rendering, and re-deriving it in each is the exact duplication Klartext exists to kill, so
rendering moved into the new KlartextUI product. The Klartext content core still renders nothing;
the package now also ships a rendering layer beside it.**

**Thread and conversation context** in Blick is a Graph feature, not a Klartext concern.

**iOS 26 FoundationModels** (Apple's on device LLM, no backend, in posture) could one day do
seam or signature detection with a model. Because SwiftSoup and the heuristics are fully
encapsulated, such a backend could slot in behind the same public API later. It is hardware
gated, so it could never be the only path; the heuristic core remains the floor. Noted as a
future option, not a v1 dependency.

---

## 11. Conventions

New Swift files in the Klartext repo carry the standard header (file name, `// Author: David
M. Anderson`, `// Built with AI assistance (Claude, Anthropic)`). Commits use the
`Co-Authored-By: Claude <noreply@anthropic.com>` trailer and David's git identity. Releases
are tagged `vMAJOR.MINOR.PATCH`; both apps pin to a tag.

---

## 12. KlartextUI — the rendering layer

The original design drew the line at content and declared rendering out of scope: each app
would keep its own WKWebView. That was backwards. Sharing the easy part (flattening HTML to
text) while leaving the hard part (rendering an HTML email faithfully) duplicated in both apps
is the precise duplication this package exists to remove, and the existing render view had a
real gap: it did not resolve `cid:` inline images, so embedded logos and signature graphics
rendered blank. So a second product owns rendering.

**The principle.** Klartext owns faithful content rendering in a drop-in SwiftUI view; the
consuming app owns all chrome around it. The view renders the email the way the sender intended
(their design, app neutral); the bubble, sheet, and navigation stay the app's identity. An app
fetches the email through its own transport, hands the toolkit a structured `EmailContent`, and
gets back SwiftUI views it drops in.

**Shape.** KlartextUI is a second SPM product in the same package and repo (one repo, one version),
depending on `Klartext` plus WebKit and SwiftUI, never on SwiftSoup. SPM platforms are package
wide, so every KlartextUI source is wrapped in `#if canImport(UIKit)` and compiles to empty on the
macOS slice that `swift test` uses; the core stays cross platform and the parsing tests are
untouched. KlartextUI's own tests (`KlartextUITests`) run on the iOS simulator through `xcodebuild
test`, and the views are checked against real mail through the harness app. The SwiftSoup
encapsulation rule is preserved in full: the UI lives in its own target and never imports WebKit
into the core or SwiftSoup into the UI.

### Public surface

```swift
// What the app fills from its own transport (Graph parts, the MIME tree, etc.).
public struct EmailPart {
    public var filename: String?
    public var mimeType: String
    public var contentID: String?
    public var disposition: Disposition   // reuses Klartext's Disposition
    public var data: Data?                 // part bytes, needed to paint cid: inline images
}

public struct EmailContent {
    public var html: String?
    public var plainText: String?
    public var parts: [EmailPart]
    /// Map onto Klartext's parser (drops the bytes; keeps sizes) and parse.
    public func parsed(options: Options = .init()) -> ParsedBody
}

// The faithful rich render.
public struct EmailHTMLView: UIViewRepresentable {
    public init(
        content: EmailContent,
        allowRemoteContent: Bool = false,
        identity: AnyHashable? = nil,     // the message the HTML shows; see below
        allowsTextSelection: Bool = true, // off: nothing in the page can be selected
        onLink: (@MainActor (EmailLink) -> Void)? = nil,
        onLoad: (@MainActor (EmailPage) -> Void)? = nil,
        onText: (@MainActor () -> Void)? = nil // the page could not be prepared and its text loaded instead
    )
    public init(
        content: EmailContent,
        images: @escaping @Sendable (ImageElement) -> ImageDecision, // asked once per remote image
        loadsAll: Bool,                   // the app loads every remote image but trackers
        blockRules: String? = nil,        // WebKit content rules JSON, applied to every load
        identity: AnyHashable? = nil,
        allowsTextSelection: Bool = true,
        onLink: (@MainActor (EmailLink) -> Void)? = nil,
        onLoad: (@MainActor (EmailPage) -> Void)? = nil,
        onText: (@MainActor () -> Void)? = nil,
        onTrackers: (@MainActor (Int) -> Void)? = nil, // trackers left out, when it loads or changes
        onBlockRulesFailed: (@MainActor () -> Void)? = nil // blockRules did not compile; every remote load is blocked
    )
}

// One image of a page, and what the app does with it.
public struct ImageElement: Sendable, Hashable {
    public let tag: String                  // img, picture or image
    public let attributes: [String: String] // names lowercased; a picture's are its first img's
    public let sources: [String]            // every URL it would load, srcset candidates included
    public let parts: [ImagePart]           // the elements it is made of, in document order
}
public struct ImagePart: Sendable, Hashable {
    public let tag: String                  // img, source or image
    public let attributes: [String: String] // names lowercased
}
public enum ImageDecision: Sendable, Hashable { case load, leave, tracker }

// A page the view has loaded, handed to `onLoad` once it is laid out.
@MainActor public struct EmailPage {
    public func pdf() async throws -> Data  // the whole page as drawn; throws EmailPageError.replaced
}
public enum EmailPageError: Error, Sendable, Equatable { case replaced }

// A tapped link, handed to `onLink`.
public struct EmailLink: Sendable, Hashable {
    public let url: URL      // the activated URL as the page gave it
    public let text: String  // the text rewriteAnchors judged the link by, as it was; on a page
                             // not rewritten, the anchor's visible text, whitespace collapsed
}

// The compact native render.
public struct EmailTextView: View {
    public init(content: EmailContent, options: Options = .init())
}
```

`EmailContent` is the single hand-off type. It carries part bytes, which the Klartext content
model deliberately omits, because painting a `cid:` inline image needs them; `parsed()` drops the
bytes back to sizes when it calls `Klartext.parse`. KlartextUI does `@_exported import Klartext`,
so a consumer writes only `import KlartextUI` and still sees `ParsedBody`, `Disposition`, and the
rest.

### EmailHTMLView

The rich path, a `UIViewRepresentable` over `WKWebView`. It renders force light (a white canvas,
`overrideUserInterfaceStyle = .light`, injected `color-scheme: light`), because dark mode inversion
breaks branded mail; injects a viewport and fits content to width; and never navigates in place
when a link is tapped. With no `onLink` handler the link goes to the system (Safari, Mail for
`mailto:`, the dialer for `tel:`); with one, the view cancels the navigation and hands the handler
an `EmailLink`, and the app decides whether and how to open it, so it can check the link first.
Each page the view loads goes to `onLoad` once it has been fitted to width, as an `EmailPage`
the app can read later: `pdf()` draws the whole page, not just what is on screen, so the app can
look at what the message showed (Zirbe reads QR codes from it). An `EmailPage` holds the web view
weakly and hands out nothing that could change it; once the view loads another page or is gone,
`pdf()` throws `EmailPageError.replaced`, so an app never reads one page as another. A finish
reported for any navigation but the latest is ignored. The PDF keeps the page's links as link
annotations, so an app must read it only and never share, save or hand it on, which would let
those links open without `onLink`.

A long press on a link shows no link preview and no link menu, because WebKit's preview loads the
page and its Open Link goes to Safari without the app seeing it. Nothing can be dragged out of the
page: on iPad a dragged link or image would reach Safari or another app the same way, so the web
view's drag interaction is switched off whenever it joins a window, when a navigation commits,
after each load, and when the page's process is relaunched. A page whose process dies is loaded
again once; if it dies again within a minute the message is shown as text, and after that nothing
is loaded, while a death more than a minute after the last counts as the first. The minute is
measured in system uptime, which a change to the date and time cannot move. With
text selection on, a long press or a pointer's secondary click on a link selects its text and shows
the system's text menu (Copy, Look Up, Translate and Search Web, which sends the selected text to
Safari's search engine), never Open or Copy Link. Share is removed from that menu, because it hands
a selected address to another app as a link. When the selected text is a web address, the system's
menu is Copy, Open Link and Add to Reading List, which open the address in Safari or save it there
without `onLink`, and so without the app's check of it; the view has no public way to remove them.
What opens is the selected text, never a link's hidden destination, but that text can include
characters the sender styled out of sight. An app that wants no such route passes
`allowsTextSelection: false`, which turns off WebKit's text interaction: nothing in the page can be
selected, so there is no text menu, no Copy and no Open Link, and a tap on a link still reaches
`onLink`.

Nothing in the page can be edited, so there is no Cut, Paste or keyboard, and nothing can be
dropped into it. A stylesheet sets `-webkit-user-modify: read-only !important` on every element
from a cascade layer named with the process's token, which overrides `contenteditable` (WebKit
applies the attribute as that property) and any sender stylesheet, since a layer declared first
wins over every `!important` rule declared after it. `rewriteAnchors` puts that sheet in the
document's real head through SwiftSoup, and its layer name also marks the page as one it wrote. The
view puts its own copy, with the viewport and `color-scheme`, first in the head of every page
through SwiftSoup as well: the page is parsed, the view's elements are prepended to the head the
parser built, and the document is serialized again, so WebKit parses SwiftSoup's output and never a
string the view spliced into the sender's markup. A page SwiftSoup cannot parse is shown as text,
and so is one the view cannot prepare within the same two-second limit, which it works on off the
main thread, loading only the newest page it was given, and one with an element or comment nested
deeper than 512 levels, counting `<html>`: WebKit's parser puts one deeper beside its parent,
closing the parent early, so the tree it builds is not the one SwiftSoup judged.
Before a page is written out, by `rewriteAnchors`, `insertLink` or the view, every `noscript` is
removed with its content, which is markup to a parser with scripting off and text to one with it
on, and which WebKit does not display, as is a raw text element inside SVG or MathML that holds a
`<`, which WebKit reads as markup, and an `<image>` outside SVG and MathML becomes the `<img>`
WebKit's tree builder makes of it. An `<image>` below an element named like an HTML integration
point (`foreignObject`, `desc`, `title`, `mi`, `mo`, `mn`, `ms`, `mtext`, `annotation-xml`) is
renamed too, whatever namespace that element is in, so in the few trees where WebKit keeps it an
SVG or MathML image, a link around it reads as holding an image when WebKit's does not.
`rewriteAnchors` removes every attribute of `<html>` and `<head>` except `lang` and `dir` on
`<html>`, which set the page's language and writing direction for right-to-left mail; a sender can
set both on any element anyway, and the serializer escapes their values. An inline `!important`
declaration still beats a layer, so on a page `rewriteAnchors` wrote, it also removes
`contenteditable`, makes `input` and `textarea` read-only, and appends the same declaration to any
`style` attribute that names the property or holds an escape, through the CSS tokenizer described
above. `designMode` needs a script, and the page has none. On a page not rewritten, an inline
declaration can still make a region editable. Copying or cutting puts the selection on the
pasteboard as plain text and nothing else, with no URL, HTML or rich text item, on any page: the
view's script cancels the page's `copy` and `cut` events and the coordinator writes the selection's
text itself, so a copy pasted elsewhere cannot become a link that opens without the app's check.

Checks on the link itself (look-alike hosts, text naming a different site, tracking parameters)
belong in the app. Its new capability over the old view is a `cid:` scheme handler
(`WKURLSchemeHandler`) that serves inline image bytes from `EmailContent.parts` on the device, so
embedded logos and signature graphics paint instead of showing a broken box. The handler is built
on a fresh configuration per `makeUIView`, registered before the web view exists, and retained on
the coordinator; the call site keys the view identity on the message so SwiftUI rebuilds it on
message change.

A new `html` or a flip of `allowRemoteContent` reloads the page, and so does an `images` decision,
`loadsAll` or `blockRules` that changes the prepared page, its allowed hosts or its rules; nothing
else does, and a render that changes none of them compiles no rules, including one whose page fell
back to text because Klartext's rules did not compile. A page shown as text after its process died
twice stays text until `html` changes. When the caller passes the same non-nil `identity` as for the
page before, as when an app marks a page again after the reader approves a site, the reload keeps
the reader's place: the scroll position, taken in the page's CSS pixels, is restored once the new
page has been fitted to width, and stops at the new page's end if it is shorter. A different
`identity`, or none, starts at the top.

Nothing in a message reaches the network unless the consumer opts in. A `WKContentRuleList` blocks
every load of any scheme and exempts only what never leaves the device: the locally loaded document
(`about:`), `cid:` parts and `data:` bytes. One exemption can be added, remote images, and nothing
else: stylesheets, scripts, fonts, frames, sockets and navigations stay blocked.
`allowRemoteContent` adds it for every remote image, and so does `images` with `loadsAll`. With
`images` and `loadsAll` false, it is added only for the hosts of the sources the decision loaded,
each host exactly as written in the URL (a subdomain is its own host), at most 100 of them in page
order, with the number past that written to the system log. One rule allows `^https?://host/` and
another `^https?://host:[0-9]+/`, so a host followed by a user name, as in `https://host:1@other/`,
never matches. A host is taken only from a URL with no user name, backslash, space or control
character, lowercased, and only when it is letters, digits, dots and hyphens, with each dot escaped
for WebKit's regex; any other host is not allowed. A rule list that varies by page is named by a
hash of its content, so views showing different pages never share a name, and the first compile in a
process waits while every stored list with such a name is removed, ignoring any removal that fails,
so they do not pile up across launches. The page also opens with a Content-Security-Policy of
`font-src 'none'; style-src 'unsafe-inline'`, so no font file and no style sheet loads from any
address, `data:` and `cid:` included, whether or not the page was rewritten. This is a privacy gate,
not a convenience toggle: remote images are tracking pixels and a new external destination, so
loading them is the consumer's explicit choice.

Each image is decided on the parsed page the view serializes for its head, before WebKit sees it. An
image is an `<img>` (`src` and every `srcset` candidate), a `<picture>` (each child `<source>`'s
`srcset` candidates and each child `<img>`, asked about once), or an SVG `<image>` (`href` and
`xlink:href`). A `srcset` is read as the HTML standard reads it, so a URL runs to the next space and
can hold commas. An image whose every source is `cid:` or `data:` never leaves the device, is not
asked about and loads as it is. Every other image becomes an `ImageElement` handed to the decision,
with a part for each element it is made of, so an app can judge a picture's `<source>` by its own
size: `.load` keeps it, and `.leave` and `.tracker` remove every source attribute from it, keeping the
element so the layout does not shift; each image answered `.tracker` counts once toward the number
`onTrackers` receives on the main actor when the page loads and whenever the count changes.
`allowRemoteContent` is the decision that answers `.tracker` for a likely beacon, `.load` for every
other image when true and `.leave` when false. A likely beacon has a part with declared `width` and `height`
whose product is at most 25 square pixels, or an inline `style` giving `width`, `height`,
`max-width` or `max-height` of 1px or less, `display:none` or `visibility:hidden`. A repeated
address is not a signal, since newsletters repeat icons.

The decision covers elements only: an SVG `feImage`, a `<video poster>`, an `<input type=image>` and
a CSS background load a remote image whenever its host is allowed, which with `loadsAll` false means
only from a host an image the app loaded is on. A redirect is a new request under the same rules, so
one that stays on an allowed host is followed and one that leaves it is blocked.
`blockRules` is a JSON array of WebKit content rules from the app, compiled into a list of its own
beside Klartext's, so no rule in it can lift a block of Klartext's; WebKit applies both lists to
every request, redirects included, which is how an app stops an image that redirects to a host it
refuses. If `blockRules` fails to compile, the page loads with every remote load blocked, the
failure goes to the system log, and `onBlockRulesFailed` is called on the main actor each time
such a page loads. WebKit's rule regex has no alternation, so each exempt scheme is its
own rule. If Klartext's rule list fails to compile, the view shows the message as plain text rather
than load it ungated.

The message's own scripts never run, forms do not submit, and each view gets a non-persistent data
store, so no cookie or storage outlives it. `allowsContentJavaScript` is off, which stops the
page's scripts and leaves the view's own: the fit-to-width script goes through
`evaluateJavaScript`, and the click listener that reads a tapped link's text is a user script in
`WKContentWorld.defaultClient`, a world the page cannot see or reach. Everything that script calls
is taken from the DOM's prototypes when it is injected, before the page exists, so a named element
cannot shadow it. On `click` and `auxclick` the listener reports the anchor's `href` and its judged
text to a script message handler; a link without one reports no text on a page `rewriteAnchors`
wrote, whether or not it held links, and its `innerText` on a page it did not. The navigation
decision pairs that report with the activated URL. The URL decides: when the report names another
address, the text is taken from the rewritten page's links to the activated URL if they were all
judged by one text, and when they were not, or no link goes there, `onLink` is not called and
nothing opens. A page not rewritten reports an empty text in that case. The package still never
fetches the email itself; transport stays per app, as section 1 requires.

### EmailTextView

The compact path, pure SwiftUI over `content.parsed()`: the `visible` content shown and
selectable, the `quoted` history folded behind a disclosure, and any separated `signature`
rendered subdued. This is the chat or glance shape, the native counterpart to the web render.
Signature separation follows the conservative core rules unchanged (the `-- ` delimiter and known
mobile footers only), so an Outlook desktop contact block stays in the body rather than risk
folding a real sentence.

### The harness

`Harness/` is a bare-bones IMAP email reader whose only purpose is to exercise these views against
real mail on the simulator. It is a standalone Xcode application, not part of the Swift package: it
depends on SwiftMail for IMAP, and that dependency lives inside the generated Xcode project, never
in `Package.swift`, so the package's dependency graph stays SwiftSoup only and a consumer never
resolves SwiftMail. The project is produced by `Harness/generate_project.rb` and gitignored along
with its build output; the generator, the Swift sources, and a README are what the repo tracks, in
the spirit of a Tuist or XcodeGen spec. Credentials are held in memory for the session only and
never written to disk. See `Harness/README.md`.

### Verification

The gate is verified on the simulator by hosting `EmailHTMLView` over a message carrying a script,
a remote stylesheet, a remote image and a remote frame: blocked, none of them load and the script
does not run; with `allowRemoteContent`, the image loads and the rest stay blocked. The `cid:`
inline image paints with remote content off.

The image tests serve images from a local server and check which were requested. A decision that
loads one host's images loads only those: a redirect on that host is followed, while a redirect to
another host and a CSS background from another host are blocked. With `loadsAll`, that CSS
background loads. A tracker is not requested and is counted. `blockRules` stops an image the
decision loads, cannot lift Klartext's blocks with `ignore-previous-rules`, and when they do not
compile the page renders with nothing requested. Rendering again with the same inputs reloads
nothing, compiles nothing and reports no count again, and a per-image page whose process dies twice
stays text however often it is rendered again.
