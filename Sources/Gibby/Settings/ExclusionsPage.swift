import AppKit
import GibbyCore

/// Ausschlüsse: Apps und Pfade, die gibby nicht zeigt, und zusätzliche Ordner für Apps.
/// Je Liste Anzahl und „Bearbeiten“, die Liste selbst in eigener Ansicht (ListSheet).
final class ExclusionsPage: FormPage {
    override func build() {
        header(SettingsPane.exclusions, S("excl.subtitle"))
        list(S("excl.apps"), .apps, S("excl.apps.empty"), hint: S("excl.apps.hint"), \.exclusions.apps)
        list(S("excl.paths"), .folders, S("excl.paths.empty"), hint: S("excl.paths.hint"), \.exclusions.paths)
        list(S("excl.folders"), .folders, S("excl.folders.empty"), hint: S("excl.folders.hint"),
             \.exclusions.extraAppFolders)
    }

    private func list(_ title: String, _ kind: PathListEditor.Kind, _ empty: String, hint: String,
                      _ kp: WritableKeyPath<GibbyConfig, [String]>) {
        section(title)
        let edit = countAndButton(binder, count: { S("list.count", ["n": String(ConfigStore.shared.config[keyPath: kp].count)]) },
                                  button: S("edit"), symbol: "list.bullet") { [weak self] in
            let editor = PathListEditor(kind, empty: empty, height: 260, get: { $0[keyPath: kp] }, set: { $0[keyPath: kp] = $1 })
            self?.presentAsSheet(ListSheet(title: title, size: NSSize(width: 560, height: 380), owner: editor, body: editor.view,
                                           onClose: { [weak self] in self?.binder.refresh() }))
        }
        let r = FormRow(label: title, control: edit,
                        icon: SettingsStyle.badge(kind == .apps ? "app.badge.checkmark" : "folder.fill", .systemRed, size: 22))
        let terms = [title, hint].joined(separator: " ")
        add(r) { q in settingsMatches(terms, q) || ConfigStore.shared.config[keyPath: kp].contains { settingsMatches($0, q) } }
    }
}
