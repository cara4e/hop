import AppKit
import CoreText
import Foundation
import ServiceManagement

@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var menuIcon: NSImage?
    private let monitor: Monitor

    private var menu: NSMenu?
    private var isConnectionsSubmenuOpen = false
    private var isAlertsSubmenuOpen = false
    private var cardView: ProxyStatusCardView?
    private var cardItem: NSMenuItem?
    private var modeItem: NSMenuItem?
    private var groupsItem: NSMenuItem?
    private var connectionsItem: NSMenuItem?
    private var alertsItem: NSMenuItem?
    private var tailnetItem: NSMenuItem?
    private var systemStatusItem: NSMenuItem?
    private var systemStatusView: SystemStatusMenuView?
    private var settingsItem: NSMenuItem?

    private var testAllItemView: StatusBarActionMenuItemView?
    private var testGroupItemViews: [String: StatusBarActionMenuItemView] = [:]
    private var groupMenuItems: [String: NSMenuItem] = [:]
    private var groupOutboundItems: [String: [String: NSMenuItem]] = [:]
    private var groupOrder: [String] = []
    private var outboundOrderByGroup: [String: [String]] = [:]

    private enum StatusItemLayout {
        static let horizontalPadding: CGFloat = 1
        static let verticalPadding: CGFloat = 2
        static let maxIconHeight: CGFloat = 16
        static let spacing: CGFloat = 1
        static let lineHeight: CGFloat = 9.5
        static let fontSize: CGFloat = 9
        static let dualTextWidth: CGFloat = 28
        static let unifiedFontSize: CGFloat = 12.5
        static let minUnifiedWidth: CGFloat = 30
    }

    init(monitor: Monitor) {
        self.monitor = monitor
        super.init()
        createStatusItem()
        monitor.onChange = { [weak self] change in
            self?.handleMonitorChange(change)
        }
    }

    func createStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item

        if let image = NSImage(named: "MenuIcon") {
            image.isTemplate = true
            menuIcon = image
        }

        let builtMenu = NSMenu()
        builtMenu.delegate = self
        menu = builtMenu
        item.menu = builtMenu

        buildMenu()
        redrawStatusItem()
    }

    private func buildMenu() {
        guard let menu else { return }
        menu.removeAllItems()

        let card = ProxyStatusCardView { [weak self] in
            self?.monitor.testPrimaryNode()
        }
        cardView = card
        let cardMenuItem = NSMenuItem()
        cardMenuItem.view = card
        cardItem = cardMenuItem
        menu.addItem(cardMenuItem)

        menu.addItem(NSMenuItem.separator())

        let mItem = NSMenuItem(title: localized("Mode"), action: nil, keyEquivalent: "")
        mItem.submenu = NSMenu()
        modeItem = mItem
        menu.addItem(mItem)

        let gItem = NSMenuItem(title: localized("Group"), action: nil, keyEquivalent: "")
        gItem.submenu = NSMenu()
        gItem.isHidden = true
        groupsItem = gItem
        menu.addItem(gItem)

        let cItem = NSMenuItem(title: localized("Connections"), action: nil, keyEquivalent: "")
        let cSub = NSMenu()
        cSub.delegate = self
        cItem.submenu = cSub
        connectionsItem = cItem
        menu.addItem(cItem)

        let aItem = NSMenuItem(title: localized("Alerts"), action: nil, keyEquivalent: "")
        let aSub = NSMenu()
        aSub.delegate = self
        aItem.submenu = aSub
        alertsItem = aItem
        menu.addItem(aItem)

        let tItem = NSMenuItem(title: localized("Tailnet"), action: nil, keyEquivalent: "")
        tItem.submenu = NSMenu()
        tItem.isHidden = true
        tailnetItem = tItem
        menu.addItem(tItem)

        let sysItem = NSMenuItem(title: localized("System Status"), action: nil, keyEquivalent: "")
        let sysSub = NSMenu()
        let sysView = SystemStatusMenuView()
        systemStatusView = sysView
        let sysViewItem = NSMenuItem()
        sysViewItem.view = sysView
        sysSub.addItem(sysViewItem)
        sysItem.submenu = sysSub
        systemStatusItem = sysItem
        menu.addItem(sysItem)

        menu.addItem(NSMenuItem.separator())

        let reloadItem = NSMenuItem(
            title: localized("Reload Config"),
            action: #selector(reloadConfig),
            keyEquivalent: "r"
        )
        reloadItem.target = self
        menu.addItem(reloadItem)

        let setItem = NSMenuItem(title: localized("Settings"), action: nil, keyEquivalent: "")
        setItem.submenu = NSMenu()
        settingsItem = setItem
        menu.addItem(setItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(
            title: localized("Quit"),
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        syncMenuState()
    }

    private func handleMonitorChange(_ change: Monitor.Change) {
        switch change {
        case .traffic:
            redrawStatusItem()
            cardView?.update(monitor: monitor)
            systemStatusView?.update(monitor: monitor)
        case .routes, .progress, .all:
            redrawStatusItem()
            syncMenuState()
        case .peers:
            redrawStatusItem()
            updateTailnetMenu()
        case .connections:
            updateConnectionsMenu()
            updateAlertsMenu()
            systemStatusView?.update(monitor: monitor)
        }
    }

    private func syncMenuState() {
        cardView?.update(monitor: monitor)
        updateModeMenu()
        updateGroupsMenu()
        updateConnectionsMenu()
        updateAlertsMenu()
        updateTailnetMenu()
        systemStatusView?.update(monitor: monitor)
        updateSettingsMenu()
    }

    // MARK: - NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        if menu === self.menu {
            NSApp.activate(ignoringOtherApps: true)
            monitor.setMenuOpen(true)
            syncMenuState()
        } else if menu === connectionsItem?.submenu {
            isConnectionsSubmenuOpen = true
            rebuildConnectionsSubmenu()
        } else if menu === alertsItem?.submenu {
            isAlertsSubmenuOpen = true
            rebuildAlertsSubmenu()
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === self.menu {
            monitor.setMenuOpen(false)
            isConnectionsSubmenuOpen = false
            isAlertsSubmenuOpen = false
        } else if menu === connectionsItem?.submenu {
            isConnectionsSubmenuOpen = false
        } else if menu === alertsItem?.submenu {
            isAlertsSubmenuOpen = false
        }
    }

    // MARK: - Mode Submenu

    private func updateModeMenu() {
        guard let submenu = modeItem?.submenu else { return }
        submenu.removeAllItems()

        let modes = monitor.config?.modes ?? ["rule", "global", "direct"]
        let current = monitor.config?.mode?.lowercased()
        modeItem?.isEnabled = monitor.isConnected

        for mode in modes {
            let title: String
            switch mode.lowercased() {
            case "rule": title = localized("Rule")
            case "global": title = localized("Global")
            case "direct": title = localized("Direct")
            default: title = mode
            }
            let item = NSMenuItem(title: title, action: #selector(selectMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode
            item.state = (mode.lowercased() == current) ? .on : .off
            item.isEnabled = !monitor.busy && monitor.isConnected
            submenu.addItem(item)
        }
    }

    // MARK: - Groups Submenu (sing-box-for-apple style)

    private func updateGroupsMenu() {
        guard let submenu = groupsItem?.submenu else { return }
        let selectable = monitor.selectableGroups
        if selectable.isEmpty || !monitor.isConnected {
            groupsItem?.isHidden = true
            return
        }
        groupsItem?.isHidden = false

        let newGroupOrder = selectable
        var newOutboundOrder: [String: [String]] = [:]
        for g in selectable {
            newOutboundOrder[g] = monitor.proxies[g]?.all ?? []
        }

        let structureSame = newGroupOrder == groupOrder
            && newOutboundOrder == outboundOrderByGroup
            && testAllItemView != nil
            && !groupMenuItems.isEmpty

        if structureSame {
            if !updateExistingGroupItems(selectable) {
                rebuildGroupsMenu(selectable, submenu: submenu)
            }
        } else {
            rebuildGroupsMenu(selectable, submenu: submenu)
        }
        groupOrder = newGroupOrder
        outboundOrderByGroup = newOutboundOrder

        let testTitle = monitor.testing ? localized("Testing URL latency…") : localized("Test")
        testAllItemView?.setTitle(testTitle)
        testAllItemView?.setLoading(monitor.testing)
        testAllItemView?.isEnabled = !monitor.busy && !monitor.testing
        for (_, view) in testGroupItemViews {
            view.setTitle(testTitle)
            view.setLoading(monitor.testing)
            view.isEnabled = !monitor.busy && !monitor.testing
        }
    }

    private func rebuildGroupsMenu(_ selectable: [String], submenu: NSMenu) {
        submenu.removeAllItems()
        testGroupItemViews.removeAll()
        groupMenuItems.removeAll()
        groupOutboundItems.removeAll()

        let testAllView = StatusBarActionMenuItemView(
            title: monitor.testing ? localized("Testing URL latency…") : localized("Test")
        ) { [weak self] in
            self?.monitor.testExits()
        }
        testAllView.setLoading(monitor.testing)
        testAllView.isEnabled = !monitor.busy && !monitor.testing
        let testAllItem = NSMenuItem()
        testAllItem.view = testAllView
        testAllItemView = testAllView
        submenu.addItem(testAllItem)
        submenu.addItem(NSMenuItem.separator())

        let font = NSFont.menuFont(ofSize: 0)

        for groupTag in selectable {
            guard let group = monitor.proxies[groupTag], let members = group.all else { continue }
            let groupItem = NSMenuItem(title: groupTag, action: nil, keyEquivalent: "")
            groupItem.attributedTitle = formattedGroupTitle(tag: groupTag, current: group.now, font: font)
            let groupSubmenu = NSMenu()

            let groupTestView = StatusBarActionMenuItemView(
                title: monitor.testing ? localized("Testing URL latency…") : localized("Test")
            ) { [weak self] in
                self?.monitor.testExits(group: groupTag)
            }
            groupTestView.setLoading(monitor.testing)
            groupTestView.isEnabled = !monitor.busy && !monitor.testing
            let groupTestItem = NSMenuItem()
            groupTestItem.view = groupTestView
            groupSubmenu.addItem(groupTestItem)
            groupSubmenu.addItem(NSMenuItem.separator())
            testGroupItemViews[groupTag] = groupTestView

            var outboundItemsByTag: [String: NSMenuItem] = [:]
            for memberTag in members {
                let item = NSMenuItem(title: memberTag, action: #selector(selectOutbound(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = ["group": groupTag, "node": memberTag]
                outboundItemsByTag[memberTag] = item
            }

            applyGroupMemberTitles(
                members: members,
                current: group.now,
                itemsByTag: outboundItemsByTag,
                font: font
            )

            for memberTag in members {
                if let item = outboundItemsByTag[memberTag] {
                    groupSubmenu.addItem(item)
                }
            }

            groupItem.submenu = groupSubmenu
            submenu.addItem(groupItem)
            groupMenuItems[groupTag] = groupItem
            groupOutboundItems[groupTag] = outboundItemsByTag
        }
    }

    private func updateExistingGroupItems(_ selectable: [String]) -> Bool {
        let font = NSFont.menuFont(ofSize: 0)

        for groupTag in selectable {
            guard let group = monitor.proxies[groupTag],
                  let members = group.all,
                  let itemsByTag = groupOutboundItems[groupTag],
                  members.allSatisfy({ itemsByTag[$0] != nil })
            else { return false }

            groupMenuItems[groupTag]?.attributedTitle = formattedGroupTitle(
                tag: groupTag,
                current: group.now,
                font: font
            )

            applyGroupMemberTitles(
                members: members,
                current: group.now,
                itemsByTag: itemsByTag,
                font: font
            )
        }
        return true
    }

    private func applyGroupMemberTitles(
        members: [String],
        current: String?,
        itemsByTag: [String: NSMenuItem],
        font: NSFont
    ) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        var maxTagWidth: CGFloat = 0
        var maxDelayWidth: CGFloat = 0

        for memberTag in members {
            guard let item = itemsByTag[memberTag] else { continue }
            item.state = (current == memberTag) ? .on : .off
            let tagWidth = (memberTag as NSString).size(withAttributes: attrs).width
            maxTagWidth = max(maxTagWidth, tagWidth)
            if let delay = monitor.proxies[memberTag]?.delay {
                let delayText = "\(delay)ms"
                let delayWidth = (delayText as NSString).size(withAttributes: attrs).width
                maxDelayWidth = max(maxDelayWidth, delayWidth)
            }
        }

        let tabLocation = maxTagWidth + 20 + maxDelayWidth
        let tabStop = NSTextTab(textAlignment: .right, location: tabLocation)
        let style = NSMutableParagraphStyle()
        style.tabStops = [tabStop]

        for memberTag in members {
            guard let item = itemsByTag[memberTag] else { continue }
            let delay = monitor.proxies[memberTag]?.delay ?? 0
            item.attributedTitle = formattedOutboundTitle(
                tag: memberTag,
                delay: delay,
                font: font,
                style: style
            )
        }
    }

    private func formattedGroupTitle(tag: String, current: String?, font: NSFont) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: 240)]
        style.lineBreakMode = .byTruncatingTail

        let result = NSMutableAttributedString(
            string: tag,
            attributes: [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
        )
        if let current, !current.isEmpty {
            result.append(NSAttributedString(
                string: "\t\(current)",
                attributes: [
                    .font: NSFont.menuFont(ofSize: max(11, font.pointSize - 1)),
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: style,
                ]
            ))
        }
        return result
    }

    private func formattedOutboundTitle(
        tag: String,
        delay: Int,
        font: NSFont,
        style: NSParagraphStyle
    ) -> NSAttributedString {
        let delayText = delay > 0 ? "\(delay)ms" : ""
        let fullText = "\(tag)\t\(delayText)"
        let attrString = NSMutableAttributedString(
            string: fullText,
            attributes: [.font: font, .paragraphStyle: style]
        )
        if delay > 0 {
            let color = NSColor.delayColor(for: delay)
            let nsFull = fullText as NSString
            let nsDelay = delayText as NSString
            attrString.addAttribute(
                .foregroundColor,
                value: color,
                range: NSRange(location: nsFull.length - nsDelay.length, length: nsDelay.length)
            )
        }
        return attrString
    }

    // MARK: - Connections & Alerts Submenus

    private func updateConnectionsMenu() {
        guard let item = connectionsItem else { return }
        let activeCount = monitor.flows.rows.isEmpty
            ? monitor.activeConnectionsCount
            : monitor.flows.rows.values.filter { monitor.flows.isActive($0.id) }.count
        item.title = activeCount > 0 ? "\(localized("Connections")) (\(activeCount))" : localized("Connections")

        // Only populate/rebuild when Connections submenu is not currently open/tracked by another item
        if !monitor.menuOpen {
            rebuildConnectionsSubmenu()
        }
    }

    private func rebuildConnectionsSubmenu() {
        guard let item = connectionsItem, let submenu = item.submenu else { return }
        submenu.removeAllItems()

        let mergeBundles = UserDefaults.standard.bool(forKey: "mergeApps")
        let rows = monitor.flows.rows.values.sorted {
            let ls = $0.rate.down + $0.rate.up
            let rs = $1.rate.down + $1.rate.up
            return ls != rs ? ls > rs : $0.started > $1.started
        }

        let activeCount = rows.filter { monitor.flows.isActive($0.id) }.count
        item.title = activeCount > 0 ? "\(localized("Connections")) (\(activeCount))" : localized("Connections")

        let closeAllItem = NSMenuItem(
            title: localized("Close All Connections"),
            action: #selector(closeAllConnections),
            keyEquivalent: ""
        )
        closeAllItem.image = NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: nil)
        closeAllItem.target = self
        closeAllItem.isEnabled = monitor.isConnected && !monitor.busy
        submenu.addItem(closeAllItem)
        submenu.addItem(NSMenuItem.separator())

        if rows.isEmpty {
            let empty = NSMenuItem(
                title: monitor.detailsStatus.isEmpty ? localized("No connections") : monitor.detailsStatus,
                action: nil,
                keyEquivalent: ""
            )
            empty.isEnabled = false
            submenu.addItem(empty)
            return
        }

        let visibleRows = Array(rows.prefix(25))
        let font = NSFont.menuFont(ofSize: 0)
        let rateFont = NSFont.monospacedDigitSystemFont(ofSize: max(11, font.pointSize - 1), weight: .medium)
        let maxLeftWidth: CGFloat = 250
        let rateColumnWidth: CGFloat = 68
        let tabStop = NSTextTab(textAlignment: .right, location: maxLeftWidth + 16 + rateColumnWidth)
        let rowStyle = NSMutableParagraphStyle()
        rowStyle.tabStops = [tabStop]
        rowStyle.lineBreakMode = .byTruncatingMiddle

        for row in visibleRows {
            let isActive = monitor.flows.isActive(row.id)
            let totalRate = row.rate.down + row.rate.up
            let rateText = isActive ? speed(totalRate, compact: true) : localized("Closed")
            let client = row.connection.metadata.clientName(mergeBundle: mergeBundles)
            let target = truncatedTarget(row.connection.target, maxLength: 34)

            let connItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            connItem.attributedTitle = formattedConnectionTitle(
                client: client,
                target: target,
                rateText: rateText,
                isActive: isActive,
                hasTraffic: totalRate >= 1024,
                font: font,
                rateFont: rateFont,
                style: rowStyle
            )
            let symbolName = isActive
                ? (totalRate >= 1024 ? "arrow.up.arrow.down.circle.fill" : "circle.fill")
                : "circle"
            let symbolConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
            if let icon = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(symbolConfig)
            {
                icon.isTemplate = true
                connItem.image = icon
            }

            let detailSub = NSMenu()
            let ruleText = row.connection.rule ?? "—"
            let chainText = row.connection.chains?.reversed().joined(separator: " → ") ?? "—"
            let netText = row.connection.metadata.network?.uppercased() ?? "—"

            let detailRows: [(String, String, String)] = [
                (localized("Destination"), row.connection.target, "globe"),
                (localized("Client"), client ?? "—", "app"),
                (localized("Matched rule"), ruleText, "checklist"),
                (localized("Outbound path"), chainText, "point.topleft.down.curvedto.point.bottomright.up"),
                (localized("Transport"), netText, "network"),
            ]
            for (label, value, iconName) in detailRows {
                let d = NSMenuItem(title: "", action: #selector(copyString(_:)), keyEquivalent: "")
                d.attributedTitle = formattedDetailTitle(label: label, value: value, font: font)
                d.image = NSImage(systemSymbolName: iconName, accessibilityDescription: nil)
                d.target = self
                d.representedObject = value
                detailSub.addItem(d)
            }

            detailSub.addItem(NSMenuItem.separator())
            let trafficFooter = NSMenuItem()
            trafficFooter.view = ConnectionTrafficFooterView(
                upload: row.connection.upload,
                download: row.connection.download
            )
            detailSub.addItem(trafficFooter)
            connItem.submenu = detailSub
            submenu.addItem(connItem)
        }
    }

    private func truncatedTarget(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        let head = text.prefix(maxLength - 12)
        let tail = text.suffix(10)
        return "\(head)…\(tail)"
    }

    private func formattedConnectionTitle(
        client: String?,
        target: String,
        rateText: String,
        isActive: Bool,
        hasTraffic: Bool,
        font: NSFont,
        rateFont: NSFont,
        style: NSParagraphStyle
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        if let client, !client.isEmpty {
            result.append(NSAttributedString(
                string: "\(client)  ",
                attributes: [
                    .font: NSFont.menuFont(ofSize: max(11, font.pointSize - 1)),
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: style,
                ]
            ))
        }
        result.append(NSAttributedString(
            string: "\(target)\t",
            attributes: [
                .font: font,
                .foregroundColor: isActive ? NSColor.labelColor : NSColor.secondaryLabelColor,
                .paragraphStyle: style,
            ]
        ))
        let rateColor: NSColor = if !isActive {
            .tertiaryLabelColor
        } else if hasTraffic {
            .systemBlue
        } else {
            .secondaryLabelColor
        }
        result.append(NSAttributedString(
            string: rateText,
            attributes: [
                .font: rateFont,
                .foregroundColor: rateColor,
                .paragraphStyle: style,
            ]
        ))
        return result
    }

    private func formattedDetailTitle(label: String, value: String, font: NSFont) -> NSAttributedString {
        let result = NSMutableAttributedString(
            string: "\(label)  ",
            attributes: [
                .font: font,
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
        )
        result.append(NSAttributedString(
            string: value,
            attributes: [
                .font: font,
                .foregroundColor: NSColor.labelColor,
            ]
        ))
        return result
    }

    private func updateAlertsMenu() {
        guard let item = alertsItem else { return }
        let count = monitor.events.count
        item.title = count > 0 ? "\(localized("Alerts")) (\(count))" : localized("Alerts")

        if !monitor.menuOpen {
            rebuildAlertsSubmenu()
        }
    }

    private func rebuildAlertsSubmenu() {
        guard let item = alertsItem, let submenu = item.submenu else { return }
        submenu.removeAllItems()

        let count = monitor.events.count
        item.title = count > 0 ? "\(localized("Alerts")) (\(count))" : localized("Alerts")

        if monitor.events.isEmpty {
            let empty = NSMenuItem(
                title: monitor.logState.isEmpty ? localized("No alerts") : monitor.logState,
                action: nil,
                keyEquivalent: ""
            )
            empty.isEnabled = false
            submenu.addItem(empty)
            return
        }

        for event in monitor.events.prefix(20) {
            let alertItem = NSMenuItem(
                title: event.menuTitle(),
                action: #selector(copyString(_:)),
                keyEquivalent: ""
            )
            alertItem.target = self
            alertItem.representedObject = event.text
            alertItem.toolTip = event.text
            submenu.addItem(alertItem)
        }
    }

    // MARK: - Tailnet Submenu

    private func updateTailnetMenu() {
        guard let item = tailnetItem, let submenu = item.submenu else { return }
        guard monitor.hasTailscale else {
            item.isHidden = true
            return
        }
        item.isHidden = false
        submenu.removeAllItems()

        if let localIP = monitor.peers.localIP {
            let localItem = NSMenuItem(
                title: "\(localized("This Mac")): \(localIP)",
                action: #selector(copyString(_:)),
                keyEquivalent: ""
            )
            localItem.target = self
            localItem.representedObject = localIP
            submenu.addItem(localItem)
        } else {
            let statusItem = NSMenuItem(title: monitor.peerStatus, action: nil, keyEquivalent: "")
            statusItem.isEnabled = false
            submenu.addItem(statusItem)
        }

        let peersList = monitor.sortedPeers
        if !peersList.isEmpty {
            submenu.addItem(NSMenuItem.separator())
            for id in peersList.prefix(12) {
                guard let peer = monitor.peers.items[id] else { continue }
                let online = peer.Online != false
                let name = peer.HostName ?? peer.dnsLabel ?? id
                let probe = monitor.probes[id]?.result
                let suffix = probe.map { " · \($0.displayRoute) \($0.latency)" } ?? (online ? "" : " (\(localized("Offline")))")
                let peerItem = NSMenuItem(title: "\(name)\(suffix)", action: nil, keyEquivalent: "")
                if monitor.peerID == id { peerItem.state = .on }

                let peerSub = NSMenu()
                if let ip = peer.TailscaleIPs?.first {
                    let copyIP = NSMenuItem(title: localized("Copy IP: %@", ip), action: #selector(copyString(_:)), keyEquivalent: "")
                    copyIP.target = self
                    copyIP.representedObject = ip
                    peerSub.addItem(copyIP)
                }
                if let dns = peer.DNSName, !dns.isEmpty {
                    let cleanDNS = dns.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                    let copyDNS = NSMenuItem(title: localized("Copy DNS: %@", cleanDNS), action: #selector(copyString(_:)), keyEquivalent: "")
                    copyDNS.target = self
                    copyDNS.representedObject = cleanDNS
                    peerSub.addItem(copyDNS)
                }
                if let routes = peer.PrimaryRoutes, !routes.isEmpty {
                    let routesItem = NSMenuItem(title: localized("Routes: %@", routes.joined(separator: ", ")), action: nil, keyEquivalent: "")
                    routesItem.isEnabled = false
                    peerSub.addItem(routesItem)
                }
                if !online, let lastSeen = peer.lastSeenDate {
                    let seenItem = NSMenuItem(
                        title: "\(localized("Last seen")): \(lastSeen.formatted(date: .abbreviated, time: .shortened))",
                        action: nil,
                        keyEquivalent: ""
                    )
                    seenItem.isEnabled = false
                    peerSub.addItem(seenItem)
                }
                peerSub.addItem(NSMenuItem.separator())

                let pingItem = NSMenuItem(
                    title: monitor.probingPeer == id ? localized("Pinging…") : localized("Ping"),
                    action: #selector(probePeer(_:)),
                    keyEquivalent: ""
                )
                pingItem.target = self
                pingItem.representedObject = id
                pingItem.isEnabled = online && monitor.probingPeer != id
                peerSub.addItem(pingItem)

                let pinItem = NSMenuItem(
                    title: localized("Pin to overview"),
                    action: #selector(pinPeer(_:)),
                    keyEquivalent: ""
                )
                pinItem.target = self
                pinItem.representedObject = id
                pinItem.state = (monitor.peerID == id) ? .on : .off
                peerSub.addItem(pinItem)

                peerItem.submenu = peerSub
                submenu.addItem(peerItem)
            }
        }
    }

    // MARK: - Settings Submenu

    private func updateSettingsMenu() {
        guard let submenu = settingsItem?.submenu else { return }
        submenu.removeAllItems()

        let styleItem = NSMenuItem(title: localized("Menu Bar Style"), action: nil, keyEquivalent: "")
        let styleSub = NSMenu()
        let currentStyle = UserDefaults.standard.string(forKey: "menuStyle") ?? "dual"
        for (value, title) in [
            ("dual", localized("Dual-line Speed")),
            ("unified", localized("Single-line Total")),
            ("node", localized("Current Node")),
            ("icon", localized("Icon Only")),
        ] {
            let item = NSMenuItem(title: title, action: #selector(selectMenuStyle(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.state = (currentStyle == value) ? .on : .off
            styleSub.addItem(item)
        }
        styleItem.submenu = styleSub
        submenu.addItem(styleItem)

        let langItem = NSMenuItem(title: localized("Language"), action: nil, keyEquivalent: "")
        let langSub = NSMenu()
        let currentLang = AppLanguage.current
        for (lang, title) in [
            (AppLanguage.system, localized("Follow System")),
            (AppLanguage.zhHans, "简体中文"),
            (AppLanguage.en, "English"),
        ] {
            let item = NSMenuItem(title: title, action: #selector(selectLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = lang.rawValue
            item.state = (currentLang == lang) ? .on : .off
            langSub.addItem(item)
        }
        langItem.submenu = langSub
        submenu.addItem(langItem)

        let hideIdleItem = NSMenuItem(
            title: localized("Hide Speed When Idle"),
            action: #selector(toggleBoolPref(_:)),
            keyEquivalent: ""
        )
        hideIdleItem.target = self
        hideIdleItem.representedObject = "hideIdle"
        hideIdleItem.state = UserDefaults.standard.bool(forKey: "hideIdle") ? .on : .off
        submenu.addItem(hideIdleItem)

        let dimIdleItem = NSMenuItem(
            title: localized("Dim Icon When Idle"),
            action: #selector(toggleBoolPref(_:)),
            keyEquivalent: ""
        )
        dimIdleItem.target = self
        dimIdleItem.representedObject = "dimIdle"
        dimIdleItem.state = UserDefaults.standard.bool(forKey: "dimIdle") ? .on : .off
        submenu.addItem(dimIdleItem)

        let keepClosedItem = NSMenuItem(
            title: localized("Keep Closed Connections (45s)"),
            action: #selector(toggleBoolPref(_:)),
            keyEquivalent: ""
        )
        keepClosedItem.target = self
        keepClosedItem.representedObject = "keepClosed"
        keepClosedItem.state = UserDefaults.standard.bool(forKey: "keepClosed") ? .on : .off
        submenu.addItem(keepClosedItem)

        let mergeAppsItem = NSMenuItem(
            title: localized("Merge App Processes"),
            action: #selector(toggleBoolPref(_:)),
            keyEquivalent: ""
        )
        mergeAppsItem.target = self
        mergeAppsItem.representedObject = "mergeApps"
        mergeAppsItem.state = UserDefaults.standard.bool(forKey: "mergeApps") ? .on : .off
        submenu.addItem(mergeAppsItem)

        submenu.addItem(NSMenuItem.separator())

        let autoTSItem = NSMenuItem(
            title: localized("Auto-detect Tailscale"),
            action: #selector(toggleBoolPref(_:)),
            keyEquivalent: ""
        )
        autoTSItem.target = self
        autoTSItem.representedObject = "autoDetectTailscale"
        autoTSItem.state = UserDefaults.standard.bool(forKey: "autoDetectTailscale") ? .on : .off
        submenu.addItem(autoTSItem)

        let mergePeersItem = NSMenuItem(
            title: localized("Merge Tailnet Traffic"),
            action: #selector(toggleBoolPref(_:)),
            keyEquivalent: ""
        )
        mergePeersItem.target = self
        mergePeersItem.representedObject = "mergePeers"
        mergePeersItem.state = UserDefaults.standard.bool(forKey: "mergePeers") ? .on : .off
        mergePeersItem.isEnabled = monitor.hasTailscale
        submenu.addItem(mergePeersItem)

        let cadenceItem = NSMenuItem(title: localized("Tailnet Probe Interval"), action: nil, keyEquivalent: "")
        let cadenceSub = NSMenu()
        let currentCadence = UserDefaults.standard.string(forKey: "probeCadence") ?? "5"
        for (value, title) in [
            ("1", localized("1 min")),
            ("5", localized("5 min")),
            ("15", localized("15 min")),
            ("999999", localized("Never")),
        ] {
            let item = NSMenuItem(title: title, action: #selector(selectProbeCadence(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.state = (currentCadence == value) ? .on : .off
            cadenceSub.addItem(item)
        }
        cadenceItem.submenu = cadenceSub
        cadenceItem.isEnabled = monitor.hasTailscale
        submenu.addItem(cadenceItem)

        submenu.addItem(NSMenuItem.separator())

        let loginItem = NSMenuItem(
            title: localized("Launch at login"),
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        submenu.addItem(loginItem)

        submenu.addItem(NSMenuItem.separator())

        let apiAlertItem = NSMenuItem(
            title: "Clash API…",
            action: #selector(openClashAPIAlert),
            keyEquivalent: ""
        )
        apiAlertItem.target = self
        submenu.addItem(apiAlertItem)
    }

    // MARK: - Status Bar Rendering

    func redrawStatusItem() {
        guard let button = statusItem?.button else { return }
        let style = UserDefaults.standard.string(forKey: "menuStyle") ?? "dual"
        let connected = monitor.isConnected
        let directMode = monitor.config?.mode?.lowercased() == "direct"
        let rate = combinedRate()
        let idle = rate.map { $0.down < 1024 && $0.up < 1024 } ?? false
        let dim = connected && idle && UserDefaults.standard.bool(forKey: "dimIdle")

        if style == "icon" || (style == "dual" && monitor.hideIdle && idle) || !connected {
            let image = renderIconOnly(connected: connected, dim: dim)
            button.image = image
            button.title = ""
            button.imagePosition = .imageOnly
            statusItem?.length = statusItemIconOnlyImageSize().width
            return
        }

        if style == "node" {
            let text: String
            if directMode {
                text = localized("Direct")
            } else if let group = monitor.primaryOutbounds.first,
                      let leaf = selectedPath(from: group, in: monitor.proxies).last
            {
                text = leaf
            } else {
                text = monitor.config?.displayMode ?? "Hop"
            }
            button.image = renderStatusImage(lines: [text], style: .node, connected: connected, dim: dim)
            button.title = ""
            button.imagePosition = .imageOnly
            statusItem?.length = button.image?.size.width ?? NSStatusItem.variableLength
            return
        }

        if style == "unified", let rate {
            let totalSpeed = speed(rate.up + rate.down, compact: true)
            button.image = renderStatusImage(lines: [totalSpeed], style: .unified, connected: connected, dim: dim)
            button.title = ""
            button.imagePosition = .imageOnly
            statusItem?.length = button.image?.size.width ?? NSStatusItem.variableLength
            return
        }

        if let rate {
            let prefix = monitor.mergePeers && monitor.peers.total != nil ? "≈" : ""
            let upText = prefix + speed(rate.up, compact: true)
            let downText = prefix + speed(rate.down, compact: true)
            button.image = renderStatusImage(lines: [upText, downText], style: .dual, connected: connected, dim: dim)
            button.title = ""
            button.imagePosition = .imageOnly
            statusItem?.length = button.image?.size.width ?? NSStatusItem.variableLength
        } else {
            button.image = renderIconOnly(connected: connected, dim: dim)
            button.title = ""
            button.imagePosition = .imageOnly
            statusItem?.length = statusItemIconOnlyImageSize().width
        }
    }

    private func statusItemIconOnlyImageSize() -> NSSize {
        let height = NSStatusBar.system.thickness
        let iconSize = statusItemIconSize(forHeight: height)
        let width = max(ceil(iconSize.width + StatusItemLayout.horizontalPadding * 2), NSStatusBar.system.thickness)
        return NSSize(width: width, height: ceil(height))
    }

    private func statusItemIconSize(forHeight height: CGFloat) -> NSSize {
        guard let menuIcon, menuIcon.size.height > 0 else { return .zero }
        let maxIconHeight = min(StatusItemLayout.maxIconHeight, height - StatusItemLayout.verticalPadding * 2)
        guard maxIconHeight > 0 else { return .zero }
        let scale = min(1, maxIconHeight / menuIcon.size.height)
        return NSSize(width: menuIcon.size.width * scale, height: menuIcon.size.height * scale)
    }

    private func combinedRate() -> Rate? {
        guard let base = monitor.total else { return nil }
        if monitor.mergePeers, let peerRate = monitor.peers.total {
            return base + peerRate
        }
        return base
    }

    private func renderIconOnly(connected: Bool, dim: Bool) -> NSImage {
        let size = statusItemIconOnlyImageSize()
        let iconSize = statusItemIconSize(forHeight: size.height)
        let image = NSImage(size: size, flipped: false) { _ in
            let iconRect = NSRect(
                x: (size.width - iconSize.width) / 2,
                y: (size.height - iconSize.height) / 2,
                width: iconSize.width,
                height: iconSize.height
            )
            let color = NSColor.black.withAlphaComponent(dim ? 0.45 : 1.0)
            if let icon = self.menuIcon, iconSize.width > 0 {
                drawStatusItemIcon(icon, in: iconRect, color: color, connected: connected)
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private enum StatusTextStyle {
        case dual
        case unified
        case node
    }

    private func renderStatusImage(lines: [String], style: StatusTextStyle, connected: Bool, dim: Bool) -> NSImage {
        let height = NSStatusBar.system.thickness
        let iconSize = statusItemIconSize(forHeight: height)
        let font = style == .dual
            ? NSFont.monospacedDigitSystemFont(ofSize: StatusItemLayout.fontSize, weight: .medium)
            : NSFont.monospacedDigitSystemFont(ofSize: StatusItemLayout.unifiedFontSize, weight: .regular)
        let isTemplate = style != .node

        let maxLineWidth = lines.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let minWidth: CGFloat = switch style {
        case .dual: StatusItemLayout.dualTextWidth
        case .unified: StatusItemLayout.minUnifiedWidth
        case .node: 0
        }
        let textWidth = max(minWidth, ceil(maxLineWidth) + 1)

        let spacing = iconSize.width > 0 ? StatusItemLayout.spacing : 0
        let totalWidth = StatusItemLayout.horizontalPadding * 2 + iconSize.width + spacing + textWidth
        let size = NSSize(width: ceil(totalWidth), height: ceil(height))

        let image = NSImage(size: size, flipped: false) { rect in
            let baseColor: NSColor = isTemplate ? .black : .labelColor
            let color = baseColor.withAlphaComponent(dim ? 0.45 : 1.0)
            let iconRect = NSRect(
                x: StatusItemLayout.horizontalPadding,
                y: (rect.height - iconSize.height) / 2,
                width: iconSize.width,
                height: iconSize.height
            )
            if let icon = self.menuIcon, iconSize.width > 0 {
                drawStatusItemIcon(icon, in: iconRect, color: color, connected: connected)
            }

            guard let context = NSGraphicsContext.current?.cgContext else { return true }
            let textX = iconRect.maxX + spacing
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]

            if style != .dual, let first = lines.first {
                let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: first, attributes: attrs))
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                var leading: CGFloat = 0
                CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading)
                let baselineY = (size.height - (ascent + descent)) / 2 + descent
                context.saveGState()
                context.textPosition = CGPoint(x: textX, y: baselineY)
                CTLineDraw(ctLine, context)
                context.restoreGState()
            } else if lines.count >= 2 {
                let blockHeight = StatusItemLayout.lineHeight * 2
                let bottomY = (size.height - blockHeight) / 2
                for (index, text) in lines.prefix(2).enumerated() {
                    let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
                    var ascent: CGFloat = 0
                    var descent: CGFloat = 0
                    var leading: CGFloat = 0
                    let lineWidth = CGFloat(CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading))
                    let rowY = index == 0 ? bottomY + StatusItemLayout.lineHeight : bottomY
                    let baselineY = rowY + (StatusItemLayout.lineHeight - (ascent + descent)) / 2 + descent
                    let x = textX + textWidth - lineWidth
                    context.saveGState()
                    context.textPosition = CGPoint(x: x, y: baselineY)
                    CTLineDraw(ctLine, context)
                    context.restoreGState()
                }
            }
            return true
        }
        image.isTemplate = isTemplate
        return image
    }

    // MARK: - Actions

    @objc private func selectMode(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? String else { return }
        monitor.selectMode(mode)
    }

    @objc private func selectOutbound(_ sender: NSMenuItem) {
        guard let info = sender.representedObject as? [String: String],
              let group = info["group"],
              let node = info["node"]
        else { return }
        monitor.selectNode(group: group, node: node)
    }

    @objc private func closeAllConnections() {
        monitor.closeAllConnections()
    }

    @objc private func copyString(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    @objc private func reloadConfig() {
        monitor.reloadConfig()
    }

    @objc private func selectMenuStyle(_ sender: NSMenuItem) {
        guard let style = sender.representedObject as? String else { return }
        UserDefaults.standard.set(style, forKey: "menuStyle")
        redrawStatusItem()
        updateSettingsMenu()
    }

    @objc private func selectLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let lang = AppLanguage(rawValue: raw)
        else { return }
        AppLanguage.current = lang
        groupOrder = []
        outboundOrderByGroup = [:]
        testAllItemView = nil
        buildMenu()
        redrawStatusItem()
    }

    @objc private func toggleBoolPref(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        let next = !UserDefaults.standard.bool(forKey: key)
        UserDefaults.standard.set(next, forKey: key)
        if key == "autoDetectTailscale" || key == "mergePeers" {
            monitor.syncPeerSampling()
        }
        redrawStatusItem()
        updateSettingsMenu()
    }

    @objc private func probePeer(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        monitor.probe(id)
    }

    @objc private func pinPeer(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        monitor.selectPeer(id)
    }

    @objc private func selectProbeCadence(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        UserDefaults.standard.set(value, forKey: "probeCadence")
        updateSettingsMenu()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            HopLog.app.error("Failed to update launch at login: \(error.localizedDescription, privacy: .public)")
        }
        updateSettingsMenu()
    }

    private func saveClashAPI(port: Int, secret: String) {
        monitor.port = port
        _ = AccessKey.save(secret)
        monitor.key = secret
        monitor.start()
    }

    @objc private func openClashAPIAlert() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Clash API"
        let saveButton = alert.addButton(withTitle: localized("Save"))
        alert.addButton(withTitle: localized("Cancel"))

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 82))
        let portLabel = NSTextField(labelWithString: localized("Port"))
        portLabel.font = .systemFont(ofSize: 12)
        portLabel.textColor = .secondaryLabelColor
        portLabel.translatesAutoresizingMaskIntoConstraints = false

        let portField = NSTextField(string: String(monitor.port))
        portField.placeholderString = "9090"
        portField.translatesAutoresizingMaskIntoConstraints = false

        let secretLabel = NSTextField(labelWithString: localized("Secret"))
        secretLabel.font = .systemFont(ofSize: 12)
        secretLabel.textColor = .secondaryLabelColor
        secretLabel.translatesAutoresizingMaskIntoConstraints = false

        let initialSecret = AccessKey.read()
        let secureField = NSSecureTextField(string: initialSecret)
        secureField.placeholderString = localized("Optional")
        secureField.translatesAutoresizingMaskIntoConstraints = false

        let plainField = NSTextField(string: initialSecret)
        plainField.placeholderString = localized("Optional")
        plainField.isHidden = true
        plainField.translatesAutoresizingMaskIntoConstraints = false

        let eyeButton = NSButton()
        eyeButton.bezelStyle = .inline
        eyeButton.isBordered = false
        eyeButton.image = NSImage(systemSymbolName: "eye", accessibilityDescription: nil)
        eyeButton.contentTintColor = .secondaryLabelColor
        eyeButton.translatesAutoresizingMaskIntoConstraints = false

        let errorLabel = NSTextField(labelWithString: localized("Port must be 1–65535"))
        errorLabel.font = .systemFont(ofSize: 11)
        errorLabel.textColor = .systemRed
        errorLabel.isHidden = true
        errorLabel.translatesAutoresizingMaskIntoConstraints = false

        for view in [portLabel, portField, secretLabel, secureField, plainField, eyeButton, errorLabel] {
            container.addSubview(view)
        }
        NSLayoutConstraint.activate([
            portLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            portLabel.centerYAnchor.constraint(equalTo: portField.centerYAnchor),
            portLabel.widthAnchor.constraint(equalToConstant: 56),
            portField.leadingAnchor.constraint(equalTo: portLabel.trailingAnchor, constant: 8),
            portField.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            portField.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),

            secretLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            secretLabel.centerYAnchor.constraint(equalTo: secureField.centerYAnchor),
            secretLabel.widthAnchor.constraint(equalToConstant: 56),
            secureField.leadingAnchor.constraint(equalTo: secretLabel.trailingAnchor, constant: 8),
            secureField.trailingAnchor.constraint(equalTo: eyeButton.leadingAnchor, constant: -6),
            secureField.topAnchor.constraint(equalTo: portField.bottomAnchor, constant: 8),

            plainField.leadingAnchor.constraint(equalTo: secureField.leadingAnchor),
            plainField.trailingAnchor.constraint(equalTo: secureField.trailingAnchor),
            plainField.topAnchor.constraint(equalTo: secureField.topAnchor),

            eyeButton.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            eyeButton.centerYAnchor.constraint(equalTo: secureField.centerYAnchor),
            eyeButton.widthAnchor.constraint(equalToConstant: 20),
            eyeButton.heightAnchor.constraint(equalToConstant: 20),

            errorLabel.leadingAnchor.constraint(equalTo: portField.leadingAnchor),
            errorLabel.topAnchor.constraint(equalTo: secureField.bottomAnchor, constant: 6),
        ])

        let validator = PortFieldValidator(
            portField: portField,
            saveButton: saveButton,
            errorLabel: errorLabel,
            secureField: secureField,
            plainField: plainField,
            eyeButton: eyeButton
        )
        portField.delegate = validator
        eyeButton.target = validator
        eyeButton.action = #selector(PortFieldValidator.toggleSecretVisibility)
        alert.accessoryView = container
        alert.window.initialFirstResponder = portField

        withExtendedLifetime(validator) {
            if alert.runModal() == .alertFirstButtonReturn, let port = validator.validPort {
                let secret = validator.secretValue.trimmingCharacters(in: .whitespacesAndNewlines)
                saveClashAPI(port: port, secret: secret)
            }
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

// MARK: - PortFieldValidator

@MainActor
private final class PortFieldValidator: NSObject, NSTextFieldDelegate {
    private let portField: NSTextField
    private let saveButton: NSButton
    private let errorLabel: NSTextField
    private let secureField: NSSecureTextField
    private let plainField: NSTextField
    private let eyeButton: NSButton
    private var isSecretVisible = false

    init(
        portField: NSTextField,
        saveButton: NSButton,
        errorLabel: NSTextField,
        secureField: NSSecureTextField,
        plainField: NSTextField,
        eyeButton: NSButton
    ) {
        self.portField = portField
        self.saveButton = saveButton
        self.errorLabel = errorLabel
        self.secureField = secureField
        self.plainField = plainField
        self.eyeButton = eyeButton
        super.init()
        update()
    }

    var secretValue: String {
        isSecretVisible ? plainField.stringValue : secureField.stringValue
    }

    @objc func toggleSecretVisibility() {
        isSecretVisible.toggle()
        if isSecretVisible {
            plainField.stringValue = secureField.stringValue
            secureField.isHidden = true
            plainField.isHidden = false
            eyeButton.image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: nil)
            plainField.window?.makeFirstResponder(plainField)
        } else {
            secureField.stringValue = plainField.stringValue
            plainField.isHidden = true
            secureField.isHidden = false
            eyeButton.image = NSImage(systemSymbolName: "eye", accessibilityDescription: nil)
            secureField.window?.makeFirstResponder(secureField)
        }
    }

    var validPort: Int? {
        guard let value = Int(portField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...65535).contains(value)
        else { return nil }
        return value
    }

    func controlTextDidChange(_ obj: Notification) {
        update()
    }

    private func update() {
        let valid = validPort != nil
        saveButton.isEnabled = valid
        errorLabel.isHidden = valid
    }
}

// MARK: - ProxyStatusCardView

@MainActor
private final class ProxyStatusCardView: NSView {
    private let cardBox = NSView()
    private let titleLabel = NSTextField(labelWithString: "Hop")
    private let subtitleLabel = NSTextField(labelWithString: localized("Connecting…"))
    private let rttBadge = NSView()
    private let rttLabel = NSTextField(labelWithString: "")
    private let refreshButton = NSButton()
    private let spinner = NSProgressIndicator()
    private let onTestPrimary: () -> Void

    private let totalTitleLabel = NSTextField(labelWithString: localized("TOTAL"))
    private let uploadTitleLabel = NSTextField(labelWithString: localized("UPLOAD"))
    private let downloadTitleLabel = NSTextField(labelWithString: localized("DOWNLOAD"))

    private let totalValueLabel = NSTextField(labelWithString: "0 B")
    private let uploadValueLabel = NSTextField(labelWithString: "0 B")
    private let downloadValueLabel = NSTextField(labelWithString: "0 B")

    private let currentSpeedTitleLabel = NSTextField(labelWithString: localized("Current Speed"))
    private let currentUpIcon = NSImageView()
    private let currentUpLabel = NSTextField(labelWithString: "0 B/s")
    private let currentDownIcon = NSImageView()
    private let currentDownLabel = NSTextField(labelWithString: "0 B/s")

    init(onTestPrimary: @escaping () -> Void) {
        self.onTestPrimary = onTestPrimary
        super.init(frame: NSRect(x: 0, y: 0, width: 310, height: 124))
        setupView()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupView() {
        cardBox.wantsLayer = true
        cardBox.layer?.cornerRadius = 10
        cardBox.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.14).cgColor
        cardBox.translatesAutoresizingMaskIntoConstraints = false
        addSubview(cardBox)

        titleLabel.font = .boldSystemFont(ofSize: 13.5)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        cardBox.addSubview(titleLabel)

        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        cardBox.addSubview(subtitleLabel)

        rttBadge.wantsLayer = true
        rttBadge.layer?.cornerRadius = 9
        rttBadge.layer?.masksToBounds = true
        rttBadge.setContentHuggingPriority(.required, for: .horizontal)
        rttBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        rttBadge.translatesAutoresizingMaskIntoConstraints = false
        cardBox.addSubview(rttBadge)

        rttLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        rttLabel.setContentHuggingPriority(.required, for: .horizontal)
        rttLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        rttLabel.translatesAutoresizingMaskIntoConstraints = false
        rttBadge.addSubview(rttLabel)

        let rttTap = NSClickGestureRecognizer(target: self, action: #selector(handleTestPrimary))
        rttBadge.addGestureRecognizer(rttTap)

        refreshButton.bezelStyle = .inline
        refreshButton.isBordered = false
        refreshButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Test Latency")
        refreshButton.contentTintColor = .secondaryLabelColor
        refreshButton.target = self
        refreshButton.action = #selector(handleTestPrimary)
        refreshButton.translatesAutoresizingMaskIntoConstraints = false
        cardBox.addSubview(refreshButton)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        cardBox.addSubview(spinner)

        for label in [totalTitleLabel, uploadTitleLabel, downloadTitleLabel] {
            label.font = .systemFont(ofSize: 9.5, weight: .medium)
            label.textColor = .secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
            cardBox.addSubview(label)
        }

        for label in [totalValueLabel, uploadValueLabel, downloadValueLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            label.translatesAutoresizingMaskIntoConstraints = false
            cardBox.addSubview(label)
        }

        currentSpeedTitleLabel.font = .systemFont(ofSize: 10.5)
        currentSpeedTitleLabel.textColor = .secondaryLabelColor
        currentSpeedTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        cardBox.addSubview(currentSpeedTitleLabel)

        let iconConfig = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        currentUpIcon.image = NSImage(systemSymbolName: "arrow.up.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(iconConfig)
        currentUpIcon.contentTintColor = .secondaryLabelColor
        currentUpIcon.translatesAutoresizingMaskIntoConstraints = false
        cardBox.addSubview(currentUpIcon)

        currentDownIcon.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(iconConfig)
        currentDownIcon.contentTintColor = .secondaryLabelColor
        currentDownIcon.translatesAutoresizingMaskIntoConstraints = false
        cardBox.addSubview(currentDownIcon)

        for label in [currentUpLabel, currentDownLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
            label.textColor = .secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
            cardBox.addSubview(label)
        }

        NSLayoutConstraint.activate([
            cardBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            cardBox.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            cardBox.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            cardBox.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),

            titleLabel.leadingAnchor.constraint(equalTo: cardBox.leadingAnchor, constant: 12),
            titleLabel.topAnchor.constraint(equalTo: cardBox.topAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: rttBadge.leadingAnchor, constant: -8),

            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: cardBox.trailingAnchor, constant: -12),

            rttBadge.trailingAnchor.constraint(equalTo: cardBox.trailingAnchor, constant: -12),
            rttBadge.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            rttLabel.leadingAnchor.constraint(equalTo: rttBadge.leadingAnchor, constant: 8),
            rttLabel.trailingAnchor.constraint(equalTo: rttBadge.trailingAnchor, constant: -8),
            rttLabel.topAnchor.constraint(equalTo: rttBadge.topAnchor, constant: 2),
            rttLabel.bottomAnchor.constraint(equalTo: rttBadge.bottomAnchor, constant: -2),

            spinner.trailingAnchor.constraint(equalTo: cardBox.trailingAnchor, constant: -12),
            spinner.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            refreshButton.trailingAnchor.constraint(equalTo: cardBox.trailingAnchor, constant: -12),
            refreshButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            refreshButton.widthAnchor.constraint(equalToConstant: 20),
            refreshButton.heightAnchor.constraint(equalToConstant: 20),

            totalTitleLabel.leadingAnchor.constraint(equalTo: cardBox.leadingAnchor, constant: 12),
            totalTitleLabel.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 10),

            uploadTitleLabel.leadingAnchor.constraint(equalTo: cardBox.leadingAnchor, constant: 106),
            uploadTitleLabel.centerYAnchor.constraint(equalTo: totalTitleLabel.centerYAnchor),

            downloadTitleLabel.leadingAnchor.constraint(equalTo: cardBox.leadingAnchor, constant: 200),
            downloadTitleLabel.centerYAnchor.constraint(equalTo: totalTitleLabel.centerYAnchor),

            totalValueLabel.leadingAnchor.constraint(equalTo: totalTitleLabel.leadingAnchor),
            totalValueLabel.topAnchor.constraint(equalTo: totalTitleLabel.bottomAnchor, constant: 2),

            uploadValueLabel.leadingAnchor.constraint(equalTo: uploadTitleLabel.leadingAnchor),
            uploadValueLabel.centerYAnchor.constraint(equalTo: totalValueLabel.centerYAnchor),

            downloadValueLabel.leadingAnchor.constraint(equalTo: downloadTitleLabel.leadingAnchor),
            downloadValueLabel.centerYAnchor.constraint(equalTo: totalValueLabel.centerYAnchor),

            currentSpeedTitleLabel.leadingAnchor.constraint(equalTo: totalTitleLabel.leadingAnchor),
            currentSpeedTitleLabel.topAnchor.constraint(equalTo: totalValueLabel.bottomAnchor, constant: 8),

            currentUpIcon.leadingAnchor.constraint(equalTo: uploadTitleLabel.leadingAnchor),
            currentUpIcon.centerYAnchor.constraint(equalTo: currentSpeedTitleLabel.centerYAnchor),
            currentUpIcon.widthAnchor.constraint(equalToConstant: 11),
            currentUpIcon.heightAnchor.constraint(equalToConstant: 11),
            currentUpLabel.leadingAnchor.constraint(equalTo: currentUpIcon.trailingAnchor, constant: 4),
            currentUpLabel.centerYAnchor.constraint(equalTo: currentSpeedTitleLabel.centerYAnchor),

            currentDownIcon.leadingAnchor.constraint(equalTo: downloadTitleLabel.leadingAnchor),
            currentDownIcon.centerYAnchor.constraint(equalTo: currentSpeedTitleLabel.centerYAnchor),
            currentDownIcon.widthAnchor.constraint(equalToConstant: 11),
            currentDownIcon.heightAnchor.constraint(equalToConstant: 11),
            currentDownLabel.leadingAnchor.constraint(equalTo: currentDownIcon.trailingAnchor, constant: 4),
            currentDownLabel.centerYAnchor.constraint(equalTo: currentSpeedTitleLabel.centerYAnchor),
        ])
    }

    override func layout() {
        super.layout()
        rttBadge.layer?.cornerRadius = rttBadge.bounds.height / 2
    }

    @objc private func handleTestPrimary() {
        onTestPrimary()
    }

    func update(monitor: Monitor) {
        var canTestPrimary = false
        if !monitor.isConnected {
            titleLabel.stringValue = "Hop"
            subtitleLabel.stringValue = monitor.apiStatus
            rttBadge.isHidden = true
            refreshButton.isHidden = true
        } else if monitor.config?.mode?.lowercased() == "direct" {
            titleLabel.stringValue = localized("Direct")
            subtitleLabel.stringValue = primaryInterfaceName() ?? "DIRECT"
            rttBadge.isHidden = true
            refreshButton.isHidden = true
        } else if let group = monitor.primaryOutbounds.first,
                  let leaf = selectedPath(from: group, in: monitor.proxies).last
        {
            let node = monitor.proxies[leaf]
            titleLabel.stringValue = leaf
            let proto = node?.type.uppercased() ?? group
            subtitleLabel.stringValue = proto
            canTestPrimary = node?.isProxyLeaf == true

            if let delay = node?.delay {
                rttLabel.stringValue = "RTT \(delay) ms"
                let (fg, bg) = rttColors(for: delay)
                rttLabel.textColor = fg
                effectiveAppearance.performAsCurrentDrawingAppearance {
                    rttBadge.layer?.backgroundColor = bg.cgColor
                }
                rttBadge.isHidden = false
                refreshButton.isHidden = true
            } else {
                rttBadge.isHidden = true
                refreshButton.isHidden = !canTestPrimary
            }
        } else {
            titleLabel.stringValue = monitor.config?.displayMode ?? "Hop"
            subtitleLabel.stringValue = localized("Connected")
            rttBadge.isHidden = true
            refreshButton.isHidden = true
        }

        if !monitor.actionStatus.isEmpty {
            subtitleLabel.stringValue = monitor.actionStatus
        }

        if monitor.busy || monitor.testing {
            rttBadge.isHidden = true
            refreshButton.isHidden = true
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }

        let totalBytes = monitor.sessionUpload + monitor.sessionDownload
        totalValueLabel.stringValue = formatBytes(totalBytes)
        uploadValueLabel.stringValue = formatBytes(monitor.sessionUpload)
        downloadValueLabel.stringValue = formatBytes(monitor.sessionDownload)

        let rate = monitor.total ?? Rate()
        currentUpLabel.stringValue = speed(rate.up)
        currentDownLabel.stringValue = speed(rate.down)
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func rttColors(for delay: Int) -> (NSColor, NSColor) {
        let fg = NSColor.delayColor(for: delay)
        return (fg, fg.withAlphaComponent(0.14))
    }
}

// MARK: - StatusBarActionMenuItemView

@MainActor
private final class StatusBarActionMenuItemView: NSView {
    private let titleLabel: NSTextField
    private let spinner = NSProgressIndicator()
    private let action: () -> Void
    private var trackingArea: NSTrackingArea?
    private var isHighlighted = false

    var isEnabled = true {
        didSet { updateColors() }
    }

    init(title: String, action: @escaping () -> Void) {
        self.titleLabel = NSTextField(labelWithString: title)
        self.action = action
        super.init(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        autoresizingMask = [.width]
        setupView()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupView() {
        titleLabel.font = NSFont.menuFont(ofSize: 0)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(spinner)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: spinner.leadingAnchor, constant: -8),

            spinner.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        updateColors()
    }

    func setTitle(_ title: String) {
        titleLabel.stringValue = title
    }

    func setLoading(_ loading: Bool) {
        if loading {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
    }

    private func updateColors() {
        let color: NSColor = if !isEnabled {
            .disabledControlTextColor
        } else if isHighlighted {
            .selectedMenuItemTextColor
        } else {
            .labelColor
        }
        titleLabel.textColor = color
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        isHighlighted = true
        updateColors()
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHighlighted = false
        updateColors()
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            action()
        }
        isHighlighted = false
        updateColors()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHighlighted {
            NSColor.selectedContentBackgroundColor.setFill()
            let pill = NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 0), xRadius: 5, yRadius: 5)
            pill.fill()
        }
        super.draw(dirtyRect)
    }
}

// MARK: - ConnectionTrafficFooterView

@MainActor
private final class ConnectionTrafficFooterView: NSView {
    init(upload: Int64, download: Int64) {
        super.init(frame: NSRect(x: 0, y: 0, width: 220, height: 42))
        autoresizingMask = [.width]
        setupView(upload: upload, download: download)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupView(upload: Int64, download: Int64) {
        let upSquare = makeLegendDot(color: NSColor(red: 0.96, green: 0.62, blue: 0.14, alpha: 1))
        let downSquare = makeLegendDot(color: .systemBlue)

        let upTitle = NSTextField(labelWithString: localized("Upload"))
        let downTitle = NSTextField(labelWithString: localized("Download"))
        for label in [upTitle, downTitle] {
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }

        let upValue = NSTextField(labelWithString: ByteCountFormatter.string(fromByteCount: upload, countStyle: .file))
        let downValue = NSTextField(labelWithString: ByteCountFormatter.string(fromByteCount: download, countStyle: .file))
        for label in [upValue, downValue] {
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            label.alignment = .right
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }

        addSubview(upSquare)
        addSubview(downSquare)

        let pad: CGFloat = 14
        NSLayoutConstraint.activate([
            upSquare.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            upSquare.centerYAnchor.constraint(equalTo: upTitle.centerYAnchor),
            upSquare.widthAnchor.constraint(equalToConstant: 8),
            upSquare.heightAnchor.constraint(equalToConstant: 8),

            upTitle.leadingAnchor.constraint(equalTo: upSquare.trailingAnchor, constant: 7),
            upTitle.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            upValue.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            upValue.centerYAnchor.constraint(equalTo: upTitle.centerYAnchor),

            downSquare.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            downSquare.centerYAnchor.constraint(equalTo: downTitle.centerYAnchor),
            downSquare.widthAnchor.constraint(equalToConstant: 8),
            downSquare.heightAnchor.constraint(equalToConstant: 8),

            downTitle.leadingAnchor.constraint(equalTo: downSquare.trailingAnchor, constant: 7),
            downTitle.topAnchor.constraint(equalTo: upTitle.bottomAnchor, constant: 4),
            downValue.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            downValue.centerYAnchor.constraint(equalTo: downTitle.centerYAnchor),
        ])
    }
}

// MARK: - Helpers

extension NSColor {
    static func delayColor(for delay: Int) -> NSColor {
        switch delay {
        case 0:
            return .systemGray
        case ..<800:
            return NSColor(red: 0x5D / 255.0, green: 0xD5 / 255.0, blue: 0, alpha: 1)
        case 800..<1500:
            return dynamic(
                light: NSColor(red: 0.659, green: 0.455, blue: 0.184, alpha: 1),
                dark: NSColor(red: 0.827, green: 0.643, blue: 0.369, alpha: 1)
            )
        default:
            return dynamic(
                light: NSColor(red: 0.761, green: 0.369, blue: 0.196, alpha: 1),
                dark: NSColor(red: 0.859, green: 0.541, blue: 0.384, alpha: 1)
            )
        }
    }

    private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }
}

private func drawStatusItemIcon(_ icon: NSImage, in iconRect: NSRect, color: NSColor, connected: Bool) {
    NSGraphicsContext.saveGraphicsState()
    color.setFill()
    iconRect.fill()
    icon.draw(
        in: iconRect,
        from: .zero,
        operation: .destinationIn,
        fraction: 1,
        respectFlipped: true,
        hints: nil
    )
    if !connected, let context = NSGraphicsContext.current?.cgContext {
        let lineWidth = max(1.5, iconRect.height * 0.09)
        let slash = NSBezierPath()
        slash.lineCapStyle = .round
        slash.lineWidth = lineWidth
        slash.move(to: NSPoint(x: iconRect.minX, y: iconRect.maxY))
        slash.line(to: NSPoint(x: iconRect.maxX, y: iconRect.minY))
        let knockoutOffset = lineWidth / (2 * sqrt(2))
        let knockout = NSBezierPath()
        knockout.lineCapStyle = .round
        knockout.lineWidth = lineWidth * 2
        knockout.move(to: NSPoint(x: iconRect.minX + knockoutOffset, y: iconRect.maxY + knockoutOffset))
        knockout.line(to: NSPoint(x: iconRect.maxX + knockoutOffset, y: iconRect.minY + knockoutOffset))
        context.setBlendMode(.destinationOut)
        knockout.stroke()
        context.setBlendMode(.normal)
        color.setStroke()
        slash.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
}
