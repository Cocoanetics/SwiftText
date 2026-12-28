# Markdown → EPUB export

`SwiftTextEPUB` turns a Markdown manuscript (plus a cover image and metadata)
into a valid **EPUB 3** publication — the native equivalent of reaching for
`pandoc -o book.epub`. Output validates cleanly under
[`epubcheck`](https://www.w3.org/publishing/epubcheck/) (EPUB 3.3 rules).

It follows the same shape as `SwiftTextDOCX`/`SwiftTextPages`: walk the
swift-markdown AST, build the format's files, and zip them into the container.

## CLI

```bash
swifttext render manuscript.md -o book.epub \
  --title "The Shattered Skies" \
  --author "Elise Kummer" \
  --language en \
  --chapter-level h2 \
  --toc-depth 1 \
  --cover cover.jpg \
  --css house-style.css
```

- **`--chapter-level h1…h6`** — a new chapter file begins at every heading of
  this level (default `h1`). Content before the first such heading becomes a
  front-matter section (kept out of the table of contents). A chapter's TOC
  label is its run of leading consecutive headings joined with `": "`, so a
  `## 1` immediately followed by `### The Birthday…` reads as
  *“1: The Birthday…”* in the navigation while both headings still show in the
  chapter body.
- **`--toc-depth <n>`** — how many heading levels below `--chapter-level` are
  listed beneath each chapter in the table of contents (default `0`: chapters
  only). With `--chapter-level h2 --toc-depth 1`, every `###` becomes a nested
  entry in `nav.xhtml` and `toc.ncx` linking to the heading's id in its chapter
  file. Headings already folded into a chapter's label aren't repeated.
- **`--no-toc-page`** — leave the contents page out of the reading order
  (`EpubOptions.tocPage = false` in the library). `nav.xhtml` stays in the
  manifest as the nav document, so the reading system's own contents list is
  unchanged, but the spine runs from the title page straight into the first
  chapter, and the `toc` landmark (which would point at a page outside the
  spine) is left out. By default the contents page follows the title page.
- **`--toc-title <text>`** — the contents page's title, such as `Contents`
  (`EpubOptions.tocTitle` in the library): the heading of `nav.xhtml`'s table
  of contents, its `<title>` and the `toc` landmark. Without it the heading is
  the book title and the other two use the `--language` label ("Table of
  Contents", "Inhalt", …). The same option titles the HTML/PDF `--toc` page.
- **`--cover <image>`** — JPEG/PNG/GIF/WebP/SVG. Embedded as the OPF
  `cover-image`, wrapped in an aspect-fit SVG so it fills the screen. Apple
  Books wants a cover at least 1400px wide.
- **`--title` / `--author` (repeatable) / `--language`** — Dublin Core
  metadata. The title defaults to the document's first heading, then the input
  filename. `--language` is also the PDF catalog `/Lang`.
- **`--identifier`** — a stable `dc:identifier` (for example
  `urn:uuid:2b9c1d84-7a3e-4f65-b0d1-6c8e4a7f9e12`). Without it every build gets a
  new UUID, and a reading system treats the file as a different book. A value
  you pass is also refined with ONIX identifier-type `01`.
- **`--isbn`** — a second identifier, the ISBN-13 as printed
  (`978-3-16-148410-0`), refined with identifier-type `15`.
- **`--publisher` / `--rights` / `--description`** — `dc:publisher`,
  `dc:rights` and `dc:description`.
- **`--series` / `--series-index`** — `belongs-to-collection` with
  `collection-type` `series` and, when the index is set, `group-position`.
  The series name is also the title-page line between the subtitle and the
  author (EPUB always; HTML and PDF when `--title-page` is set).
- **Accessibility** — only what you pass, so an ordinary book makes no claim:
  `--access-mode`, `--access-mode-sufficient`, `--accessibility-feature` and
  `--accessibility-hazard` (each repeatable), `--accessibility-summary`,
  `--conforms-to` and `--certified-by`. The last is `a11y:certifiedBy`; when it
  is set the package declares the `a11y:` prefix, and when `--conforms-to` is
  set too it refines that claim.
- **`--css <file>`** — a shared stylesheet flag that also applies to `html` and
  `pdf` output. For EPUB it is appended after the bundled reading stylesheet
  (so author rules win) and referenced from every content document — e.g. to
  swap the default scene-break rule for custom artwork.

## Markdown attributes

Trailing Pandoc attributes are consumed across `render` formats:

```markdown
# Copyright {.prelim .copyright}

# Thanks {.unlisted .unnumbered}

![A mark](mark.svg){.centre width=35% height=100}

::: {.book .centre}
A centred line
:::
```

Heading classes appear on both the heading and its EPUB chapter `<section>`.
For example, `.copyright h1 { display: none }` in `--css` hides the title while
keeping the rest of that chapter. Explicit ids (`{#copyright .prelim}`) also
work. `.unlisted` omits a heading from nav/NCX and HTML/PDF contents and PDF
bookmarks, while retaining the chapter in the EPUB spine. If every chapter is
`.unlisted`, EPUB keeps the first body chapter in nav/NCX so these required
navigation documents remain valid. `.unnumbered` is accepted; headings are not
automatically numbered.

A few chapter heading classes also set the chapter's structural semantics: the
section's `epub:type` and DPUB-ARIA `role`, and the `epub:type` of its `<body>`.

| Class | Section `epub:type` | `role` | `<body>` |
|---|---|---|---|
| (none) | `chapter` | `doc-chapter` | `bodymatter` |
| `.part` | `part` | `doc-part` | `bodymatter` |
| `.introduction` | `introduction` | `doc-introduction` | `frontmatter` |
| `.copyright` | `copyright-page` | — | front/back |
| `.dedication` | `dedication` | `doc-dedication` | front/back |
| `.acknowledgements` (or `.acknowledgments`) | `acknowledgments` | `doc-acknowledgments` | front/back |
| `.backmatter` | — | — | `backmatter` |

A `.part` chapter also groups the chapters after it: the nav's `<ol>` and the
NCX nest them under the part, up to the next part or a chapter-level heading of
the back matter (`.backmatter`, `.copyright`, `.dedication`,
`.acknowledgements`). An `.unlisted` part groups nothing. The HTML/PDF `--toc`
contents and the PDF outline nest the same way. A title such as
`Part I: Beginnings` puts its label in `<span class="part-label">`, so the part
page sets "Part I" in small capitals above "Beginnings"; the separator, as
written (`: `, or ` : ` with French spacing), stays in the text (drawn
transparent) for screen readers and the contents. In PDF a part
opens a page of its own, on the side `--chapter-start` asks for, with no running
head, and every chapter of its level after it starts a new page too. Style it
with `.part`, `.part-label` and `.part-separator` in `--css`.

"Front/back" is `frontmatter` before the first chapter or part and `backmatter`
after it. Content before the first chapter heading stays `frontmatter`. The
"Beginning" landmark points at the first `bodymatter` chapter. The cover's SVG
wrapper carries `role="img"` and `aria-label="Cover: <title>"`.

Image attributes emit `id`, `class` and `height` on `<img>`, and validated positive
`width` values as inline CSS, so they win over stylesheet width rules. Widths accept
percent, pixels (`120`, `120px`) or `pt`, `pc`, `in`, `cm`, `mm`, `q`. Fenced divs
become `<div>` in HTML, EPUB and PDF, with Markdown parsed inside; `::: centre`
is shorthand for `::: {.centre}`, and divs can nest. DOCX keeps the content and
images while consuming the attributes and div fences, without applying CSS
classes or image dimensions. Pages applies image widths, the alignment and the
space above that `--css` gives classes, and its title-page styles (see
[PAGES_WRITING.md](PAGES_WRITING.md#title-pages-and-block-layout)). Code
examples remain literal.

## Library

```swift
import SwiftTextEPUB

var metadata = EpubMetadata(
    title: "The Shattered Skies",
    authors: ["Elise Kummer"],
    language: "en",
    identifier: "urn:uuid:2b9c1d84-7a3e-4f65-b0d1-6c8e4a7f9e12",
    coverImage: try? Data(contentsOf: coverURL),
    coverImageFilename: "cover.jpg")
metadata.identifierType = "01"
metadata.publisher = "ELRIXEN Books"
metadata.isbn = "978-3-16-148410-0"
metadata.series = "Legal English for Lawyers"
metadata.seriesPosition = "1"

try MarkdownToEpub.convert(
    markdown, to: outputURL, metadata: metadata,
    options: EpubOptions(chapterLevel: 2, tocDepth: 1, userCSS: nil))
```

`EpubMetadata`'s `identifier` (a `urn:uuid:` by default) and `modified`
timestamp default to a fresh UUID and the current time; pass explicit values
for a reproducible, byte-identical build.

## What it emits

A standard OCF ZIP container:

```
mimetype                     (first entry, stored — as the spec requires)
META-INF/container.xml
OEBPS/content.opf            (OPF 3.0: Dublin Core metadata, manifest, spine)
OEBPS/nav.xhtml              (EPUB 3 nav: toc + landmarks)
OEBPS/toc.ncx                (EPUB 2 NCX, for older reading systems)
OEBPS/styles/stylesheet.css  (bundled reading style + any --css appended)
OEBPS/images/cover.<ext>     (when a cover is given)
OEBPS/images/<name>.<ext>    (each local image the chapters show, once)
OEBPS/text/cover.xhtml       (aspect-fit SVG cover page)
OEBPS/text/titlepage.xhtml   (generated from the metadata)
OEBPS/text/chNNN.xhtml       (one XHTML content document per chapter)
```

Images in the body (`![alt](assets/photo.png)`) are resolved relative to the
Markdown file — `EpubOptions.baseURL` in the library — as for the PDF. Each
local SVG, PNG, JPEG, GIF or WebP is copied into `OEBPS/images/` once, listed in
the manifest with its media type, and the chapter's `src` points at the copy.
A file counts as SVG only when its root element is `<svg>`. Remote and `data:`
sources, and files that can't be read or aren't one of those formats, are left
as written. Without a base directory (`--stdin`, or `baseURL: nil`) nothing is
read from disk, so leave it unset when converting Markdown you don't trust.

Chapter bodies are rendered through the Markdown renderer's XHTML mode
(`SwiftMarkdownHTMLRenderer` with `.xhtml`), so void elements are self-closed
and the documents parse as well-formed XML rather than lenient HTML5.

## Not yet

Nested (multi-level) tables of contents, per-chapter footnote sections, and
custom `@font-face` embedding. The first pass targets long-form prose (novels,
manuscripts), which is what the container, chaptering, cover, and metadata
above cover.
