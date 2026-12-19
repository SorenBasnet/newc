import AppKit

/// Builds the main menu in code. `target` receives the browser actions.
enum MainMenu {
    static func build(target: AnyObject) -> NSMenu {
        let main = NSMenu()
        main.addItem(submenuItem(appMenu(target)))
        main.addItem(submenuItem(fileMenu(target)))
        main.addItem(submenuItem(editMenu(target)))
        main.addItem(submenuItem(viewMenu(target)))
        main.addItem(submenuItem(historyMenu(target)))
        main.addItem(submenuItem(tabMenu(target)))
        main.addItem(submenuItem(windowMenu(target)))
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

    private static func appMenu(_ target: AnyObject) -> NSMenu {
        let m = NSMenu(title: "newc")
        add(m, "About newc", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "", target: NSApp)
        m.addItem(.separator())
        add(m, "Settings…", #selector(AppDelegate.showSettings(_:)), ",", target: target)
        m.addItem(.separator())
        add(m, "Quit newc", #selector(NSApplication.terminate(_:)), "q", target: NSApp)
        return m
    }

    private static func fileMenu(_ t: AnyObject) -> NSMenu {
        let m = NSMenu(title: "File")
        add(m, "New Tab", #selector(AppDelegate.newTab(_:)), "t", target: t)
        add(m, "New AI Tab", #selector(AppDelegate.newAITab(_:)), "a", mods: [.command, .shift], target: t)
        add(m, "Open Location…", #selector(AppDelegate.openLocation(_:)), "l", target: t)
        m.addItem(.separator())
        add(m, "Close Tab", #selector(AppDelegate.closeTab(_:)), "w", target: t)
        return m
    }

    private static func editMenu(_ target: AnyObject) -> NSMenu {
        let m = NSMenu(title: "Edit")
        add(m, "Undo", Selector(("undo:")), "z")
        add(m, "Redo", Selector(("redo:")), "z", mods: [.command, .shift])
        m.addItem(.separator())
        add(m, "Cut", #selector(NSText.cut(_:)), "x")
        add(m, "Copy", #selector(NSText.copy(_:)), "c")
        add(m, "Paste", #selector(NSText.paste(_:)), "v")
        add(m, "Select All", #selector(NSText.selectAll(_:)), "a")
        m.addItem(.separator())
        let find = NSMenu(title: "Find")
        add(find, "Find…", #selector(AppDelegate.showFind(_:)), "f", target: target)
        add(find, "Find Next", #selector(AppDelegate.findNextMatch(_:)), "g", target: target)
        add(find, "Find Previous", #selector(AppDelegate.findPreviousMatch(_:)), "g", mods: [.command, .shift], target: target)
        let findItem = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
        findItem.submenu = find
        m.addItem(findItem)
        return m
    }

    private static func viewMenu(_ t: AnyObject) -> NSMenu {
        let m = NSMenu(title: "View")
        add(m, "Reload", #selector(AppDelegate.reloadPage(_:)), "r", target: t)
        add(m, "Stop", #selector(AppDelegate.stopPage(_:)), ".", target: t)
        m.addItem(.separator())
        add(m, "Always Show Toolbar", #selector(AppDelegate.toggleAlwaysShowToolbar(_:)), "l", mods: [.command, .shift], target: t)
        m.addItem(.separator())
        add(m, "Zoom In", #selector(AppDelegate.zoomIn(_:)), "=", target: t)
        add(m, "Zoom Out", #selector(AppDelegate.zoomOut(_:)), "-", target: t)
        add(m, "Actual Size", #selector(AppDelegate.zoomReset(_:)), "0", target: t)
        m.addItem(.separator())
        let dev = NSMenu(title: "Developer")
        add(dev, "Developer Tools", #selector(AppDelegate.toggleDevTools(_:)), "i", mods: [.command, .option], target: t)
        let devItem = NSMenuItem(title: "Developer", action: nil, keyEquivalent: "")
        devItem.submenu = dev
        m.addItem(devItem)
        return m
    }

    private static func historyMenu(_ t: AnyObject) -> NSMenu {
        let m = NSMenu(title: "History")
        add(m, "Back", #selector(AppDelegate.goBack(_:)), "[", target: t)
        add(m, "Forward", #selector(AppDelegate.goForward(_:)), "]", target: t)
        m.addItem(.separator())
        add(m, "Show All History", #selector(AppDelegate.showHistory(_:)), "y", target: t)
        add(m, "Reopen Closed Tab", #selector(AppDelegate.reopenClosedTab(_:)), "t", mods: [.command, .shift], target: t)
        add(m, "Clear History…", #selector(AppDelegate.clearHistory(_:)), "", target: t)
        m.delegate = t as? NSMenuDelegate
        return m
    }

    private static func windowMenu(_ t: AnyObject) -> NSMenu {
        let m = NSMenu(title: "Window")
        add(m, "Downloads", #selector(AppDelegate.showDownloads(_:)), "l", mods: [.command, .option], target: t)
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
