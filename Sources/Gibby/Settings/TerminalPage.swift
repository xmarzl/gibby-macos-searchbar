import AppKit
import GibbyCore

/// Terminal: Standardterminal (installierte Terminals mit App-Icon), Keyword und SSH-Zugänge (Anzahl und
/// „Bearbeiten“, Tabelle an | Name | Host | Benutzer | Port in eigener Ansicht). gibby speichert keine SSH-Passwörter.
final class TerminalPage: FormPage, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    /// Bekannte Terminals (Bundle-IDs). Angezeigt werden nur installierte.
    static let terminals = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "org.alacritty", "net.kovidgoyal.kitty", "com.github.wez.wezterm",
    ]

    private enum Column: String, CaseIterable {
        case enabled, name, host, user, port

        var header: String { S("ssh.col." + rawValue) }

        var width: CGFloat {
            switch self {
            case .name: 100
            case .host: 120
            case .user: 70
            case .port: 40
            case .enabled: 44
            }
        }
    }

    private var table = NSTableView()
    private var hosts: [SSHHost] = []

    override var signature: String { ConfigStore.shared.config.sshKeyword }

    override func build() {
        let c = ConfigStore.shared.config
        header(SettingsPane.terminal, S("terminal.subtitle"))
        section(S("terminal.app"))
        let popup = binder.popup(Self.installed(current: c.terminal), width: 220, { $0.terminal }, { $0.terminal = $1 })
        row(S("terminal.default"), popup, icon: SettingsStyle.badge("terminal.fill", NSColor(white: 0.25, alpha: 1), size: 22),
            hint: S("terminal.default.hint"), terms: "Terminal iTerm Standard default")

        section(S("ssh.title"))
        row(S("ssh.keyword"), binder.text(width: 110, mono: true, \.sshKeyword),
            icon: SettingsStyle.badge("character.cursor.ibeam", .systemGray, size: 22), hint: S("ssh.keyword.hint"),
            terms: "Keyword ssh")
        let edit = countAndButton(binder, count: { S("list.count", ["n": String(ConfigStore.shared.config.sshHosts.count)]) },
                                  button: S("edit"), symbol: "list.bullet") { [weak self] in self?.showList() }
        let r = FormRow(label: S("ssh.title"), control: edit, icon: SettingsStyle.badge("network", .systemTeal, size: 22))
        let terms = S("ssh.title") + " SSH Host " + S("ssh.note")
        add(r) { q in
            settingsMatches(terms, q)
                || ConfigStore.shared.config.sshHosts.contains { settingsMatches("\($0.name) \($0.host) \($0.user ?? "")", q) }
        }

        examples([
            (c.sshKeyword + " " + S("ssh.ex.q"), S("ssh.ex.list")),
            (S("ssh.ex.q"), S("ssh.ex.direct")),
        ])
    }

    /// Installierte Terminals mit Icon, das gewählte immer dabei.
    static func installed(current: String) -> [(id: String, title: String, image: NSImage?)] {
        var ids = terminals.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
        if !ids.contains(current) { ids.insert(current, at: 0) }
        return ids.map { id in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
                return (id: id, title: id, image: nil)
            }
            let name = AppScanner.displayName(atPath: url.path)
            return (id: id, title: name, image: NSWorkspace.shared.icon(forFile: url.path))
        }
    }

    // MARK: Daten

    private func reload() {
        hosts = ConfigStore.shared.config.sshHosts
        table.reloadData()
    }

    /// SSH-Zugänge in eigener Ansicht (wächst mit der Liste).
    private func showList() {
        table = SettingsList.table(Column.allCases.map {
            (id: $0.rawValue, title: $0.header, width: $0.width, flexible: $0 == .name || $0 == .host)
        }, rowHeight: 32)
        table.dataSource = self
        table.delegate = self
        let bar = SettingsList.bar(target: self, add: #selector(plus), remove: #selector(minus))
        reload()
        presentAsSheet(ListSheet(title: S("ssh.title"), size: NSSize(width: 760, height: 440), body: SettingsList.box(table, height: 340, bar: bar),
                                 onClose: { [weak self] in self?.binder.refresh() }))
    }

    /// Eingabe in einer Zelle der Ansicht (eigenes Fenster) läuft.
    private var isEditing: Bool {
        guard let responder = table.window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: table)
    }

    override func refresh() {
        guard isViewLoaded else { return }
        super.refresh()
        if !isEditing { reload() }
    }

    private func update(_ id: String, _ change: @escaping (inout SSHHost) -> Void) {
        if let i = hosts.firstIndex(where: { $0.id == id }) { change(&hosts[i]) }
        ConfigStore.shared.update { c in
            if let i = c.sshHosts.firstIndex(where: { $0.id == id }) { change(&c.sshHosts[i]) }
        }
    }

    @objc private func plus() {
        let host = SSHHost(name: "", host: "")
        ConfigStore.shared.update { $0.sshHosts.append(host) }
        reload()
        guard let row = hosts.firstIndex(where: { $0.id == host.id }) else { return }
        table.scrollRowToVisible(row)
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.editColumn(table.column(withIdentifier: .init(Column.name.rawValue)), row: row, with: nil, select: true)
    }

    @objc private func minus() {
        let removed = table.selectedRowIndexes.compactMap { hosts.indices.contains($0) ? hosts[$0] : nil }
        let ids = Set(removed.map(\.id))
        guard !ids.isEmpty else { return }
        table.window?.makeFirstResponder(table)
        ConfigStore.shared.update { $0.sshHosts.removeAll { ids.contains($0.id) } }
        reload()
    }

    @objc private func toggled(_ sender: GSwitch) {
        let row = table.row(for: sender)
        guard hosts.indices.contains(row) else { return }
        let on = sender.isOn
        update(hosts[row].id) { $0.enabled = on }
    }

    // MARK: Tabelle

    func numberOfRows(in tableView: NSTableView) -> Int { hosts.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { HoverRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier.rawValue, let column = Column(rawValue: id) else { return nil }
        let h = hosts[row]
        switch column {
        case .enabled:
            let cell = SettingsList.checkCell(tableView, id: id, target: self, action: #selector(toggled(_:)))
            cell.box.isOn = h.enabled
            cell.box.setAccessibilityLabel(S("ax.enabled", ["name": h.name.isEmpty ? h.host : h.name]))
            return cell
        case .name, .host, .user, .port:
            let cell = SettingsList.textCell(tableView, id: id, delegate: self, mono: column == .host,
                                             placeholder: S("ssh.placeholder." + id))
            switch column {
            case .name: cell.textField?.stringValue = h.name
            case .host: cell.textField?.stringValue = h.host
            case .user: cell.textField?.stringValue = h.user ?? ""
            default: cell.textField?.stringValue = h.port.map(String.init) ?? ""
            }
            cell.textField?.setAccessibilityLabel(column.header + ": " + (h.name.isEmpty ? h.host : h.name))
            return cell
        }
    }

    /// Zellen erst am Ende der Eingabe speichern, nicht pro Zeichen.
    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        let row = table.row(for: field)
        guard hosts.indices.contains(row), let column = field.identifier.flatMap({ Column(rawValue: $0.rawValue) })
        else { return }
        let value = field.stringValue.trimmingCharacters(in: .whitespaces)
        let old = hosts[row]
        let current: String? = switch column {
        case .name: old.name
        case .host: old.host
        case .user: old.user ?? ""
        case .port: old.port.map(String.init) ?? ""
        case .enabled: nil
        }
        guard let current, value != current else { return }
        update(old.id) { h in
            switch column {
            case .name: h.name = value
            case .host: h.host = value
            case .user: h.user = value.isEmpty ? nil : value
            case .port: h.port = Int(value)
            case .enabled: break
            }
        }
    }
}
