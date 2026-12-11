import AppKit
import Foundation

@MainActor
final class SystemStatusMenuView: NSView {
    // 1. 网络
    private let netHeader = NSTextField(labelWithString: localized("Network"))
    private let upTitle = NSTextField(labelWithString: localized("Upload"))
    private let upValue = NSTextField(labelWithString: "0 B/s")
    private let downTitle = NSTextField(labelWithString: localized("Download"))
    private let downValue = NSTextField(labelWithString: "0 B/s")
    private let trafficSparkline = TrafficSparklineView()

    private let netDivider = NSBox()

    // 2. 内核状态
    private let statusHeader = NSTextField(labelWithString: localized("Core Status"))
    private let versionTitle = NSTextField(labelWithString: localized("Core Version"))
    private let versionValue = NSTextField(labelWithString: "—")
    private let coreMemTitle = NSTextField(labelWithString: localized("Core Memory"))
    private let coreMemValue = NSTextField(labelWithString: "—")

    private let statusDivider = NSBox()

    // 3. 统计
    private let statsHeader = NSTextField(labelWithString: localized("Statistics"))
    private let activeConnTitle = NSTextField(labelWithString: localized("Active Connections"))
    private let activeConnValue = NSTextField(labelWithString: "—")
    private let nodesTitle = NSTextField(labelWithString: localized("Proxy Nodes"))
    private let nodesValue = NSTextField(labelWithString: "—")
    private let rulesTitle = NSTextField(labelWithString: localized("Routing Rules"))
    private let rulesValue = NSTextField(labelWithString: "—")
    private let ruleSetsTitle = NSTextField(labelWithString: localized("Rule Sets"))
    private let ruleSetsValue = NSTextField(labelWithString: "—")

    private let upColor = NSColor(red: 0.96, green: 0.62, blue: 0.14, alpha: 1)
    private let downColor = NSColor.systemBlue

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 276, height: 298))
        setupView()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupView() {
        for header in [netHeader, statusHeader, statsHeader] {
            header.font = .systemFont(ofSize: 11, weight: .semibold)
            header.textColor = .systemBlue
            header.alignment = .center
            header.translatesAutoresizingMaskIntoConstraints = false
            addSubview(header)
        }

        let upDot = makeLegendDot(color: upColor)
        let downDot = makeLegendDot(color: downColor)
        addSubview(upDot)
        addSubview(downDot)

        for label in [upTitle, downTitle] {
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }
        for label in [upValue, downValue] {
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            label.alignment = .right
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }

        trafficSparkline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(trafficSparkline)

        for div in [netDivider, statusDivider] {
            div.boxType = .separator
            div.translatesAutoresizingMaskIntoConstraints = false
            addSubview(div)
        }

        for label in [versionTitle, coreMemTitle, activeConnTitle, nodesTitle, rulesTitle, ruleSetsTitle] {
            label.font = .systemFont(ofSize: 11.5)
            label.textColor = .secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }
        for label in [versionValue, coreMemValue, activeConnValue, nodesValue, rulesValue, ruleSetsValue] {
            label.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            label.alignment = .right
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }

        let pad: CGFloat = 14
        NSLayoutConstraint.activate([
            // 1. 网络
            netHeader.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            netHeader.centerXAnchor.constraint(equalTo: centerXAnchor),

            upDot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            upDot.centerYAnchor.constraint(equalTo: upTitle.centerYAnchor),
            upDot.widthAnchor.constraint(equalToConstant: 8),
            upDot.heightAnchor.constraint(equalToConstant: 8),
            upTitle.leadingAnchor.constraint(equalTo: upDot.trailingAnchor, constant: 7),
            upTitle.topAnchor.constraint(equalTo: netHeader.bottomAnchor, constant: 6),
            upValue.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            upValue.centerYAnchor.constraint(equalTo: upTitle.centerYAnchor),

            downDot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            downDot.centerYAnchor.constraint(equalTo: downTitle.centerYAnchor),
            downDot.widthAnchor.constraint(equalToConstant: 8),
            downDot.heightAnchor.constraint(equalToConstant: 8),
            downTitle.leadingAnchor.constraint(equalTo: downDot.trailingAnchor, constant: 7),
            downTitle.topAnchor.constraint(equalTo: upTitle.bottomAnchor, constant: 4),
            downValue.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            downValue.centerYAnchor.constraint(equalTo: downTitle.centerYAnchor),

            trafficSparkline.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            trafficSparkline.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            trafficSparkline.topAnchor.constraint(equalTo: downTitle.bottomAnchor, constant: 8),
            trafficSparkline.heightAnchor.constraint(equalToConstant: 28),

            netDivider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            netDivider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            netDivider.topAnchor.constraint(equalTo: trafficSparkline.bottomAnchor, constant: 10),

            // 2. 内核状态
            statusHeader.topAnchor.constraint(equalTo: netDivider.bottomAnchor, constant: 8),
            statusHeader.centerXAnchor.constraint(equalTo: centerXAnchor),

            versionTitle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            versionTitle.topAnchor.constraint(equalTo: statusHeader.bottomAnchor, constant: 6),
            versionValue.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            versionValue.centerYAnchor.constraint(equalTo: versionTitle.centerYAnchor),

            coreMemTitle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            coreMemTitle.topAnchor.constraint(equalTo: versionTitle.bottomAnchor, constant: 4),
            coreMemValue.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            coreMemValue.centerYAnchor.constraint(equalTo: coreMemTitle.centerYAnchor),

            statusDivider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            statusDivider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            statusDivider.topAnchor.constraint(equalTo: coreMemTitle.bottomAnchor, constant: 10),

            // 3. 统计
            statsHeader.topAnchor.constraint(equalTo: statusDivider.bottomAnchor, constant: 8),
            statsHeader.centerXAnchor.constraint(equalTo: centerXAnchor),

            activeConnTitle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            activeConnTitle.topAnchor.constraint(equalTo: statsHeader.bottomAnchor, constant: 6),
            activeConnValue.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            activeConnValue.centerYAnchor.constraint(equalTo: activeConnTitle.centerYAnchor),

            nodesTitle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            nodesTitle.topAnchor.constraint(equalTo: activeConnTitle.bottomAnchor, constant: 4),
            nodesValue.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            nodesValue.centerYAnchor.constraint(equalTo: nodesTitle.centerYAnchor),

            rulesTitle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            rulesTitle.topAnchor.constraint(equalTo: nodesTitle.bottomAnchor, constant: 4),
            rulesValue.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            rulesValue.centerYAnchor.constraint(equalTo: rulesTitle.centerYAnchor),

            ruleSetsTitle.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            ruleSetsTitle.topAnchor.constraint(equalTo: rulesTitle.bottomAnchor, constant: 4),
            ruleSetsValue.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            ruleSetsValue.centerYAnchor.constraint(equalTo: ruleSetsTitle.centerYAnchor),
            ruleSetsTitle.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
    }

    func update(monitor: Monitor) {
        if let rate = monitor.total {
            upValue.stringValue = speed(rate.up)
            downValue.stringValue = speed(rate.down)
        } else {
            upValue.stringValue = "—"
            downValue.stringValue = "—"
        }
        trafficSparkline.history = monitor.history

        versionValue.stringValue = monitor.coreVersion ?? "—"
        coreMemValue.stringValue = monitor.coreMemory.map {
            ByteCountFormatter.string(fromByteCount: $0, countStyle: .memory)
        } ?? "—"
        activeConnValue.stringValue = monitor.isConnected ? "\(monitor.activeConnectionsCount)" : "—"

        let nodeCount = monitor.proxies.values.filter(\.isProxyLeaf).count
        nodesValue.stringValue = monitor.proxies.isEmpty ? "—" : "\(nodeCount)"
        rulesValue.stringValue = monitor.coreRulesCount.map { "\($0)" } ?? "—"
        ruleSetsValue.stringValue = monitor.coreRuleProvidersCount.map { "\($0)" } ?? "—"
    }
}

private final class TrafficSparklineView: NSView {
    var history: [(TimeInterval, Rate)] = [] {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.quaternaryLabelColor.withAlphaComponent(0.22).setStroke()
        let baseline = NSBezierPath()
        baseline.move(to: NSPoint(x: 0, y: 1))
        baseline.line(to: NSPoint(x: bounds.width, y: 1))
        baseline.lineWidth = 1
        baseline.stroke()

        guard history.count >= 2, let now = history.last?.0 else { return }
        let window: TimeInterval = 60
        let maxVal = max(1024.0, history.map { max($0.1.down, $0.1.up) }.max() ?? 1024.0)

        func drawLine(_ keyPath: KeyPath<Rate, Double>, color: NSColor) {
            let path = NSBezierPath()
            for (idx, item) in history.enumerated() {
                let x = CGFloat(max(0, min(1, 1 - (now - item.0) / window))) * bounds.width
                let y = 2 + CGFloat(item.1[keyPath: keyPath] / maxVal) * (bounds.height - 4)
                if idx == 0 { path.move(to: NSPoint(x: x, y: y)) }
                else { path.line(to: NSPoint(x: x, y: y)) }
            }
            color.setStroke()
            path.lineWidth = 1.4
            path.stroke()
        }

        drawLine(\.up, color: NSColor(red: 0.96, green: 0.62, blue: 0.14, alpha: 1))
        drawLine(\.down, color: NSColor.systemBlue)
    }
}

func makeLegendDot(color: NSColor) -> NSView {
    let dot = NSView()
    dot.wantsLayer = true
    dot.layer?.backgroundColor = color.cgColor
    dot.layer?.cornerRadius = 2.5
    dot.translatesAutoresizingMaskIntoConstraints = false
    return dot
}
