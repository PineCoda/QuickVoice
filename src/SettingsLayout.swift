import Cocoa

extension AppDelegate {
    // MARK: Layout helpers

    func settingsPage(_ rows: [(String, [NSView])]) -> NSView {
        func register(_ view: NSView) {
            if let control = view as? NSControl, control.isEnabled, control is NSButton || control is NSPopUpButton {
                settingsControls.append(control)
            } else if let stack = view as? NSStackView {
                for child in stack.arrangedSubviews { register(child) }
            }
        }
        for row in rows { for view in row.1 { register(view) } }
        let page = NSView()
        let grid = NSGridView(
            views: rows.map { row -> [NSView] in
                let (title, views) = row
                let name = NSTextField(labelWithString: title)
                name.alignment = .right
                name.textColor = .secondaryLabelColor
                let column = NSStackView(views: views)
                column.orientation = .vertical
                column.alignment = .leading
                column.spacing = 6
                return [name, column]
            })
        grid.rowSpacing = 16
        grid.columnSpacing = 14
        grid.column(at: 0).width = 110
        grid.column(at: 0).xPlacement = .trailing
        for index in 0..<grid.numberOfRows { grid.row(at: index).yPlacement = .top }
        grid.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: page.topAnchor, constant: 18),
            grid.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 14),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: page.trailingAnchor, constant: -18),
        ])
        return page
    }

    func label(_ text: String) -> NSTextField {
        NSTextField(labelWithString: text)
    }

    func note(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        field.textColor = .secondaryLabelColor
        field.preferredMaxLayoutWidth = 400
        return field
    }

    func settingsButton(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }

    func radio(_ title: String, on: Bool, tag: Int, _ action: Selector) -> NSButton {
        let button = NSButton(radioButtonWithTitle: title, target: self, action: action)
        button.state = on ? .on : .off
        button.tag = tag
        return button
    }

    func check(_ title: String, on: Bool, _ toggle: Toggle) -> NSButton {
        let button = NSButton(checkboxWithTitle: title, target: self, action: #selector(flipSetting(_:)))
        button.state = on ? .on : .off
        if toggle == .browsers {
            button.toolTip = "建议开启。关闭后，Chrome 等浏览器重开后的第一句可能无法填入。Safari 仅查询控件。"
        } else if toggle == .editors {
            button.toolTip = "关闭后，部分编辑器可能无法自动输入。"
        }
        button.tag = toggle.rawValue
        return button
    }

    func hstack(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.spacing = 8
        return row
    }
}
