import SwiftUI
import AppKit

// MARK: - Font Picker View (Settings → Fonts)

/// Settings tab for the document font families (issue #18): one picker for
/// body text, one for code. "System" (stored as "") keeps San Francisco /
/// SF Mono — the pre-1.8 look. Applies to every open document, print and PDF
/// export; a custom theme's `bodyFontFamily` / `codeFontFamily` overrides it.
/// The family pickers change only the family, never the size. Size is the
/// separate "Default zoom" picker (#48): the level every document window opens
/// at and ⌘0 returns to; ⌘+/⌘− still zoom one window, print and PDF stay 100%.
/// Beside it, "Spacing" (#67, `BodySpacing`): Compact (the look of every
/// release before it) or Comfortable (the default); every open document
/// follows, print and PDF stay compact.
struct FontPickerView: View {
    @AppStorage(DocumentFonts.bodyDefaultsKey) private var bodyFontFamily: String = ""
    @AppStorage(DocumentFonts.codeDefaultsKey) private var codeFontFamily: String = ""
    @AppStorage(DefaultZoom.defaultsKey) private var defaultZoom: Double = 1.0
    @AppStorage(BodySpacing.defaultsKey) private var bodySpacing: String = BodySpacing.standard.rawValue
    @State private var families: [String] = []

    private var fonts: DocumentFonts {
        DocumentFonts(body: bodyFontFamily, code: codeFontFamily)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                // First: the one control here that is not a font family, and
                // the one a reader looks for (#48) — below the two family
                // sections it sat under the fold of the fixed 420 pt window.
                Section {
                    Picker("Default zoom", selection: defaultZoomSelection) {
                        ForEach(DefaultZoom.choices, id: \.self) { scale in
                            Text(verbatim: ZoomText.percent(scale)).tag(scale)
                        }
                    }
                    .pickerStyle(.menu)
                    // Two named looks, no slider: one row beside the
                    // size, which it scales with.
                    Picker("Spacing", selection: spacingSelection) {
                        ForEach(BodySpacing.allCases, id: \.self) { spacing in
                            Text(spacing.title).tag(spacing)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    header("Size and spacing")
                } footer: {
                    Text("Documents open at this size. ⌘+ and ⌘− zoom one window; ⌘0 returns to this size. Comfortable puts more space between lines and list items. Print and PDF export always use 100% and Compact.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }

                Section {
                    familyPicker("Body text", selection: $bodyFontFamily, systemLabel: "System (San Francisco)")
                    preview(Text("The quick brown fox jumps over the lazy dog — 0123456789"),
                            font: fonts.swiftUI(size: 14))
                } header: {
                    header("Body text")
                }

                Section {
                    familyPicker("Code", selection: $codeFontFamily, systemLabel: "System (SF Mono)")
                    // Code is code in every language: never a key.
                    preview(Text(verbatim: "let answer = compute(42) // {} [] <> |"),
                            font: fonts.swiftUI(size: 13, monospaced: true))
                } header: {
                    header("Code")
                } footer: {
                    Text("Applies to the document, print and PDF export — the app's own controls keep the system font. A custom theme can override these with bodyFontFamily / codeFontFamily in its JSON.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 360, height: 420)
        .onAppear {
            families = DocumentFonts.installedFamilies()
        }
    }

    // MARK: - Pieces

    /// Reads and writes the NORMALIZED value: a stored value that is not one
    /// of the choices (`defaults write`, a future build's extra rung) would
    /// otherwise leave the Picker with an empty selection.
    private var defaultZoomSelection: Binding<Double> {
        Binding(get: { DefaultZoom.normalized(defaultZoom) },
                set: { defaultZoom = DefaultZoom.normalized($0) })
    }

    /// The same for the spacing: a stored value that is not a choice reads
    /// (and shows) as the default, Comfortable.
    private var spacingSelection: Binding<BodySpacing> {
        Binding(get: { BodySpacing.normalized(bodySpacing) },
                set: { bodySpacing = $0.rawValue })
    }

    /// The label (spoken, the picker hides it) and the system row are keys,
    /// so the literals at the call sites are looked up; the families are
    /// names and stay as they are.
    @ViewBuilder
    private func familyPicker(_ label: LocalizedStringKey, selection: Binding<String>,
                              systemLabel: LocalizedStringKey) -> some View {
        Picker(label, selection: selection) {
            Text(systemLabel).tag("")
            Divider()
            ForEach(families, id: \.self) { family in
                Text(family).tag(family)
            }
            // A stored family that is no longer installed (or was typed into
            // defaults) still needs a row, or the picker shows an empty
            // selection. It renders with the system font until changed.
            if !selection.wrappedValue.isEmpty, !families.contains(selection.wrappedValue) {
                Divider()
                Text("\(selection.wrappedValue) (not installed)").tag(selection.wrappedValue)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
    }

    /// A sample in the chosen face: the body sample is a key (a language
    /// shows its own letters), the code sample is verbatim.
    private func preview(_ sample: Text, font: Font) -> some View {
        sample
            .font(font)
            .lineLimit(2)
            .foregroundColor(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
    }

    /// A section's title. A key, not a String: the literals at the call
    /// sites are looked up (and extracted into the catalog) by SwiftUI.
    private func header(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(.secondary)
    }
}
