# Acknowledgements

QuickMD has no package dependencies, but some of what it draws is other people's open-source work, shipped inside the app: the formula engine, its fonts and the diagram library. Thank you to their authors.

Each licence below is also bundled with the app, at the path given, inside `QuickMD.app/Contents/Resources`.

## SwiftMath

Typesets every formula, inline and display. Vendored as source, with local changes, from https://github.com/mgriebling/SwiftMath.

Copyright (c) 2023 Computer Inspirations. MIT License (below), bundled as `SwiftMath/LICENSE`.

## iosMath

SwiftMath is a Swift translation of iosMath by Kostub Deshmukh, https://github.com/kostub/iosMath, including code by 安志钢 and Markus Sähn.

Copyright (c) 2013 MathChat. MIT License (below), bundled as `mathFonts.bundle/LICENSE`.

## Mermaid

Draws `mermaid` diagrams, offline. Mermaid 11.14.0, bundled as `mermaid.min.js`, from https://mermaid.js.org.

Copyright (c) 2014 - 2022 Knut Sveidqvist. MIT License (below), bundled as `mermaid-LICENSE.txt`.

Mermaid's bundle contains code from other open-source packages, among them D3, KaTeX, Cytoscape.js, Langium, Chevrotain, dagre-d3-es, DOMPurify, Lodash, marked, js-yaml, Day.js and Rough.js, under the MIT, ISC, BSD-3-Clause and Apache-2.0 licences (DOMPurify: Apache-2.0 or MPL-2.0); KaTeX's glyph images are under the SIL Open Font License 1.1. `mermaid-THIRD-PARTY-NOTICES.txt` lists every one of those packages with its version and licence text, including the packages that one of them already carries inside its own prebuilt file, and the notices their sources carry. A few short pieces of code are credited in those sources only by a link or a reference to where they came from, with no licence named; the file lists them as the sources give them.

## Math fonts

Twelve OpenType math fonts come with SwiftMath in `mathFonts.bundle`; QuickMD draws formulas in Latin Modern Math. Each font file also carries its own copyright and licence notice.

- **Asana Math** 000.958 - Copyright (c) 2007-2019 Apostolos Syropoulos, (c) 2000 Young Ryu, (c) 1997, 1999 Claudio Beccari. SIL Open Font License 1.1.
- **Euler Math** 0.61 - Copyright (c) 1997, 2009 American Mathematical Society, (c) 2009, 2021 Khaled Hosny, (c) 2022-2024 Daniel Flipo. SIL Open Font License 1.1.
- **Fira Math** 0.3.4 - Copyright (c) 2018-2020 Xiangdong Zeng. SIL Open Font License 1.1.
- **Garamond-Math** 2022-01-03 - Copyleft (c) 2018-2022 Yuansheng Zhao and Xiangdong Zeng. SIL Open Font License 1.1.
- **KpMath** Light and Sans 0.63 - Copyright (c) 2007-2018 Christophe Caignaert, (c) 2019-2024 Daniel Flipo. SIL Open Font License 1.1.
- **Latin Modern Math** 1.959 - Copyright 2012-2014 B. Jackowski, P. Strzelczyk and P. Pianowski, on behalf of TeX users groups. GUST Font License.
- **Lete Sans Math** 0.41 - Copyright (c) 2024 Chenjing Bu, Daniel Flipo. SIL Open Font License 1.1.
- **Libertinus Math** 7.051 - Copyright 2012-2024 The Libertinus Project Authors. SIL Open Font License 1.1.
- **Noto Sans Math** 3.000 - Copyright 2022 Google LLC. SIL Open Font License 1.1.
- **TeX Gyre Termes Math** 1.543 - Copyright 2012-2014 B. Jackowski, P. Strzelczyk and P. Pianowski, on behalf of TeX users groups. GUST Font License.
- **XITS Math** 1.108 - Copyright (c) 2001-2011 the STI Pub Companies, portions (c) 1998-2003 MicroPress, Inc., (c) 1990 Elsevier, Inc., (c) 2009-2012 Khaled Hosny. STIX Font License, based on the SIL Open Font License 1.1.

The SIL Open Font License 1.1 is bundled as `mathFonts.bundle/OFL.txt` (it opens with the STIX Fonts notice of XITS Math), the GUST Font License as `mathFonts.bundle/GUST-FONT-LICENSE.txt`.

## The MIT License

The licence of SwiftMath, iosMath and Mermaid, each under its copyright line above:

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
