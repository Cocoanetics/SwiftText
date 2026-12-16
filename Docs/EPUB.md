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
- **`--cover <image>`** — JPEG/PNG/GIF/WebP/SVG. Embedded as the OPF
  `cover-image`, wrapped in an aspect-fit SVG so it fills the screen. Apple
  Books wants a cover at least 1400px wide.
- **`--title` / `--author` (repeatable) / `--language`** — Dublin Core
  metadata. The title defaults to the document's first heading, then the input
  filename.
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

Image attributes emit `id`, `class`, `width` and `height` on `<img>`. Fenced divs
become `<div>` in HTML, EPUB and PDF, with Markdown parsed inside; `::: centre`
is shorthand for `::: {.centre}`, and divs can nest. Pages and DOCX keep the
content and images while consuming the attributes and div fences, without
applying CSS classes or image dimensions. Code examples remain literal.

## Library

```swift
import SwiftTextEPUB

let metadata = EpubMetadata(
    title: "The Shattered Skies",
    authors: ["Elise Kummer"],
    language: "en",
    coverImage: try? Data(contentsOf: coverURL),
    coverImageFilename: "cover.jpg")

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
OEBPS/text/cover.xhtml       (aspect-fit SVG cover page)
OEBPS/text/titlepage.xhtml   (generated from the metadata)
OEBPS/text/chNNN.xhtml       (one XHTML content document per chapter)
```

Chapter bodies are rendered through the Markdown renderer's XHTML mode
(`SwiftMarkdownHTMLRenderer` with `.xhtml`), so void elements are self-closed
and the documents parse as well-formed XML rather than lenient HTML5.

## Not yet

Nested (multi-level) tables of contents, per-chapter footnote sections,
embedding of inline body images referenced by relative path, and custom
`@font-face` embedding. The first pass targets long-form prose (novels,
manuscripts), which is what the container, chaptering, cover, and metadata
above cover.
