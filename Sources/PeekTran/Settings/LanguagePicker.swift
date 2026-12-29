import PeekTranCore
import SwiftUI

/// Picker for one side of the "my language" / "foreign language" pair.
struct LanguagePicker: View {
    let title: String
    let selection: Binding<String>

    init(_ title: String, selection: Binding<String>) {
        self.title = title
        self.selection = selection
    }

    var body: some View {
        Picker(LocalizedStringKey(title), selection: selection) {
            ForEach(LanguageCatalog.common) { option in
                Text(option.displayName).tag(option.code)
            }
            if !LanguageCatalog.common.contains(where: { $0.code == selection.wrappedValue }) {
                Text("\(selection.wrappedValue) (custom)").tag(selection.wrappedValue)
            }
        }
        .labelsHidden()
        .accessibilityLabel(LocalizedStringKey(title))
        .fixedSize()
    }
}
