# Privacy Policy for QuickMD

**Last updated: December 31, 2026**

## Overview

QuickMD is committed to protecting your privacy. This privacy policy explains how QuickMD handles your data and what information (if any) we collect.

## The Short Version

**QuickMD collects ZERO personal data. None. Nada. Nothing.**

We believe your files and data are yours and yours alone. QuickMD is a simple Markdown viewer that runs entirely on your device, offline, with no internet connection required for core functionality.

---

## Detailed Privacy Information

### Data Collection

**QuickMD does not collect, store, or transmit any personal information.**

Specifically, QuickMD does NOT collect:
- Your name, email, or contact information
- File names or file contents
- Usage statistics or analytics
- Device information
- Location data
- Cookies or tracking data

### File Access

QuickMD works with the files **you open**, and with what those files point to.

- It reads the Markdown file you open, the local images that file references, and another Markdown file when you click a link to it
- If you use File > Open Folder, it reads the names of the files and folders inside the folder you choose to list its Markdown files in the sidebar, keeps that list current while the folder is open, and remembers the folder on your Mac until you close it. A file from the list is read only when you click it.
- It writes to a file only when you ask it to: saving your changes in Source Edit writes to the document you are editing; "Save a Copy" and "Export as PDF" write where you choose
- Your settings, the list of recent documents and any custom themes you add are stored on your Mac
- To reopen a document where you stopped reading, QuickMD remembers the place in the 200 documents you read most recently: the file's path and the position in it (a line number, how far into that paragraph you were, and a short fingerprint of the text at that line, never the text itself). This stays on your Mac. "Clear Menu" and "Clear list" forget all of it; removing one document from the list forgets that document's place. A file renamed while QuickMD was not running can keep its old entry until it ages out or the list is cleared.
- When you remove a single document from the recent list, QuickMD keeps a fingerprint of its path (not the path) so that it stays removed. Opening the file again, or clearing the list, deletes the fingerprint.
- The Mac App Store version also notes on which days you open documents, so it asks for a rating at most once per version. This stays on your Mac and is never sent anywhere.
- Remote images you view may be kept in the standard macOS network cache on your Mac
- File contents are never transmitted over the internet and never uploaded to any server

### Network Access

QuickMD requests **Outgoing Network Connections** permission for the following limited purposes:

1. **Remote Images:** If your Markdown file contains images hosted on the internet (e.g., `![Image](https://example.com/image.png)`), QuickMD will fetch those images to display them, using Apple's native `URLSession` API. Images embedded in the file itself (`data:` URLs) are decoded locally and need no network.

2. **Check for Updates (GitHub / Homebrew version only):** When you choose "Check for Updates...", QuickMD asks GitHub's public API (api.github.com) for the latest release number. It does the same once a week if you turned on automatic checks: they are off until you say yes, QuickMD asks you once, and you can change it in Settings. The request says nothing about you, your Mac or your files; as with any website, GitHub sees your IP address. If a check fails, QuickMD tries again the next day at the earliest. The date of the last check and the version number it found stay on your Mac. The Mac App Store version gets updates through the App Store instead.

3. **Support Links (GitHub / Homebrew version only):** The app contains support buttons that open your browser to Buy Me a Coffee (buymeacoffee.com/bsroczynskh) or Ko-fi (ko-fi.com/quickmd). No data is transmitted - this simply opens a web page.

4. **Help Links:** The Help menu contains links to the QuickMD GitHub repository and, in the GitHub / Homebrew version, to qmd.app. Clicking these opens your browser; no data is transmitted by QuickMD.

**Printing:** When you print, macOS may ask whether QuickMD may find devices on your local network. That is the system looking for printers; QuickMD itself does not use the local network.

**QuickMD does NOT:**
- Track which images you view
- Log network requests
- Send any data to our servers (we don't have servers!)
- Use analytics services
- Use advertising networks

### Third-Party Services

QuickMD does not use any third-party services, analytics frameworks, or tracking code.

The only external interactions are:
- **GitHub** (GitHub / Homebrew version only) - asked for the latest release number when you check for updates, or once a week if you turned on automatic checks. GitHub's privacy policy applies to that request.
- **Buy Me a Coffee / Ko-fi** (optional support links) - if you click a support button, you'll be taken to buymeacoffee.com or ko-fi.com in your browser. Their privacy policies apply once you leave QuickMD.
- **Tip Jar** (Mac App Store version only, optional) - tips are processed by Apple's in-app purchase system.
- **Donation goal on qmd.app** - the website (not the app) shows a donation total. When Buy Me a Coffee or Ko-fi notify qmd.app about a donation, only the amount, currency, date and the platform's transaction ID are stored - never names, email addresses or messages.

### What QuickMD Can Access

QuickMD is distributed in two builds, and macOS limits them differently.

**Mac App Store build** - runs in the macOS App Sandbox with these permissions:

| Permission | Purpose |
|------------|---------|
| **User Selected File (Read/Write)** | To read the Markdown files you open and to save your Source Edit changes to them |
| **User Selected File (Executable)** | To save your files without the quarantine mark macOS otherwise puts on them. QuickMD saves only text and PDF files |
| **App-Scoped Bookmarks** | To remember a folder you allowed or opened, so images next to your documents keep loading, a document in it can be edited without asking again, and an opened folder's list is there next time; and to open your recent documents and the windows you had open again (read access to those files only) |
| **Outgoing Network Connections** | To fetch remote images from URLs in your Markdown files |
| **Printing** | To print and export to PDF |

It cannot read anything else unless you grant access to a folder when macOS asks.

**GitHub / Homebrew build** - signed with a Developer ID and notarized by Apple, but **not sandboxed**. It can read the files your user account can read, which lets images next to a document and linked Markdown files open without extra prompts. macOS still asks for your permission before any app reads protected folders such as Desktop, Documents or Downloads. This build also contacts GitHub when you choose "Check for Updates", and once a week if you turned on automatic checks.

Neither build accesses:
- Your contacts, calendar, or location
- Your camera, microphone, or photos
- Files other than the documents you open, what they reference, the names of the files in a folder you open, and QuickMD's own settings and themes. When you choose a new version, the GitHub / Homebrew version also looks in Homebrew's own folder to see whether Homebrew installed this copy

### Open Source

QuickMD is **fully open source**. You can review the entire codebase at:

**https://github.com/b451c/quickmd**

See for yourself—there's no analytics, no tracking, no sneaky code. Just a simple Markdown viewer.

### Changes to This Policy

If we ever change this privacy policy (e.g., if we add optional features that require data collection), we will:

1. Update the "Last updated" date at the top
2. Notify users via the GitHub repository
3. Require explicit opt-in for any new data collection

### Data Security

Since QuickMD doesn't collect data, there's no data to secure. Your Markdown files remain on your device and are processed entirely locally.

### Children's Privacy

QuickMD does not knowingly collect any information from anyone, including children under 13. Since we collect zero data, the app is safe for all ages.

### International Users

QuickMD works the same everywhere. We don't collect data from users in any country.

### Contact

If you have questions about this privacy policy, please:

- **Open an issue:** https://github.com/b451c/quickmd/issues
- **Email:** [Contact information will be added when available]

### Your Rights

You have the right to:
- Use QuickMD without providing any personal information (which is exactly how it works)
- Know what data we collect (zero)
- Request deletion of your data (there is no data to delete)

---

## Summary

| Question | Answer |
|----------|--------|
| Does QuickMD collect my data? | **No** |
| Does QuickMD use analytics? | **No** |
| Does QuickMD track me? | **No** |
| Are my files sent to a server? | **No** |
| Can QuickMD work offline? | **Yes** (except for remote images in your Markdown and update checks) |
| Is the code open source? | **Yes** - https://github.com/b451c/quickmd |

---

**QuickMD respects your privacy because we believe software should serve you, not spy on you.**

If you appreciate privacy-focused software, consider [supporting QuickMD](https://buymeacoffee.com/bsroczynskh) ☕
