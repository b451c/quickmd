# Security Policy

## Reporting a vulnerability

Please report security problems privately, not in a public issue:

**[Report a vulnerability](https://github.com/b451c/quickmd/security/advisories/new)** (you need to be signed in to GitHub)

Useful to include:

- the QuickMD version, and where you installed it from (GitHub, Homebrew or the Mac App Store)
- your macOS version
- a small Markdown file or the steps that show the problem
- what an attacker could do with it

I maintain QuickMD alone and aim to reply within a week. Once a problem is confirmed, I fix it in the next release, describe it in the [CHANGELOG](QuickMD/CHANGELOG.md) and credit you there, unless you prefer to stay anonymous. Please give me time to ship the fix before you publish the details.

Crashes and bugs without a security impact are welcome as normal [issues](https://github.com/b451c/quickmd/issues).

## Supported versions

Only the latest release gets security fixes. They ship as a new version on [GitHub Releases](https://github.com/b451c/quickmd/releases/latest), in the Homebrew tap and on the Mac App Store. The App Store version can arrive later, because Apple reviews it first.

## What is in scope

QuickMD opens files that its user may not have written, so the most useful reports are about what a crafted document can do:

- running script or loading outside content in the web view that draws Mermaid diagrams
- opening another application or a link without the user's click, or without the confirmation shown for links with non-web schemes
- reading or writing files the user did not open or allow
- memory or parser problems in Markdown, LaTeX, SVG or image handling that go beyond a crash
- anything that lets someone tamper with a release or with the Homebrew cask

## Known behavior

- **Remote images are fetched when a document is shown.** The server that hosts an image can see the request, as with any web page.
- **The two builds have different limits.** The Mac App Store version runs in the macOS App Sandbox. The GitHub and Homebrew version is signed with a Developer ID and notarized by Apple, but not sandboxed, so it can read what your user account can read.

The [Privacy Policy](PRIVACY.md) lists every network connection and file permission.
