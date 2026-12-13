import AppKit

/// Builds the main menu in code. `target` receives the browser actions.
enum MainMenu {
    static func build(target: AnyObject) -> NSMenu {
        let main = NSMenu()
        main.addItem(submenuItem(appMenu()))
        main.addItem(submenuItem(fileMenu(target)))
        main.addItem(submenuItem(editMenu()))
        main.addItem(submenuItem(viewMenu(target)))
        main.addItem(submenuItem(historyMenu(target)))
        main.addItem(submenuItem(tabMenu(target)))
        return main
    }

    private static func submenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem()
        item.submenu = menu
        return item
    }

    @discardableResult
    private static func add(_ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String,
                            mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = key.isEmpty ? [] : mods
        item.target = target
        menu.addItem(item)
        return item
    }

    private static func appMenu() -> NSMenu {
        let m = NSMenu(title: "newc")
        add(m, "About newc", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "", target: NSApp)
        m.addItem(.separator())
        add(m, "Quit newc", #selector(NSApplication.terminate(_:)), "q", target: NSApp)
        return m
    }

    private static func fileMenu(_ t: AnyObject) -> NSMenu {
        let m = NSMenu(title: "File")
        add(m, "New Tab", #selector(AppDelegate.newTab(_:)), "t", target: t)
        add(m, "Open Location…", #selector(AppDelegate.openLocation(_:)), "l", target: t)
        m.addItem(.separator())
        add(m, "Close Tab", #selector(AppDelegate.closeTab(_:)), "w", target: t)
        return m
    }

    private static func editMenu() -> NSMenu {
        let m = NSMenu(title: "Edit")
        add(m, "Undo", Selector(("undo:")), "z")
        add(m, "Redo", Selector(("redo:")), "z", mods: [.command, .shift])
        m.addItem(.separator())
        add(m, "Cut", #selector(NSText.cut(_:)), "x")
        add(m, "Copy", #selector(NSText.copy(_:)), "c")
        add(m, "Paste", #selector(NSText.paste(_:)), "v")
        add(m, "Select All", #selector(NSText.selectAll(_:)), "a")
        return m
    }

    private static func viewMenu(_ t: AnyObject) -> NSMenu {
        let m = NSMenu(title: "View")
        add(m, "Reload", #selector(AppDelegate.reloadPage(_:)), "r", target: t)
        add(m, "Stop", #selector(AppDelegate.stopPage(_:)), ".", target: t)
        return m
    }

    private static func historyMenu(_ t: AnyObject) -> NSMenu {
        let m = NSMenu(title: "History")
        add(m, "Back", #selector(AppDelegate.goBack(_:)), "[", target: t)
        add(m, "Forward", #selector(AppDelegate.goForward(_:)), "]", target: t)
        return m
    }

    private static func tabMenu(_ t: AnyObject) -> NSMenu {
        let m = NSMenu(title: "Tab")
        add(m, "Show Next Tab", #selector(AppDelegate.nextTab(_:)), "\t", mods: .control, target: t)
        add(m, "Select Next Tab", #selector(AppDelegate.nextTab(_:)), "}", mods: .command, target: t)
        add(m, "Show Previous Tab", #selector(AppDelegate.previousTab(_:)), "\t", mods: [.control, .shift], target: t)
        add(m, "Select Previous Tab", #selector(AppDelegate.previousTab(_:)), "{", mods: .command, target: t)
        m.addItem(.separator())
        for n in 1...8 {
            add(m, "Select Tab \(n)", #selector(AppDelegate.selectTabByNumber(_:)), "\(n)", target: t).tag = n
        }
        add(m, "Select Last Tab", #selector(AppDelegate.selectTabByNumber(_:)), "9", target: t).tag = 9
        return m
    }
}
