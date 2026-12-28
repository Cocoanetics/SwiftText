# Writing documents

Two commands produce documents:

- `swifttext render` turns **Markdown** into HTML, PDF, DOCX, Pages or EPUB.
- `swifttext pdf` turns **HTML, Markdown, a .docx, an .eml email or a URL** into a PDF.

`swifttext help render` and `swifttext help pdf` list every option of the
installed version.

## `render`: Markdown → HTML, PDF, DOCX, Pages, EPUB

```bash
swifttext render input.md -o output.<html|pdf|docx|pages|epub>
cat input.md | swifttext render --stdin -o output.pdf
```

The format comes from the `-o` extension, or from `--format`. Without `-o` the
output is the input's name with `.html`. HTML input isn't accepted; use `pdf`.

### Documents and reports

- `--title`, `--author` (repeatable) set the metadata; the title defaults to the
  first top-level heading.
- `--title-page` (HTML, PDF) starts with a title page from `--title`,
  `--subtitle`, `--series` and `--author`. `--toc` adds a contents page, or puts
  it at a `<!-- toc -->` line. `--toc-title Contents` replaces its heading (the
  `--language` label, "Table of Contents" in English); it titles the EPUB
  contents page too.
- `--paper a4|letter` and `--landscape` set the page.
- `--page-break-before h2` starts every `##` section on a new page (PDF, HTML, Pages).
- `--smart` turns straight quotes, `--`, `---` and `...` into typographic
  punctuation; `--language de` picks German quotes („…“). `--language` is also
  the PDF catalog `/Lang` and the EPUB `dc:language`.
- `--footnotes section|end|page` places footnotes per block, at the end, or at
  the foot of each PDF page.
- `--footnote-labels source` labels a footnote with the number in its id, so
  `[^31]` and `[^k2-31]` show 31 (HTML, PDF). For digitised books and excerpts
  whose printed numbers must survive; ids without a number keep the running one.
- `--link-citations` makes `[n]` references clickable to the list item that
  starts with `[n]`.
- `![](logo.png){width=3cm}` sets an image's width in HTML, PDF and EPUB:
  positive percent, pixels (`120`, `120px`) or `pt`, `pc`, `in`, `cm`, `mm`, `q`.
- `--css style.css` appends custom CSS (HTML, PDF, EPUB). DOCX takes
  only its alert-box colours; Pages also text alignment and the layout of classes.

### Books

- `--running-heads` puts the title and current chapter in the PDF header;
  `--mirrored-heads` gives classic left/right book furniture.
- `--chapter-level h1` (default) decides which heading starts a chapter;
  `--chapter-start right` starts each chapter on a right-hand page.
- `# Part I: Beginnings {.part}` marks a part: the chapters after it nest under
  it in the EPUB nav/NCX, the `--toc` contents and the PDF outline, up to the
  next part or a `{.backmatter}` chapter. In PDF it gets a page of its own (on
  the `--chapter-start` side) with no running head, "Part I" set above its title.
- `--number-from-chapter` leaves the title page, imprint and contents unnumbered
  and starts page 1 at the first chapter.
- EPUB: `--cover cover.jpg` (at least 1400 px wide for Apple Books),
  `--chapter-level` splits chapters into files, `--toc-depth` nests headings
  under each chapter in the table of contents.
- EPUB publication: `--identifier` (a stable id, so a rebuild is an update of
  the same book), `--isbn`, `--publisher`, `--rights`, `--description`,
  `--series` and `--series-index`. `--series` is also the title-page line
  between the subtitle and the author.
- Accessibility metadata is only what you pass: `--access-mode`,
  `--access-mode-sufficient`, `--accessibility-feature`, `--accessibility-hazard`
  (each repeatable), `--accessibility-summary`, `--conforms-to` and
  `--certified-by`.

### Pages output

`-o report.pages` writes a single-file Pages document that opens and edits in
Pages. `--package` writes a directory bundle instead. Reading it back
with `swifttext pages report.pages -m` gives the Markdown again.

- `![](logo.png){width=25%}` sets an image's width: percent of the text width,
  pixels (`120`, `120px`) or `pt`, `pc`, `in`, `cm`, `mm`, `q`.
- `# Title {.title}` and `::: subtitle`, `::: series`, `::: author` and
  `::: copyright` divs use editable title-page paragraph styles.
- With `--css`, classes set a block's `text-align`, `margin-top` and
  `padding-top` (`::: centre`), and the `color` and `font-weight` of the editable
  title-page styles. Weight accepts only `normal`/`bold` keywords, not numeric
  `400`/`700`. To clear a title heading's bold weight, target the heading itself:
  `.titlepage .title { font-weight: normal; }`.

### PDF engines

`--engine webkit` (macOS only, and the default there) supports full CSS.
Headings stay with the text below them in both engines; `break-after: avoid` in
`--css` does the same for other short blocks, such as a label over a paragraph.
`--engine swift` needs no WebKit and is the only engine on Linux and Windows;
with it, `--font file.ttf` replaces the default fonts.

## `pdf`: HTML, Markdown, DOCX, email or URL → PDF

```bash
swifttext pdf page.html -o page.pdf
swifttext pdf https://example.com -o example.pdf
swifttext pdf message.eml               # writes message.pdf
cat page.html | swifttext pdf --stdin -o page.pdf
```

`--paper`, `--landscape` and `--engine` work as for `render`. For Markdown with
title pages, contents or book layout, use `render` instead.
