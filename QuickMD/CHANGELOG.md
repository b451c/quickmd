# Changelog

All notable changes to QuickMD will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.19.0] - 2026-12-31

Hebrew and Arabic from the right, Reading Mode for every document, the interface in Spanish and French, and every character visible while you edit.

### Added
- **Hebrew and Arabic read from the right (#83), a first step:** a paragraph, a heading or a list whose first letter is Hebrew or Arabic starts at the right edge, in the window, in Print and in PDF. Quotes, alerts, footnotes and tables stay as they were for now. Thanks to @yahav10.
- **Reading Mode for every document (#80):** Settings ▸ General ▸ "Open documents in Reading Mode". Documents (⇧⌘D) and Contents (⇧⌘T) can now be shown in Reading Mode too. Thanks to @januz.
- **The interface in Spanish and French.** As with Simplified Chinese, both were translated with Claude and have not been proofread by a native speaker yet; corrections are welcome in #69.
- **An optional weekly check for a new version (GitHub and Homebrew version).** It is off until you say yes, and QuickMD asks once. A new version shows as a quiet note in the corner of the window.
- **Keys written as `<kbd>`** are drawn in an outline.
- **HTML tables inside quotes and alerts** are drawn as tables.

### Changed
- **Find:** a search for H2O also finds H₂O written with subscript characters.
- **Check for Updates** tells GitHub less: no language, no macOS version and no app version.

### Fixed
- **Source Edit: Chinese, Hebrew, emoji and other characters outside the code font stay visible** while you type and after you paste. Thanks to @fancyboi999 for the report and the fix (#84, #85).
- **No "missing file" bar when another editor replaces the file while saving it.** Thanks to @seanmorton (#81).
- **`.mdown` and `.mkd` files open in QuickMD again** on macOS 27.
- **Formulas:** an exponent on an exponent, and names, roots and brackets inside an exponent, have the size TeX gives them; they were too small. The degree of a root is small, as in TeX.
- **Export as PDF:** a link that is only a formula can be clicked.
- **Settings ▸ Themes:** the buttons under the list are no longer cut.

## [1.18.1] - 2026-12-20

A fix for the Mac App Store version: opening a file no longer leaves a quarantine mark on it.

### Fixed
- **Mac App Store version: opening a file no longer leaves a quarantine mark on it.** macOS marked every document QuickMD opened (the `com.apple.quarantine` attribute), and some programs then refused to open the file. Reading a file now leaves it untouched: QuickMD keeps its recent documents and restored windows in a way macOS does not mark. Thanks to the App Store reviewer who reported it. The GitHub and Homebrew version was never affected.
  - Files marked by an earlier version keep the mark; `xattr -d com.apple.quarantine file.md` in Terminal removes it.
  - A file you SAVE from Source Edit in the Mac App Store version is still marked: macOS marks every file a sandboxed app writes.

### Changed
- **Mac App Store version:** to edit a document opened from Open Recent or restored at launch, QuickMD asks once for access to its folder. The Dock menu lists recent documents while QuickMD is running.

## [1.18.0] - 2026-12-17

HTML in documents, the interface in Polish and Simplified Chinese, TextBundles, tables inside quotes and alerts, and many files opened at once keep their own tabs.

### Added
- **HTML in documents (#68):** a README written with HTML reads as its author meant it, in the window and in Print and PDF. Thanks to @neithern.
  - Bold, italic, code and link tags (`<b>`, `<strong>`, `<i>`, `<em>`, `<code>`, `<kbd>`, `<a href>`) are drawn like their Markdown twins. A tag without its partner stays text, so `if x<b and y>z` reads as written.
  - `<sub>` and `<sup>` are drawn as subscripts and superscripts: H₂O, x². The lines keep their even spacing; copied text reads H₂O and x², and rich text keeps real subscripts and superscripts.
  - `align="center"`, `align="right"` and `<center>` line up paragraphs, pictures, rows of badges and headings.
  - `<h1>` to `<h6>` are headings like `## Title`: listed in Contents and in the PDF outline; they fold, copy their section and take `#links`.
  - `<table>` is drawn as a table, also without a header row, and a table of pictures with names under them (a contributors list) as rows of pictures with captions.
  - Links to HTML anchors (`<a name="…">`, `id="…"`) land, "back to top" links too.
  - All of it inside quotes and alerts as well.
- **The interface in Polish and Simplified Chinese (#69).** QuickMD follows the language of your Mac; System Settings ▸ General ▸ Language & Region ▸ Applications can set another one for QuickMD alone. Simplified Chinese is a first edition. It was translated with Claude, follows the terms macOS itself uses, and has not been proofread by a native speaker yet. If a wording reads unnaturally, please suggest a better one in #69; every text is listed in one table per language in `Translations/`. Translations into other languages are welcome. Thanks to @neithern.
- **TextBundles (`.textbundle`) open like any Markdown file (#73):** the text shows with its pictures, reloads when another app saves it, and works with Source Edit, Print and PDF, Open in External Editor and links between bundles; Open Folder lists a bundle as one document. Zipped bundles (`.textpack`) are not read for now. Thanks to @GregOriol.
- **Tables inside quotes and alerts** are drawn as tables, with selection, copy, Find, links, Print and PDF.

### Changed
- **Print and PDF: lines with an inline formula keep the window's spacing in the default font too.**
- **Export as PDF: a paragraph with many formulas used as link text exports much faster,** the more so the more formulas it holds.
- **Quotes whose lines start with `<br>` or with a link in angle brackets** (`> <https://…>`) open a little faster.

### Fixed
- **Many files opened at once keep their own titles and documents:** after opening a folder's worth of files as tabs, a tab no longer shows its neighbour's title or document. Thanks to @aathan for the report (#74).
- Opening a file right after launch no longer leaves a second window with the same tab.
- **GitHub badges and draw.io pictures (SVG) draw their text:** build status, version and diagram labels were missing or in the wrong place.
- **Windows reopen at the width you left them,** also after side by side editing, and leaving side by side gives back the width it added.
- **Formulas: a size or style switch ends at its closing brace.** In `{\scriptstyle a + b} \: c` only `a + b` is small.
- **Pictures after a reload** show the current files; an edited picture no longer stays as it was until the window is reopened.
- A document opened as a new tab joins the end of the tab bar.
- Tables with many columns in a narrow window keep their rules inside their columns, and their cells no longer pile up at the left edge.
- App Store build: no folder access panel opens by itself while a document is in Source Edit in another window; the picture shows its Grant Folder Access button instead.

## [1.17.0] - 2026-12-07

Fold sections, go Back and Forward, reopen where you stopped reading, a richer PDF export, a spacing setting, and many documents shown and printed more faithfully.

### Added
- **Fold sections:** a chevron beside a heading hides or shows everything under it. View ▸ Fold All Sections (⌥⇧⌘←) and Unfold All Sections (⌥⇧⌘→). A search hit, a Contents click or a link into a folded section opens it; Print, PDF and Copy Markdown always include every section.
- **`<details>` sections collapse and expand, and HTML comments are hidden.** A click on the triangle or the summary shows or hides what is inside; Print and PDF show every section open. Thanks to @shmuelzon (#66).
- **Go ▸ Back (⌘[) and Forward (⌘]):** after a click in Contents, on a link to a heading or on a footnote, Back returns to exactly where you were reading.
- **A document reopens where you stopped reading,** for the 200 documents you read most recently. Clear Menu and "Clear list" forget these places.
- **Footnotes link both ways:** click a footnote number to jump to its note, and the ↩ at its end to come back.
- **Export as PDF:**
  - "Use the current theme" exports dark and custom themes as they look in the window. Off by default; Print stays light.
  - The PDF has an outline (bookmarks) built from the headings, and "Page numbers" numbers the pages.
  - Links work: web and mail links open, links to a heading and footnote numbers jump to their place.
- **Code blocks in Print and PDF have the window's syntax colours.**
- **Spacing setting:** Settings ▸ Fonts ▸ Spacing: Comfortable (more space between lines and list items) or Compact (the look of earlier versions). Thanks to @neithern for the suggestion (#67).
- **Headings inside list items, quotes and alerts** (`- ## Note`, `> ## Title`, a quoted line underlined with `===`) are drawn as headings and listed in Contents.
- **Lists, task items, code blocks and horizontal rules inside quotes and alerts** are drawn as such instead of as their raw characters.
- **Formulas: more of LaTeX.** `align`, `equation`, `gathered`, `multline`, `dcases`, `\boxed`, `\underbrace`, `\overset`, `\xrightarrow`, `\dfrac`, `\tfrac` and others are typeset, and colours (`\color`, `\textcolor`, `\colorbox`) are drawn.
- **A display formula too wide for the window** is broken into lines at its `=` or operators instead of being cut off or shrunk beyond reading.
- A display formula (`$$…$$`) inside a footnote is drawn as a formula; VoiceOver reads a display formula as an image labelled with its LaTeX.
- **The copy button of a code block copies a terminal session's commands** without their `$ ` prompts and output lines.
- **Help ▸ Acknowledgements** lists what ships inside QuickMD with its licences.

### Changed
- **Spacing: Comfortable is the new default.** Lines are a little taller and list items have space between them. Settings ▸ Fonts ▸ Spacing ▸ Compact brings back the spacing of 1.16. Print and PDF always use Compact.
- **A code block without a language is drawn plain** (no guessed colours), as are blocks marked `text`, `plain`, `output` or `log`. A block that names its language keeps its colours.
- **Text indented by four spaces or a tab after a blank line is a code block,** as in CommonMark (older READMEs write commands this way).
- **Nested lists are indented by how deep they are,** not by how many spaces they are written with.
- **Theme colours that could not be read on their background are adjusted** just far enough to read, in the built-in themes and in custom ones; the hue stays.
- **Formulas follow TeX more closely:** spacing around operators and after commas, fractions that no longer touch their bar, `\vec` clear of short letters, the degree of a root on its sign.
- **Formulas in Print and PDF are sharp vector drawings** instead of pictures.
- **Print and Export prepare Mermaid diagrams much faster,** and tell you when a diagram had to be printed as code.
- Showing a sidebar in a narrow window makes the window wider, so the text keeps its readable width.

### Fixed
- **Print and PDF no longer lose text:** wrapped table cells print every line, and wrapped lines in quotes, alerts and code blocks are no longer printed white or grey.
- **File ▸ Print draws Mermaid diagrams** (it printed their source).
- A printed list item that wraps continues under its own text, not at the margin.
- Long tables in Print and PDF break between rows and repeat their header row; a block taller than a page is cut between lines, never through one.
- With a chosen body font, Print and PDF keep the window's line height; printed headings keep descenders and accents with fonts such as Hiragino Sans.
- **`<br>` breaks the line** in every kind of text, table cells included. A hard line break (two spaces or a backslash) behaves the same everywhere: in quotes and alerts, in search, in copied text.
- **Under a list item,** quotes, alerts, tables, pictures, formulas, diagrams and rules start at the item's text (they started at the margin), and a paragraph or code block written after a nested list stays in its item.
- Empty list items draw their marker; a list marker right after another (`- - x`) is a nested list; a paragraph written with one to three leading spaces is drawn at the margin.
- **Right-to-left list items and footnotes** (Hebrew, Arabic) keep their marker and read right to left after it, the same in the window and on paper.
- A long footnote lines up under its own text; footnotes keep emphasis, bold and code.
- A `$$` line inside a quoted paragraph is a display formula; a table in a quote is never taken for a heading; a line end inside a code span stays code.
- A link definition whose title or address is on the next line is read whole; an HTML block right under a paragraph starts on its own.
- A wrapped inline code span paints its background behind its own text only; task items are no longer taller than plain items.
- Emphasis is drawn slanted with body fonts that have no italic style (Hiragino Sans, PingFang SC).
- Code comments are coloured correctly after JavaScript regular expressions, in shell heredocs and for `#` in SQL and Makefiles.
- Selections, code spans and search highlights meet without hairlines, also beside accents, ligatures and right-to-left text.
- **Characters typed directly in a formula are drawn:** `12×4=48` showed as `124=48`; ≤, ≥, →, Greek letters and letters with accents (x̂, v⃗) too.
- The underline of a formula used as link text keeps clear of the formula's own strokes, in the window and in print.
- **A crash:** a formula with an empty colour group inside `\left…\right` (for example `\left(\color{red}{}\right)`) closed QuickMD.
- Very short formulas (`$\ldots$`, `$.$`) are drawn; a formula nested thousands of levels deep shows its source instead of freezing QuickMD.
- Documents with many formulas resize much faster.
- **Clear Menu and "Clear list" stay cleared** after a relaunch, and a document removed from the sidebar list stays removed.
- **A closed document gives its memory back.**
- App Store build: a saved Open Folder whose access went stale is remembered again when you choose the folder.

## [1.16.0] - 2026-11-17

Open a folder and read its Markdown files from the sidebar; numbered lists count up from their first number.

### Added
- **Open Folder** (File ▸ Open Folder…, ⇧⌘O): the Documents sidebar lists the Markdown files of a folder, subfolders included, above your recent documents. A click opens the file in a tab. The folder stays until you close it. Thanks to @aginanjar for the suggestion (#62).

### Fixed
- **Numbered lists count up from their first number:** `1.` `1.` `1.` is shown as 1, 2, 3, and a list that starts with `5.` goes on with 6, whatever numbers follow in the source. Switching between `1.` and `1)` starts a new list. Thanks to @jmataraz for the report (#61).
- A formula used as link text is drawn in the link's colour and underlined (in print/PDF: in the link's colour).
- A line of three or more `*`, `-` or `_` with spaces between them (`* * *`) is a horizontal rule.
- A recent document that cannot be opened says so instead of doing nothing.
- **File ▸ Open Recent is back:** on macOS 27 the menu showed an empty grey item in its place.

## [1.15.1] - 2026-11-15

Formulas: no more repeated characters inside brackets, a crash on a malformed formula, signs and spaces as LaTeX sets them.

### Fixed
- **A crash on a malformed formula:** a row break right after `^` or `_` inside `aligned`, `matrix` or `cases` (for example `b^\\`) closed QuickMD.
- **Formulas inside brackets repeated characters:** in `cases`, `pmatrix`, `bmatrix` and anything between `\left` and `\right`, `20` was drawn as `200` and `2x` as `2xx`. Thanks to @ilmarmors for the report (#59).
- The limits of a sum, product or integral inside `\left…\right` are drawn again.
- A minus or plus sign at the start of a matrix or `cases` cell, or right after `\displaystyle` or a space command, sits against its number instead of being spaced like a subtraction.
- Space commands have their own widths: `\quad`, `\qquad`, `\;` and `\!` were all drawn as narrow as `\,`.

## [1.15.0] - 2026-11-11

Edit side by side, separate windows, tables on macOS 27.2, a redrawn icon, and many documents shown more faithfully.

### Added
- **Edit side by side** (⌥⇧⌘E, or Option-click the Edit button): the editor and the rendered document next to each other. The rendered side follows what you type; only Save writes the file. Thanks to @shmuelzon (#55).
- **Separate windows:** Settings ▸ General ▸ "Open documents in separate windows" gives every document its own window instead of a tab. Thanks to @atorresg (#57).
- **Formulas** are typeset in quotes, alerts, table cells and headings, on screen and in print/PDF. A formula inside a link is part of the link.
- **Rows of images:** a paragraph made only of images (badges one per line, several images on a line) is drawn as a row that wraps with the window, without captions. An image that is a link opens its link when clicked; hover a large one for the enlarge button.
- **Code inside list items**, indented or fenced, is shown as code under the item's text, and a second paragraph of an item lines up with it. Numbering continues after them.
- **Footnotes** are numbered in the order they are first cited and can run over several lines and paragraphs. A footnote that is never cited is no longer listed.
- E-mail addresses, `www.` addresses and `<https://…>` become links.

### Changed
- **New app icon:** the same page and Markdown mark, redrawn to be clear at small sizes.

### Fixed
- **Tables on macOS 27.2:** the lines under the header and between rows are drawn again (#56).
- **Links to apps, scripts and installers ask before opening them.** A link to a file that does not exist says so.
- Mac App Store version: QuickMD asks for access to a folder once, the document's folder covers its subfolders, and a link to a local file asks for access instead of doing nothing.
- Bold, italic and strikethrough follow Markdown's rules in rare cases: underscores inside words, nested and overlapping markers, `~single~` strikethrough. Inside bold or italic text, and in headings, inline code stays monospaced, footnote numbers keep their size, and bold and italic combine.
- Links: a title with parentheses, a link inside a link, brackets inside code in a link's text. A period or bracket after a bare URL is no longer part of the link.
- Formulas:
  - text such as `$HOME/$USER` or `$5-$10` is no longer read as a formula, and `$…$` inside inline code stays code;
  - a formula directly followed by a letter or digit is text (`$n$th`; write `$n$-th`), except formulas that can only be LaTeX (`H$_2$O`, `10$^{-3}$m`, `2$\times$3`);
  - `*`, `_` and brackets inside a formula no longer turn into italics or links (`$f^*$ and $g^*$`);
  - `$$x$$` inside a sentence is a formula, and a line that starts with it no longer swallows the lines below;
  - a formula too wide for its place is scaled down or shows its source.
- Code blocks marked `text` or `plaintext` are no longer coloured as source code.
- A link, or a selection, in a paragraph could stop responding after the paragraph was scrolled out of view and back.
- Scrolling while a Find Next jump is under way stops the jump at once.
- A line break inside a numbered item no longer turns the next item into plain text.
- A horizontal rule and the line above the footnotes no longer wrap in a narrow window.

## [1.14.4] - 2026-11-05

Comfortable spacing, done properly, and Markdown that reads like it does on GitHub.

### Changed
- **Spacing:** one consistent rhythm between every kind of block. Headings get clear space above and stay close to their own text; paragraphs, lists, quotes, tables, code and diagrams are evenly spaced, with or without blank lines in the source. This replaces the cramped spacing of 1.14.3. PDF export follows the same rhythm and keeps a heading on the page with its text.
- **Reading Mode:** the column grows with zoom, so a line holds the same amount of text at any size (720 pt at 100%). The heading copy buttons are hidden there.

### Fixed
- Read as on GitHub:
  - character references such as `&amp;`, `&copy;` and `&nbsp;` show as characters, also in link addresses;
  - formatting inside link text (`[**Docs**](...)`, ``[`code`](...)``) renders;
  - a linked image that stands alone in its paragraph (a README logo or a single badge) shows the picture;
  - reference links and footnotes work inside quotes, alerts and table cells;
  - a quote wrapped over several lines without `>` on each line stays one quote;
  - an alert marker with nothing under it (`> [!NOTE]` alone) is a plain quote;
  - `1)` lists, a year like `1984.` inside a paragraph, a heading underlined over several lines, `\$5` amounts, and link definitions inside code;
  - a fenced code block indented under a list step is no longer drawn shifted right.
- Formulas keep their LaTeX escapes (`$50\%$`), and a formula that cannot be drawn shows its source.
- Zoom and Reading Mode keep your reading position exactly; images and diagrams keep their size once shown, and a diagram no longer flashes empty when it scrolls back into view.
- Search centres the match inside a tall table, code block or quote.
- A link to a section of another document (`other.md#section`) scrolls to that section.
- A file that cannot be read says so, instead of reporting it as missing.
- Settings reopens on the tab you used last.
- Faster copy and search in documents with many headings; long quotes no longer slow down scrolling and search.

## [1.14.3] - 2026-11-04

Two rendering fixes.

### Fixed
- A blank line under a heading, or after a paragraph or list before the next heading, no longer shows as an extra empty line. A document looks the same with or without it, as on GitHub.
- A display formula that cannot be typeset (for example one with `\not\le`) shows its LaTeX source as a code block instead of an empty space. Formulas that typeset look as before.

### Changed
- Mac App Store version: QuickMD may ask for a rating with the standard macOS prompt, at most once per version and no more than every four months. It asks only after documents were opened on at least three different days over a week or more, after a minute of reading, and never while you edit or right after the Mac sat idle. The count stays on your Mac.

## [1.14.2] - 2026-11-04

Front matter you can read at a glance.

### Changed
- **Front matter as a table:** the YAML block at the top of a note (title, tags, dates, as in Obsidian, Jekyll or Hugo) now shows as a table of its fields, names on the left and values on the right; a list reads `work, review`. Front matter that cannot be shown faithfully this way (nested fields, multi-line text, comments) stays a code block, as before. Search, selection, copy and PDF export work as in any table. Suggested by a supporter.

## [1.14.1] - 2026-11-04

A default zoom level, a title bar that matches your theme, and a few fixes. Thanks to [@jb614](https://github.com/jb614) (#48)!

### Added
- **Default zoom** in Settings ▸ Fonts (90% to 200%): every document opens at that size. ⌘+ and ⌘− still zoom one window, and ⌘0 (View ▸ Actual Size, or the zoom pill) goes back to the default. A window still at the default follows a change of the setting; one you zoomed keeps its size. Print and PDF export stay at 100%. Asked for by [@jb614](https://github.com/jb614) (#48).

### Fixed
- A light theme on a dark Mac, or a dark theme on a light one: the window title, the window buttons and the top-right buttons now match the theme. They followed the system appearance and could be white on white or black on black.
- Search counts what quotes, alerts, headings and formulas show: a term found only in Markdown markup, a link address or a formula's LaTeX is no longer counted without being highlighted, and ⌘G steps through the highlighted matches in order (tables got the same fix in 1.13).
- Search results stay current when the document is redrawn with the find bar open (reload, zoom, theme or font change), and the document does not move.
- PDF export and print: table headers are semibold, as on screen.

## [1.14.0] - 2026-10-29

Links to headings, a Contents sidebar as deep as you want it, and tables that keep an escaped pipe. Thanks to [@rinh](https://github.com/rinh) (#44) and [@SteveHigham](https://github.com/SteveHigham) (#42, #43)!

### Added
- **Links to headings in the same document** (`[Install](#install)`) scroll to that heading, so a hand-written table of contents works. Headings get the ids GitHub gives them; a link written as the heading text (`#Install Guide`) or to the file itself (`README.md#install`) works too. Before, such a link tried to open the document's folder instead (in Finder, or with a permission error in the Mac App Store version). Asked for by [@SteveHigham](https://github.com/SteveHigham) (#43).
- **How deep the Contents sidebar goes:** All Headings, or up to H2, H3 or H4. Right-click the sidebar, or Settings ▸ General; both change the same setting. Copying a section still ends at the next heading, shown or not. Asked for by [@SteveHigham](https://github.com/SteveHigham) (#42).

### Fixed
- Tables: an escaped pipe (`\|`) no longer splits a cell. It shows as a literal `|`, inside inline code too (`` `--part 1\|2` `` reads `--part 1|2`), as GitHub renders it; before, the row gained a column and the code span broke apart. Contributed by [@rinh](https://github.com/rinh) (#44).
- A closing sequence of `#` after a heading (`## Install ##`) is no longer shown as part of the heading, as in CommonMark and on GitHub.

## [1.13.0] - 2026-10-22

Tables you can select, reload on demand, and tabs that behave in full screen. Thanks to [@sporto](https://github.com/sporto) (#33), [@rinh](https://github.com/rinh) (#37) and [@onemannoplan](https://github.com/onemannoplan) (#36)!

### Added
- **Reload** (⌘R, View ▸ Reload, or the ↻ button in the top-right cluster): re-reads the document from disk now and restarts the file watcher, for the times auto-reload does not notice a change (some network volumes and editors' save strategies). A toast says whether anything changed, or that the file could not be read; a file that is gone shows the "File no longer exists" banner, which clears by itself when the file comes back. Off while Source Edit shows, where the editor already follows the disk. Contributed by [@rinh](https://github.com/rinh) (#37).
- **Select text inside tables:** a word, a whole cell (triple-click) or any range of cells, starting or ending anywhere in the document. A selection inside one cell copies as plain text, across cells as tab-separated values; a whole table copies exactly as before. Asked for by [@sporto](https://github.com/sporto) (#33).

### Changed
- Table headers are semibold, so the first row reads as a header in light themes too. The table view always asked for it, but the cells' own font won and headers drew in the regular weight.
- Search inside tables counts what the table shows: a term that appears only in Markdown markup or in a link's address is no longer counted (it was counted but never highlighted), and stepping with ⌘G follows the cells in reading order.

### Fixed
- Full screen and Split View: opening another file adds a tab in place. Before, the tab group moved to a full-screen Space of its own, leaving the Split View broken, half the screen black and no menu bar. A full-screen window size is also no longer remembered as the size for new windows. Contributed by [@onemannoplan](https://github.com/onemannoplan) (#36).
- The Support pill (GitHub build) no longer keeps a blue focus ring after a click when keyboard navigation is on in System Settings.
- Search highlights no longer shift after letters that change length when lowercased (such as the Turkish dotted capital İ).
- A heading's copy-section button sits right after the heading text again, as before 1.11 (it had moved to the far right of the column), and shows the arrow cursor.

## [1.12.0] - 2026-10-05

Source Edit: QuickMD stays a viewer first, but you can now fix the Markdown you are reading without leaving the window. Asked for by [@KillSwitchSIG](https://github.com/KillSwitchSIG) (#31) and [@vinaymve](https://github.com/vinaymve) (#34).

### Added
- **Source Edit** (⌥⌘E, the pencil button, or File ▸ Edit Source): the window switches to the raw Markdown at the line you are reading; a word selected in the rendered view is already selected in the source. ⌘S saves, Esc (or Done) returns to the rendered view at the place you edited.
- Saves are byte-faithful: the file keeps its encoding (UTF-8, UTF-8 with BOM, UTF-16, ISO Latin 1), its line endings, permissions, Finder tags, creation date and symlinks — only what you typed changes. A file with mixed line endings is unified to its dominant style, and QuickMD says so. A read-only file is not edited.
- Unsaved text is never lost silently: closing the tab, the window or the app asks Save / Don't Save / Cancel, and the close button shows the edited dot.
- If another application changes the file while you edit, QuickMD does not choose for you: with no unsaved changes the editor follows the disk; otherwise a banner offers Keep My Version or Load Disk Version (undoable), and Save asks before replacing the other change.
- In the editor: undo and redo, the system find and replace bar (⌘F, ⌘G), indentation kept on Return, Tab / ⇧Tab to indent and outdent, a light syntax tint for headings, code blocks and quotes (documents up to about 100 KB), zoom and Reading Mode. Smart quotes, smart dashes and autocorrect are off.

### Changed
- The pencil button now starts Source Edit. Open in External Editor stays on ⌘E and in the File menu.
- Documents larger than 2 MB are not edited in place (QuickMD says so; ⌘E still opens them in your editor).

### Fixed
- Auto-reload recovers when a file that disappeared comes back at the same path (git checkout, stash pop). Before, the tab stayed on "File no longer exists" until the document was reopened.

## [1.11.0] - 2026-10-01

Selection, images and the editor handoff, shaped by your reports: text can now be selected and copied across the whole document ([@ssstraub](https://github.com/ssstraub), #33), embedded and HTML images render ([@filmo](https://github.com/filmo), #32), and ⌘E opens your editor right where you are reading (an answer to [@KillSwitchSIG](https://github.com/KillSwitchSIG)'s #31). Thank you!

### Added
- Select text across the whole document: drag from one block into the next (paragraphs, headings, lists, quotes, alerts, code, tables and graphics), with autoscroll at the window edge; Shift-click extends, double- and triple-click select a word or a paragraph, ⌘A selects everything and ⌘C copies exactly what is highlighted. Copies are clean plain text plus formatted text without theme colours (no white text pasted from a dark theme), tables as tab-separated values, math as LaTeX. The highlight survives scrolling and window resizes. Reported by [@ssstraub](https://github.com/ssstraub) (#33).
- Headings can be selected and copied like any other text.
- Every copy (⌘C, Copy Markdown, Copy section, the code-block button) shows a small toast with the number of characters and words copied.
- Settings → General (new first tab): "Copy selected text automatically", off by default.
- Embedded images: `data:` URIs (base64 PNG, JPEG and the other formats macOS decodes, plus SVG, base64 or percent-encoded) render like any other image, on screen and in PDF. Reported by [@filmo](https://github.com/filmo) (#32).
- HTML images: lines made of `<img>` tags, optionally wrapped in `<p align="center">`, `<div>`, `<a>` or `<picture>` (the GitHub README idiom), render as images; `width="120"` and `width="50%"` are honoured, `alt` becomes the caption. Wrapper-only lines no longer show as literal tags, and a `<br>` line inside a paragraph is a line break. Other HTML stays text, and nothing goes through a web view.
- ⌘E (and the pencil button) opens the document at the line you are reading — the top of the view, or the start of the selection — in Visual Studio Code, VS Code Insiders, BBEdit, TextMate and Nova (editors whose URL schemes accept a line number). Other editors open the file as before.
- Reference-style images (`![alt][ref]`, `![alt][]`, `![alt]`) as blocks and inline.

### Fixed
- An image whose source could not be shown printed its whole URL — megabytes of base64 for an embedded image. Placeholders now show the alt text or a short label, never the data (#32).
- `![a](x.png) ![b](y.png)` on one line became a single broken image; it is now two images.
- Image and link destinations follow CommonMark: titles (`"…"`, `'…'`, `(…)`) are no longer part of the URL, `<path with spaces>` and `%20` work, and a file name with spaces (`Screenshot 2026-10-01 at 10.00.00.png`) still loads.
- Link-wrapped badges (`[![badge](img)](link)`) no longer break into stray text; the placeholder carries the outer link.
- Clicking an inline embedded image no longer opens a confirmation dialog containing its whole data.
- Images are shown at their own width × zoom, capped by the column, so small icons and badges are no longer blown up and blurred; large images are unchanged.
- PDF/print: images referenced by a relative path now appear (they always printed as a placeholder); embedded images print too.
- Remote images are downsampled and cached (no re-download when scrolling back), and remote SVGs such as shields.io badges render.
- Selection inside a block could disappear after scrolling away and back, or right after a code block finished highlighting; clicking between blocks left Copy disabled; ⌘A selected a single block.
- The external-editor toast named the app's bundle file ("Visual Studio Code.app") when Finder shows all extensions.
- Homebrew: the cask drops the deprecated `url verified:` parameter, which made every `brew` command warn. Contributed by [@donbeave](https://github.com/donbeave) (tap #4).

## [1.10.0] - 2026-09-10

A community release with a native-layout cleanup: graphics now follow the document zoom and open in a window-filling preview (issue #28 and PR #29 by [@arvearve](https://github.com/arvearve)), ordered lists share one text edge (PR #27 by [@rosekanari](https://github.com/rosekanari)), fenced ```svg blocks render natively (suggested in #30), and the 1.8.0 layout fallback is gone. Thank you!

### Added
- Fenced ```svg blocks render as images, decoded natively by macOS (no WebKit, no bundled libraries; scripts inside the markup are ignored). They scale with the document zoom at their declared size, never wider than the column, open in the window-filling preview on click, and print / export to PDF as vector images. Markup that does not decode shows a notice on screen and the source as a code block in PDF. Suggested by [@arvearve](https://github.com/arvearve) in #30.
- Click an image or a Mermaid diagram to open it in a window-filling preview (Escape or Done to return; the diagram preview keeps its pinch and button zoom). Contributed by [@arvearve](https://github.com/arvearve) (#28, #29).

### Fixed
- Images, image captions and Mermaid diagrams now scale with the document text (⌘+ / ⌘−), keeping their aspect ratio and staying inside the column; a graphic fitted to a narrow window also shrinks when the text gets smaller. Contributed by [@arvearve](https://github.com/arvearve) (#28, #29).
- Mermaid: a diagram that first rendered below the fold could be cached with blank space under it and then keep an oversized row; snapshots are now taken only once the web view's frame matches the reported height.
- Ordered lists: the items of one list now share a single text edge. Markers are right-aligned under the widest one of the list ("9." under "10."), measured in the body font, so the item text starts at the same x on the first line and on wrapped lines alike; blank lines and nested content between items no longer split the list. Contributed by [@rosekanari](https://github.com/rosekanari) (#27), with a follow-up for the first-line alignment.

### Removed
- The 1.8.0 layout fallback (`defaults write pl.falami.studio.QuickMD QMDLegacyBlockLayout -bool YES`) kept for one release after the 1.9.0 native layout. The virtualized list is now the only document host; the key is ignored.

## [1.9.1] - 2026-08-28

A small community release: in-panel collapse controls for both sidebars and a tidier View menu, contributed by [@Coriou](https://github.com/Coriou) (#21, #22, #23), plus the Homebrew cask fix reported and fixed by [@robin-moser](https://github.com/robin-moser) (#25, #26) and [@GregOriol](https://github.com/GregOriol) (tap #2). Thank you!

### Changed
- Table of Contents and Recent Documents moved from the Edit menu to View, next to Zoom and Reading Mode (shortcuts unchanged). Contributed by [@Coriou](https://github.com/Coriou) (#23).

### Fixed
- Recent Documents sidebar had no in-panel way to close it; the Documents header now has a collapse control (⇧⌘D still toggles). Contributed by [@Coriou](https://github.com/Coriou) (#21).
- Table of Contents sidebar had no in-panel way to close it; the Contents header now has a collapse control (⇧⌘T still toggles). Contributed by [@Coriou](https://github.com/Coriou) (#22).
- Homebrew: the cask used the deprecated `depends_on macos: ">= :ventura"` form, which Homebrew is turning into an error; now `depends_on macos: :ventura`. Reported and fixed by [@robin-moser](https://github.com/robin-moser) (#25, #26) and [@GregOriol](https://github.com/GregOriol) (tap #2).

## [1.9.0] - 2026-08-17

A "native layout" release: the document body was rebuilt on an AppKit-backed virtualized list with exact, pre-measured heights, which retires the last SwiftUI lazy-stack estimation and makes scrolling, jumping and reading-position preservation exact for every document size. On top of that: Reading Mode, definition lists, a zoom indicator, typeset math in PDF/print, and the hover-pill fix contributed by [@Coriou](https://github.com/Coriou) (#20). Thank you!

### Changed
- **Document layout rebuilt on a native virtualized list:** The document body is now an AppKit table of blocks with exact, pre-measured heights (text, quotes, alerts and code are measured off the main thread with the same TextKit layout the views use; headings, tables, math, images and diagrams settle once when they appear). Every document size takes the same path — no more lazy-stack size estimation for large files — so wheel scrolling can no longer live-lock, Table of Contents and search jumps land exactly, and the reading position is preserved across zoom, theme changes, window/sidebar resizes and auto-reload. The 1.8.0 layout remains available for one release via `defaults write pl.falami.studio.QuickMD QMDLegacyBlockLayout -bool YES`.
- **Edit / Copy pills:** hovering the top-right pills no longer shoves the neighbouring pill out from under the pointer — a pill expands when the pointer touches it and every touched pill stays open until the pointer leaves the group. Contributed by [@Coriou](https://github.com/Coriou) (#20).

### Added
- **Reading mode (⌘⇧R):** hides both sidebars and the hover pills and centres the document in a 720 pt column with generous margins; ⌘F, zoom, Table of Contents jumps and PDF export keep working; `Esc` (or ⌘⇧R again) brings everything back exactly as it was. Per window.
- **Definition lists:** `Term` followed by `: definition` lines (PHP Markdown Extra / Pandoc `:` syntax) render as a semibold term with its definitions indented and hanging under their own text; several terms can share definitions, a term can have several (also loose) definitions, wrapped and hard-broken definitions stay indented. Searchable, printable, zoom-aware.
- **Zoom indicator:** ⌘+ / ⌘− / ⌘0 announce the new level ("Zoom 120%"), and while a document is zoomed a small "120%" pill sits next to Edit / Copy — hover shows "Reset zoom", click returns to 100%.
- Table of Contents entries highlight on hover, matching the Recent Documents sidebar.
- The Export as PDF panel suggests the document's file name instead of "document.pdf".

### Fixed
- **Math in PDF and print:** display math (`$$…$$`) exported as a yellow placeholder and inline `$…$` as raw source since the vector PDF export (1.7.0). Both now render as typeset math — display math centred, inline math sitting on the text baseline.
- Blank lines between two blockquotes (or any two non-text blocks) no longer render as an empty ~42 pt text block.
- Support pill (GitHub build) keeps its dimmed idle state after the pill refactor.

## [1.8.0] - 2026-08-15

### Added
- **Custom Fonts:** Settings (⌘,) gains a **Fonts** tab — pick any installed font family for body text and another for code (JetBrains Mono, Fira Code, a serif for long reads…). The choice applies to every open document, print and PDF export; font size and ⌘+/⌘− zoom are unaffected, and the app's own controls keep the system font. Custom themes can carry their own typography with two new optional keys, `bodyFontFamily` and `codeFontFamily`, which take precedence over the Settings choice; a family that isn't installed is reported in the theme picker and falls back to the system font, so the theme still loads. Requested by [@cloud-on-prem](https://github.com/cloud-on-prem) (#18).

### Fixed
- **Freeze while scrolling:** Scrolling a document up and down with the mouse wheel could lock the window at 100 % CPU (an endless SwiftUI layout loop in the lazy block list, present since 1.6.0 but rare). Documents up to 256 KB now lay out eagerly, block heights are measured synchronously instead of being fed back through view state, and blockquote bars no longer sit in a stack that re-negotiates the text width — verified with an automated wheel-scroll harness across every test document.

### Changed
- **Soft Line Breaks (behavior change):** A single newline inside a paragraph now renders as a space, as CommonMark and GitHub do, instead of a visible line break — documents written one sentence per line read as flowing paragraphs, and wrapped list-item text stays inside the item with its hanging indent. Hard breaks still work: end the line with two spaces or a backslash. Headings, rules and blank lines never join. Applies to paragraphs, blockquotes and alerts, on screen and in PDF/print alike. Contributed by [@shmuelzon](https://github.com/shmuelzon) (#19).

## [1.7.0] - 2026-07-27

A community release: two features and two fixes in this version arrived as pull requests from [@shmuelzon](https://github.com/shmuelzon), and the vector PDF upgrade plus the window-size suggestion came from [@weiykong](https://github.com/weiykong). Thank you both!

### Added
- **Zoom (⌘+ / ⌘- / ⌘0):** Scale the rendered document per window from the View menu — headings, body text, tables, code blocks, math and footnotes all follow, search highlighting included. Every document opens at 100%; zooming one tab leaves the others alone. Contributed by @shmuelzon (#15).
- **GitHub-Flavored Alerts:** `> [!NOTE]`, `> [!TIP]`, `> [!IMPORTANT]`, `> [!WARNING]` and `> [!CAUTION]` render as native callouts — icon, accent title, colored bar and tinted background in GitHub's palette — with full text selection, search, zoom and PDF support. Regular blockquotes, unknown markers and nested quotes are untouched.
- **Mermaid Diagrams in PDF Export:** Exported PDFs now embed rendered diagrams as images instead of falling back to code blocks. Diagrams already shown in the window export instantly; the rest render in the background during export. A diagram that fails to render keeps the readable code-block fallback.
- **Remember Window Size:** New document windows open at the size you last used instead of a fixed 800×600 (clamped to the screen; tabs keep adopting their host window's frame). Suggested by @weiykong (#13).

### Changed
- **Vector PDF Export:** PDF export draws real vector text instead of rasterized images — sharp at any zoom, fully selectable and searchable, with embedded font subsets, and smaller files. Pagination and the slicing of blocks taller than one page are preserved. Contributed by @weiykong (#14).

### Fixed
- **Headerless Tables:** Tables with an all-empty header row (`| | |` — the definition-list idiom) vanished entirely; the separator row now defines the column count and the empty header band is skipped. Contributed by @shmuelzon (#16).
- **List Indentation:** List items now sit in a proper gutter and wrapped lines hang under the item text instead of falling back to the bullet's margin. Wider markers ("10.") hang correspondingly further, nesting works for both 2-space and 4-space documents, and the indents follow the zoom level. Contributed by @shmuelzon (#17).

## [1.6.0] - 2026-06-12

### Added
- **File Auto-Reload:** QuickMD now watches every open document and reloads it automatically when the file changes on disk — edit in your editor, save, and the preview is instantly current. Handles atomic saves (VS Code, Zed, Sublime, vim) and debounces rapid writes. If the file is moved or deleted, a banner appears instead of a stale view. **Tip:** enable auto-save in your editor (e.g. VS Code `Files: Auto Save → afterDelay`) and QuickMD becomes a practical live preview.
- **Open in External Editor (⌘E):** One-click handoff of the current document to your editor — toolbar pencil button or File → Open in External Editor. Settings (⌘,) gains an Editor tab that auto-detects installed editors (VS Code, Cursor, Sublime Text, Zed, Typora, Obsidian, Nova, BBEdit, MacDown, iA Writer), with System Default and any-app fallback. Never bounces back into QuickMD.
- **Copy Button on Code Blocks:** Hover any code block and click the copy button — the single most common action on documentation code.
- **Mermaid Diagram Zoom:** Hover a diagram and click the zoom button to open it in a resizable viewer with pinch-to-zoom and zoom buttons (requested in #12).

### Performance
- **Large Documents Open Instantly (Issues #10, #11):** Text, blockquote and footnote blocks now render through native `NSTextView` (like code blocks since 1.5.0), which removes the last SwiftUI text-selection overlay from the document layout — the main view is lazily rendered again. Verified on an 11,700-line document: no main-thread freeze on open, 0 SelectionOverlay frames during fast scroll, ~92 MB memory after open (the v1.3.3-era pathology peaked at 890 MB). Inline `$...$` math renders via native text attachments; text selection inside paragraphs, quotes and code is native AppKit selection.
- **No Diagram Flicker While Scrolling:** Rendered Mermaid diagrams are snapshotted; scrolling back to one shows it instantly instead of re-running the web renderer.

### Security
- **Mermaid Diagram Hardening:** Diagram source now reaches the rendering WebView as JSON-encoded data via `evaluateJavaScript` instead of being concatenated into the page HTML. A crafted code block containing `</script>` could previously inject arbitrary markup into the diagram view; it is now inert data.
- **Custom URL Scheme Confirmation:** Links using non-web schemes (`shortcuts:`, `ssh:`, `vnc:`, …) now show a confirmation dialog before handing control to another application. Web (`http`/`https`/`mailto`) and file links open as before.

### Fixed
- **Windows Line Endings (CRLF):** Files saved with CRLF or classic-Mac CR line endings now parse identically to LF files. Previously a stray `\r` broke single-line `$$math$$` detection (swallowing the rest of the document) and silently killed Mermaid rendering.
- **Setext H2 Headings:** Text underlined with `---` now renders as a level-2 heading per CommonMark. The branch existed but was unreachable due to a redundant table-separator guard.
- **Section Copy Accuracy:** "Copy section" boundaries now come from parser-assigned source lines. Previously a re-scan of the raw text counted `#` comment lines inside fenced code blocks as headings and could copy the wrong section (or nothing).
- **PDF Export Clipping:** Blocks taller than one page (long code blocks) are sliced across pages instead of being silently cut off.
- **Check for Updates Feedback:** The menu item now shows a transient "You're up to date" / "check failed" state instead of appearing to do nothing.
- **Custom Theme Validation:** Theme JSON with an invalid hex color (or a name colliding with a built-in theme) is rejected with a clear error in Settings instead of silently rendering black.

### Added
- **YAML Frontmatter:** Documents starting with a `---` fence (Jekyll/Hugo/Obsidian convention) render the frontmatter as a neutral `yaml` code block.
- **Encoding Fallbacks:** Non-UTF-8 files now fall back to UTF-16 (BOM-detected), then Latin-1, instead of failing to open.
- **Unit Test Suite & CI:** 65 automated tests covering the parser, renderer, search, section copy, document decoding, and theme validation; GitHub Actions builds (incl. the App Store flavor) and runs tests on every push/PR.

### Changed
- **Faster Search on Large Documents:** Match computation moved off the main thread (with stale-result dropping), so typing in the find bar no longer hitches on 10K-line documents.
- **Faster Open for Code-Heavy Documents:** Syntax highlighting is computed in the background per code block; blocks show plain monospaced text for a moment instead of blocking the first paint.

## [1.5.0] - 2026-05-05

### Added
- **Custom Themes from Disk:** Drop your own theme JSON into `~/Library/Application Support/QuickMD/Themes/` and it appears under a **Custom** section in the picker. Live reload — no app restart. Settings panel adds **Import Theme…** (sandbox-safe NSOpenPanel), **Open Themes Folder**, and **Reload** buttons. See `docs/themes/` for the schema and starter palettes (Issue #9, requested by @cameronsjo).
- **Recent Documents Sidebar:** Optional left sidebar listing every document opened in this session. Click a row to re-open. Drag the right edge to resize (160–500pt, persisted). Hover a row to remove it; **trash** icon clears the list. Toggle via menu **Edit → Recent Documents (⇧⌘D)** or the floating sidebar button. Originally contributed by [@COSMAX-JYP](https://github.com/COSMAX-JYP/quickmd) and refined for QuickMD.

### Changed
- **Code Block Rendering — NSTextView:** Code blocks now render through `NSTextView` (via `NSViewRepresentable`) instead of SwiftUI `Text(AttributedString)`. Native macOS line layout, native selection with auto-scroll-during-drag, and zero risk of the box-drawing-Unicode SwiftUI bug that previously required eager `VStack` rendering.
- **Large Document Optimizations:** Long bullet/link lists are chunked at blank-line boundaries (≤30 lines per block) and per-text-block metadata is precomputed during background parsing, reducing open and resize cost on large documents (Issue #10, reported by @cameronsjo). *Correction (2026-06-12): this entry previously claimed the layout "switched back to `LazyVStack`" and that 10K-line files "open instantly" — that change was attempted, hit a second SwiftUI issue, and was reverted before release. The layout remains eager pending a full NSTextView migration; Issue #10 stays open.*
- **Search Debounce:** A 150 ms debounce on search input avoids redundant per-keystroke recomputes when typing fast in the find bar; the empty-string clear remains instant.

### Fixed
- **Theme Switch Cost on Code-Heavy Documents:** Code block highlighting is cached per (theme, code) pair with identity short-circuiting in `updateNSView`, so switching themes no longer recomputes every code block from scratch.

## [1.4.1] - 2026-04-03

### Added
- **Inline Math:** Single-dollar `$...$` expressions now render as TeX-quality graphics inline with paragraph text — fractions, integrals, superscripts all render within a sentence.
- **Footnotes:** `[^id]` references render as superscript numbers with definitions listed at the end of the document.
- **Homebrew Cask:** Added `quickmd.rb` formula for `brew install --cask quickmd`.

## [1.4.0] - 2026-04-03

### Added
- **LaTeX Math Rendering:** Display math blocks (`$$...$$`) are now rendered with TeX-quality typography via vendored SwiftMath library. Supports fractions, integrals, matrices, sums, and all standard LaTeX math notation.
- **Mermaid Diagram Rendering:** Fenced code blocks with `mermaid` language tag are now rendered as interactive diagrams — flowcharts, sequence diagrams, pie charts, class diagrams, and more. Powered by bundled Mermaid.js.

### Fixed
- **Dead App Store Link:** Updated the Mac App Store link in README to the correct app ID.

## [1.3.3] - 2026-03-25

### Added
- **Folder Access for Local Images:** QuickMD now prompts for folder access when a local image can't be loaded due to sandbox restrictions. Access is persisted via Security-Scoped Bookmarks — the prompt only appears once per folder.
- **Persistent Table of Contents:** The ToC sidebar state now persists across app launches and new documents.
- **Check for Updates:** GitHub version now shows "Check for Updates" in the Help menu, with a subtle notification when a new version is available.

### Fixed
- **Scroll Freeze on Complex Code Blocks:** Fixed a UI freeze caused by SwiftUI's `LazyVStack` repeatedly creating/destroying views containing box-drawing Unicode characters during fast scrolling.
- **Cmd+W to Close:** Restored the standard macOS Close Window shortcut that was accidentally removed by a CommandGroup override.

## [1.3.2] - 2026-02-24

### Added
- **Local Markdown Navigation:** Clicking a link to another local `.md`, `.markdown`, `.mdown`, or `.mkd` file from within a document now automatically opens the target file inside a new QuickMD window, bypassing default system editors.
- **Space Character URL Parsing:** Proper percent-encoding is now explicitly layered into the MarkdownRenderer, fixing a bug where links with spaces in their paths/titles would fail to parse or activate.

### Fixed
- **Missing File -> Open Menu:** Restored the native `File -> Open` and `File -> Open Recent` macOS menu items that were previously hidden/replaced by an empty CommandGroup.
- **Local Document Routing:** Fixed the routing layer for relative document links (`./other.md`); these are now resolved dynamically against the originating document's directory.

## [1.3.1] - 2026-02-13

### Added
- **Copy to Clipboard:** Copy entire raw markdown with `⌘⇧C` or the "Copy source" button (top-right)
- **Copy sections:** Hover-to-reveal copy icon next to each heading in the main content and ToC sidebar
- **Search highlighting in all block types:** Word-level highlighting now works inside code blocks, tables, and blockquotes (not just text and headings)
- **Per-occurrence search navigation:** Arrow keys navigate between individual word occurrences, not just blocks. Counter shows exact match count (e.g., "5/19" for 19 individual words)
- **Focused match distinction:** Current match highlighted in orange, all others in yellow

### Fixed
- **Critical performance fix:** `MarkdownBlock` converted from enum to struct with stored `let id`. SwiftUI's `LazyVStack` called the computed `id` getter thousands of times during layout — each call copied the entire enum (including `AttributedString`) and allocated a new String, causing 100% CPU hangs during scrolling
- **Search navigation performance:** Pre-computed yellow highlight cache for text blocks + dedicated `@State` for focus tracking. Arrow key clicks now recompute highlighting for only 1 block instead of all visible blocks
- **Optimized `searchHighlight`:** Replaced dictionary-based index mapping with single-pass parallel iteration — eliminates thousands of hash insertions per call

### Changed
- `MarkdownBlock` is now a struct wrapping `BlockContent` enum (stored `id` instead of computed)
- `MarkdownExport` updated for new `block.content` pattern matching
- Toast "Copied!" feedback for all copy operations (1.5s fade)

## [1.3] - 2026-02-13

### Added
- **Find & Search (D5):** `⌘F` search with match highlighting and navigation
  - SearchBar with match counter ("1/5"), `⌘G` / `⇧⌘G` next/previous, Escape to close
  - Yellow highlight on matches via AttributedString index mapping
  - `ScrollViewReader` scrolls to matched blocks
  - `NSEvent.addLocalMonitorForEvents` for macOS 13 keyboard shortcut compatibility
- **Nested blockquotes (D2):** Full blockquote support with nesting levels
  - New `.blockquote(index, content, level)` block type
  - `BlockquoteView` with left border indicator per nesting level
  - `PrintableBlockquoteView` for PDF/print export
- **Double-backtick inline code (D1):** `` ``code with ` backtick`` `` per CommonMark spec
  - Backtick count matching, leading/trailing space stripping
- **Per-block PDF export (C4):** Redesigned multi-page PDF rendering
  - Each block rendered individually via `ImageRenderer`
  - Page breaks only between blocks (no mid-block splits)
  - `MarkdownPrintableBlockView` for single-block rendering
- **Table of Contents (D4):** Sidebar with document headings (`⌘⇧T`)
  - Auto-generated from H1-H6 headings
  - Click-to-navigate with `ScrollViewReader`
  - Font size/weight scaled by heading level
  - `TableOfContentsView` with `ToCEntry` model
- **Reference-style links (D3):** Full CommonMark reference link support
  - `[text][id]`, `[text][]` (collapsed), `[text]` (shortcut) formats
  - Pre-pass parser collects `[id]: url` definitions, hides them from output
  - Case-insensitive ID matching
- **Custom color themes (D6):** 7 selectable themes via Settings (`⌘,`)
  - Auto (follows system light/dark), Solarized Light, Solarized Dark, Dracula, GitHub, Gruvbox Dark, Nord
  - `ThemePickerView` with color bar previews in Settings scene
  - `@AppStorage` persistence across app restarts
  - PDF/Print always renders in light theme (independent of selection)

### Changed
- **Background parsing:** `MarkdownBlockParser.parse()` runs on `Task.detached` to avoid UI freezes
- **MarkdownTheme** refactored from computed properties to stored `let` properties with `ThemeName` enum and static theme instances
- **MarkdownRenderer** and **MarkdownBlockParser** accept `MarkdownTheme` directly (convenience `colorScheme:` init kept for export code)
- `Color(hex:)` extension for readable theme color definitions
- Comprehensive code audit: 35 fixes across 14 files (+222/-152 LOC)
  - Sendable conformance on all value types (Swift 6 readiness)
  - FocusedValue for multi-window document context
  - Recursive inline parsing for nested bold/italic
  - Link/image parser with bracket/parenthesis depth tracking
  - Static `AppURLs` enum replacing force-unwrapped URL literals

### Fixed
- Search highlighting correctly maps String indices to AttributedString indices
- Triple-backtick in inline context renders as literal characters (not code fence)
- `⌘F` shortcut works reliably with NSEvent monitor
- Blockquote nesting level detection handles mixed `>` spacing

### Removed
- Unused `renderSetextHeader()` dead code from parser

## [1.2.1] - 2026-01-22

### Changed
- **Performance:** Cached MarkdownRenderer instance in parser (single allocation per parse)
- **Performance:** Cached syntax highlighting in CodeBlockView with smart strategy
  - Small blocks (< 500 lines): synchronous computation, zero flicker
  - Large blocks (500+ lines): async computation with graceful fallback
- **Performance:** All regex patterns now statically precompiled (9 total patterns)
- **Code Quality:** Replaced force unwrap URLs with static `AppURLs` enum constants
- **Code Quality:** Changed `@StateObject` to `@ObservedObject` for singleton TipJarManager
- **Code Quality:** Replaced `print()` with `os.Logger` in TipJarManager
- **Code Quality:** Changed computed `columnCount` to stored property in table views
- **Code Quality:** PDF export now uses cached theme instead of hardcoded colors
- **Code Quality:** Added proper error handling when PDF generation fails

### Fixed
- Remote images no longer block main thread during PDF export (graceful placeholder shown)
- MarkdownPrintableView no longer re-parses document on every body evaluation

### Security
- Zero runtime force unwraps (all URL constants validated at compile time)
- Zero synchronous network calls on main thread

## [1.2] - 2026-01-20

### Added
- Multi-page PDF export with proper pagination
- Print functionality using PDFKit
- Syntax highlighting for code blocks (Swift, Python, JavaScript, Rust, Go, etc.)

### Changed
- Performance optimizations with static regex compilation
- Theme caching for reduced allocations
- Image downsampling to 1200px for memory efficiency

## [1.1] - 2026-01-18

### Added
- Table support with column alignment (left, center, right)
- Task list support with checkboxes
- Setext-style headers (underlined with === or ---)

### Changed
- Code refactoring for better maintainability
- Fixed text alignment in tables

## [1.0] - 2026-01-15

### Added
- Initial release
- Markdown rendering with headers, lists, blockquotes
- Inline formatting: bold, italic, strikethrough, inline code
- Link and image support
- Light and dark mode support
- Tip Jar for App Store version
