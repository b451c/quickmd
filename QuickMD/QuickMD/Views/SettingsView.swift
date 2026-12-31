import SwiftUI

/// Settings window (⌘,): general behaviour + theme picker + document fonts +
/// external editor selection.
struct SettingsView: View {
    /// Remembered by identifier (`SettingsTab`); absent → the index SwiftUI
    /// remembered before, so an update does not move anyone's tab.
    @AppStorage(SettingsTab.defaultsKey) private var selectedTab: SettingsTab = SettingsTab.initial(in: .standard)

    var body: some View {
        TabView(selection: $selectedTab) {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            ThemePickerView()
                .tabItem { Label("Themes", systemImage: "paintpalette") }
                .tag(SettingsTab.themes)
            FontPickerView()
                .tabItem { Label("Fonts", systemImage: "textformat") }
                .tag(SettingsTab.fonts)
            ExternalEditorPickerView()
                .tabItem { Label("Editor", systemImage: "pencil") }
                .tag(SettingsTab.editor)
        }
    }
}

// MARK: - General

/// Settings → General: behaviour that is not about how the document looks —
/// the opt-in auto-copy of selections (v1.11 S-D10), separate document
/// windows instead of tabs (#57), documents opened in Reading Mode (#80) and
/// the Contents sidebar's depth (#42, also in
/// the sidebar's context menu); same grouped Form and window size as the other
/// tabs, so switching tabs does not resize the window.
struct GeneralSettingsView: View {
    @AppStorage(SelectionAutoCopy.defaultsKey) private var autoCopySelection: Bool = false
    @AppStorage(ToCDepth.defaultsKey) private var tocMaxLevel: Int = ToCDepth.all
    @AppStorage(WindowTabbing.separateWindowsKey) private var separateWindows: Bool = false
    @AppStorage(ReadingMode.opensDocumentsKey) private var opensInReadingMode: Bool = false

    /// Writes the setting and applies it to the documents opened from now on
    /// (`WindowTabbing.applyWindowPreference` lists what a running app can and
    /// cannot change).
    private var separateWindowsBinding: Binding<Bool> {
        Binding(
            get: { separateWindows },
            set: { newValue in
                separateWindows = newValue
                WindowTabbing.applyWindowPreference()
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    Toggle("Copy selected text automatically", isOn: $autoCopySelection)
                } header: {
                    Text("Selection")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                } footer: {
                    Text("Selected text is copied to the clipboard as soon as you finish selecting. Off by default because it replaces whatever you copied in another app.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }

                Section {
                    Toggle("Open documents in separate windows", isOn: separateWindowsBinding)
                    Toggle("Open documents in Reading Mode", isOn: $opensInReadingMode)
                } header: {
                    Text("Windows")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                } footer: {
                    // A switch to tabs reaches full screen only after a
                    // relaunch (AppKit caches the tabbing preference). The
                    // way out of Reading Mode is said here, where it is
                    // chosen: a window that opens in it shows no toast.
                    // One section for both: with one more of its own the
                    // form no longer fits its window, and the last section
                    // is out of sight.
                    Text("Documents already open stay as they are. Separate windows take full effect after restarting QuickMD. Press ⇧⌘R or Esc to leave Reading Mode.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }

                Section {
                    Picker("Show", selection: Binding(get: { ToCDepth.normalized(tocMaxLevel) },
                                                      set: { tocMaxLevel = $0 })) {
                        ForEach(ToCDepth.choices, id: \.maxLevel) { choice in
                            Text(choice.title).tag(choice.maxLevel)
                        }
                    }
                } header: {
                    Text("Contents Sidebar")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                } footer: {
                    Text("Also in the sidebar's context menu.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }

                #if !APPSTORE
                UpdateSettingsSection()
                #endif
            }
            .formStyle(.grouped)
        }
        .frame(width: 360, height: 540)
    }
}

#if !APPSTORE
/// Settings ▸ General ▸ Updates: the weekly check for a new version, off
/// until the reader says yes here or in the window's one question.
private struct UpdateSettingsSection: View {
    @ObservedObject var check: UpdateCheck = .shared

    var body: some View {
        Section {
            Toggle("Check for new versions once a week",
                   isOn: Binding(get: { check.isWeekly }, set: { check.setWeekly($0) }))
        } header: {
            Text("Updates")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)
        }
    }
}
#endif
