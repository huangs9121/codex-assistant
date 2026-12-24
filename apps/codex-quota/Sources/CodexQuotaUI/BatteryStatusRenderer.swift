import AppKit
import CodexQuotaCore

public struct StatusPresentation {
    public let image: NSImage
    public let batteryImage: NSImage
    public let accessibilityLabel: String

    public init(
        image: NSImage,
        batteryImage: NSImage,
        accessibilityLabel: String
    ) {
        self.image = image
        self.batteryImage = batteryImage
        self.accessibilityLabel = accessibilityLabel
    }
}

public struct StatusBarProviderItem: Equatable, Sendable {
    public let provider: QuotaProvider
    public let remainingPercent: Int?
    public let secondaryRemainingPercent: Int?
    public let compactReset: String?

    public init(
        provider: QuotaProvider,
        remainingPercent: Int?,
        secondaryRemainingPercent: Int? = nil,
        compactReset: String? = nil
    ) {
        self.provider = provider
        self.remainingPercent = remainingPercent
        self.secondaryRemainingPercent = secondaryRemainingPercent
        self.compactReset = compactReset
    }
}

public struct MultiStatusSegment: Equatable, Sendable {
    public let provider: QuotaProvider
    public let minX: CGFloat
    public let maxX: CGFloat
    /// Top-down image Y bounds (0 = top edge, image.height = bottom edge).
    public let minY: CGFloat
    public let maxY: CGFloat

    public init(
        provider: QuotaProvider,
        minX: CGFloat,
        maxX: CGFloat,
        minY: CGFloat = 0,
        maxY: CGFloat = 20
    ) {
        self.provider = provider
        self.minX = minX
        self.maxX = maxX
        self.minY = minY
        self.maxY = maxY
    }

    public func contains(_ x: CGFloat) -> Bool {
        x >= minX && x <= maxX
    }

    public func contains(_ point: CGPoint) -> Bool {
        point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }
}

public struct MultiStatusPresentation {
    public let image: NSImage
    public let accessibilityLabel: String
    public let segments: [MultiStatusSegment]

    public init(
        image: NSImage,
        accessibilityLabel: String,
        segments: [MultiStatusSegment]
    ) {
        self.image = image
        self.accessibilityLabel = accessibilityLabel
        self.segments = segments
    }

    public func provider(at x: CGFloat) -> QuotaProvider? {
        segments.first(where: { $0.contains(x) })?.provider
    }

    /// Hit-tests in top-down image coordinates (0 = top edge, height = bottom edge).
    public func provider(at point: CGPoint) -> QuotaProvider? {
        segments.first(where: { $0.contains(point) })?.provider
    }
}

public struct BatteryStatusRenderer {
    public init() {}

    public func presentation(
        style: BatteryStyle,
        remainingPercent: Int?,
        showsCodexLabel: Bool,
        provider: QuotaProvider = .codex,
        language: AppLanguage = .simplifiedChinese
    ) -> StatusPresentation {
        let presentation = presentation(
            style: style,
            remainingPercent: remainingPercent,
            identityMode: showsCodexLabel ? .text : .hidden,
            compactReset: nil,
            provider: provider,
            language: language
        )
        let percent = remainingPercent.map { min(max($0, 0), 100) }
        return StatusPresentation(
            image: presentation.image,
            batteryImage: presentation.batteryImage,
            accessibilityLabel: baseAccessibilityLabel(percent: percent, provider: provider, language: language)
        )
    }

    public func presentation(
        style: BatteryStyle,
        remainingPercent: Int?,
        identityMode: StatusIdentityMode,
        compactReset: String?,
        provider: QuotaProvider = .codex,
        language: AppLanguage = .simplifiedChinese
    ) -> StatusPresentation {
        let percent = remainingPercent.map { min(max($0, 0), 100) }
        let percentageText = percent.map { "\($0)%" } ?? "--"
        let batteryImage: NSImage
        switch style {
        case .native:
            batteryImage = nativeImage(percent: percent)
        case .embedded:
            batteryImage = embeddedImage(value: percentageText)
        case .segmented:
            batteryImage = segmentedImage(percent: percent)
        case .digits:
            batteryImage = digitsImage(value: percentageText)
        }
        batteryImage.isTemplate = true

        let image = statusImage(
            style: style,
            percentageText: percentageText,
            identityMode: identityMode,
            compactReset: compactReset,
            provider: provider,
            batteryImage: batteryImage
        )
        var accessibilityLabel = baseAccessibilityLabel(percent: percent, provider: provider, language: language)
        if let compactReset {
            accessibilityLabel += language == .simplifiedChinese
                ? "，下次重置 \(compactReset)"
                : ", next reset \(compactReset)"
        }
        switch identityMode {
        case .text:
            accessibilityLabel += language == .simplifiedChinese
                ? "，显示 \(provider.title) 文字"
                : ", showing \(provider.title) text"
        case .logo:
            let logoName = Self.logoDisplayName(for: provider)
            accessibilityLabel += language == .simplifiedChinese
                ? "，显示 \(logoName) Logo"
                : ", showing \(logoName) logo"
        case .hidden:
            accessibilityLabel += language == .simplifiedChinese
                ? "，不显示标识"
                : ", identity hidden"
        }

        return StatusPresentation(
            image: image,
            batteryImage: batteryImage,
            accessibilityLabel: accessibilityLabel
        )
    }

    private func baseAccessibilityLabel(
        percent: Int?,
        provider: QuotaProvider,
        language: AppLanguage
    ) -> String {
        switch language {
        case .simplifiedChinese:
            return percent.map { "\(provider.title) 剩余额度 \($0)%" } ?? "\(provider.title) 剩余额度未知"
        case .english:
            return percent.map { "\(provider.title) quota remaining \($0)%" } ?? "\(provider.title) quota remaining unknown"
        }
    }

    private func statusImage(
        style: BatteryStyle,
        percentageText: String,
        identityMode: StatusIdentityMode,
        compactReset: String?,
        provider: QuotaProvider,
        batteryImage: NSImage
    ) -> NSImage {
        let height: CGFloat = 18
        let horizontalMargin: CGFloat = 1
        let gap: CGFloat = 4
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.menuBarFont(ofSize: 0),
            .foregroundColor: NSColor.black.withAlphaComponent(0.9)
        ]
        let label = NSAttributedString(string: provider.title, attributes: attributes)
        let percentage = NSAttributedString(
            string: percentageText,
            attributes: attributes
        )
        let suffix = compactReset.map {
            NSAttributedString(string: $0, attributes: attributes)
        }
        let logoImage: NSImage? = identityMode == .logo
            ? Self.logoImage(for: provider)
            : nil
        let labelWidth = ceil(label.size().width)
        let percentageWidth = ceil(percentage.size().width)
        let suffixWidth = suffix.map { ceil($0.size().width) } ?? 0
        let drawsPercentage = style == .native || style == .segmented

        var width = horizontalMargin * 2 + batteryImage.size.width
        switch identityMode {
        case .text:
            width += labelWidth + gap
        case .logo:
            width += 17 + gap
        case .hidden:
            break
        }
        if drawsPercentage {
            width += gap + percentageWidth
        }
        if suffix != nil {
            width += gap + suffixWidth
        }

        let composed = image(size: NSSize(width: width, height: height)) { _ in
            var x = horizontalMargin
            switch identityMode {
            case .text:
                label.draw(at: NSPoint(
                    x: x,
                    y: floor((height - label.size().height) / 2)
                ))
                x += labelWidth + gap
            case .logo:
                logoImage?.draw(
                    at: NSPoint(x: x, y: floor((height - 17) / 2)),
                    from: .zero,
                    operation: .sourceOver,
                    fraction: 1
                )
                x += 17 + gap
            case .hidden:
                break
            }

            batteryImage.draw(
                at: NSPoint(
                    x: x,
                    y: floor((height - batteryImage.size.height) / 2)
                ),
                from: .zero,
                operation: .sourceOver,
                fraction: 1
            )
            x += batteryImage.size.width

            if drawsPercentage {
                x += gap
                percentage.draw(at: NSPoint(
                    x: x,
                    y: floor((height - percentage.size().height) / 2)
                ))
                x += percentageWidth
            }

            if let suffix {
                x += gap
                suffix.draw(at: NSPoint(
                    x: x,
                    y: floor((height - suffix.size().height) / 2)
                ))
            }
        }
        composed.isTemplate = true
        return composed
    }

    private func nativeImage(percent: Int?) -> NSImage {
        image(size: NSSize(width: 36, height: 16)) { _ in
            drawBatteryOutline(body: NSRect(x: 1.75, y: 1.75, width: 29.5, height: 12.5))
            drawTerminal(NSRect(x: 32.75, y: 5, width: 2.25, height: 6))

            guard let percent, percent > 0 else {
                return
            }
            let interior = NSRect(x: 3.5, y: 3.5, width: 26.5, height: 9)
            let fill = NSRect(
                x: interior.minX,
                y: interior.minY,
                width: interior.width * CGFloat(percent) / 100,
                height: interior.height
            )
            NSColor.black.withAlphaComponent(0.82).setFill()
            NSBezierPath(roundedRect: fill, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    private func embeddedImage(value: String) -> NSImage {
        let canvasWidth: CGFloat = value == "--" ? 34 : 46
        return image(size: NSSize(width: canvasWidth, height: 18)) { _ in
            let badge = NSBezierPath(
                roundedRect: NSRect(x: 2, y: 2, width: canvasWidth - 4, height: 14),
                xRadius: 4,
                yRadius: 4
            )
            NSColor.black.withAlphaComponent(0.16).setFill()
            badge.fill()
            NSColor.black.withAlphaComponent(0.78).setStroke()
            badge.lineWidth = 1.5
            badge.stroke()

            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold),
                .foregroundColor: NSColor.black.withAlphaComponent(0.9)
            ]
            let attributedValue = NSAttributedString(string: value, attributes: attributes)
            let valueSize = attributedValue.size()
            attributedValue.draw(at: NSPoint(
                x: (canvasWidth - valueSize.width) / 2,
                y: 9 - valueSize.height / 2
            ))
        }
    }

    private func segmentedImage(percent: Int?) -> NSImage {
        image(size: NSSize(width: 40, height: 16)) { _ in
            drawBatteryOutline(body: NSRect(x: 1.75, y: 1.75, width: 32.5, height: 12.5))
            drawTerminal(NSRect(x: 35.75, y: 5, width: 2.25, height: 6))

            let filledCount: Int
            if let percent, percent > 0 {
                filledCount = (percent + 19) / 20
            } else {
                filledCount = 0
            }

            let segmentWidth: CGFloat = 5
            for index in 0..<5 {
                let rect = NSRect(
                    x: 3.5 + CGFloat(index) * 6,
                    y: 3.5,
                    width: segmentWidth,
                    height: 9
                )
                let alpha: CGFloat = index < filledCount ? 0.84 : 0.14
                NSColor.black.withAlphaComponent(alpha).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
            }
        }
    }

    private func digitsImage(value: String) -> NSImage {
        // Reserve space for 100% so the reset time stays put as usage changes.
        let canvasWidth: CGFloat = value == "--" ? 28 : 42
        return image(size: NSSize(width: canvasWidth, height: 18)) { _ in
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
                .foregroundColor: NSColor.black.withAlphaComponent(0.9)
            ]
            let text = NSAttributedString(string: value, attributes: attributes)
            let size = text.size()
            text.draw(at: NSPoint(
                x: floor((canvasWidth - size.width) / 2),
                y: floor((18 - size.height) / 2)
            ))
        }
    }

    private func image(
        size: NSSize,
        drawingHandler: @escaping (NSRect) -> Void
    ) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            drawingHandler(rect)
            return true
        }
    }

    private func drawBatteryOutline(body: NSRect) {
        let path = NSBezierPath(roundedRect: body, xRadius: 3, yRadius: 3)
        path.lineWidth = 1.5
        NSColor.black.withAlphaComponent(0.78).setStroke()
        path.stroke()
    }

    private func drawTerminal(_ rect: NSRect) {
        NSColor.black.withAlphaComponent(0.78).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 1.25, yRadius: 1.25).fill()
    }

    /// Renders either a single provider (delegating to the classic full presentation)
    /// or multiple selected providers in an ultra-compact dual-row menu bar layout
    /// (2 providers stacked vertically; 3+ providers arranged as 2 stacked on the left + trailing column).
    public func multiPresentation(
        items: [StatusBarProviderItem],
        style: BatteryStyle,
        identityMode: StatusIdentityMode,
        language: AppLanguage = .simplifiedChinese
    ) -> MultiStatusPresentation {
        let effectiveItems = items.isEmpty
            ? [StatusBarProviderItem(provider: .codex, remainingPercent: nil)]
            : items

        if effectiveItems.count == 1, let single = effectiveItems.first {
            let presentation = presentation(
                style: style,
                remainingPercent: single.remainingPercent,
                identityMode: identityMode,
                compactReset: single.compactReset,
                provider: single.provider,
                language: language
            )
            return MultiStatusPresentation(
                image: presentation.image,
                accessibilityLabel: presentation.accessibilityLabel,
                segments: [
                    MultiStatusSegment(
                        provider: single.provider,
                        minX: 0,
                        maxX: presentation.image.size.width,
                        minY: 0,
                        maxY: presentation.image.size.height
                    )
                ]
            )
        }

        let height: CGFloat = 20
        let horizontalMargin: CGFloat = 2
        let rowLogoSize: CGFloat = 9
        let rowIdentityGap: CGFloat = 2.5
        let miniBarGap: CGFloat = 3.5
        let miniBarWidth: CGFloat = 14
        let miniBarHeight: CGFloat = 2.5
        let usesTextIdentity = identityMode == .text

        let rowFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        let rowLabelFont = NSFont.systemFont(ofSize: 8.5, weight: .semibold)
        let singleFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        let singleDualFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        let singleLabelFont = NSFont.systemFont(ofSize: 10, weight: .semibold)

        let rowValueAttributes: [NSAttributedString.Key: Any] = [
            .font: rowFont,
            .foregroundColor: NSColor.black.withAlphaComponent(0.92)
        ]
        let rowLabelAttributes: [NSAttributedString.Key: Any] = [
            .font: rowLabelFont,
            .foregroundColor: NSColor.black.withAlphaComponent(0.84)
        ]
        let singleValueAttributes: [NSAttributedString.Key: Any] = [
            .font: singleFont,
            .foregroundColor: NSColor.black.withAlphaComponent(0.92)
        ]
        let singleDualValueAttributes: [NSAttributedString.Key: Any] = [
            .font: singleDualFont,
            .foregroundColor: NSColor.black.withAlphaComponent(0.92)
        ]
        let singleLabelAttributes: [NSAttributedString.Key: Any] = [
            .font: singleLabelFont,
            .foregroundColor: NSColor.black.withAlphaComponent(0.84)
        ]

        struct PreparedRow {
            let provider: QuotaProvider
            let percent: Int?
            let secondaryPercent: Int?
            let shortTag: NSAttributedString?
            let logo: NSImage?
            let valueText: NSAttributedString
            let identityWidth: CGFloat
            let valueWidth: CGFloat
        }

        func clamp(_ value: Int?) -> Int? {
            value.map { min(max($0, 0), 100) }
        }

        let stackedSource = Array(effectiveItems.prefix(2))
        let stackedRows: [PreparedRow] = stackedSource.map { item in
            let clamped = clamp(item.remainingPercent)
            let secondary = clamp(item.secondaryRemainingPercent)
            let tag = usesTextIdentity
                ? NSAttributedString(string: Self.compactTag(for: item.provider), attributes: rowLabelAttributes)
                : nil
            let logo = usesTextIdentity ? nil : Self.logoImage(for: item.provider, size: rowLogoSize)
            let raw = clamped.map(String.init) ?? "--"
            let valueText = NSAttributedString(string: raw, attributes: rowValueAttributes)
            return PreparedRow(
                provider: item.provider,
                percent: clamped,
                secondaryPercent: secondary,
                shortTag: tag,
                logo: logo,
                valueText: valueText,
                identityWidth: tag.map { ceil($0.size().width) } ?? rowLogoSize,
                valueWidth: ceil(valueText.size().width)
            )
        }

        let stackedIdentityWidth = stackedRows.map(\.identityWidth).max() ?? rowLogoSize
        let stackedValueWidth = stackedRows.map(\.valueWidth).max() ?? 14
        // Show compact weekly mini-bars beside the two stacked rows when in 2-provider mode
        // and at least one provider reports a secondary window.
        let showsStackedMiniBars = effectiveItems.count == 2
            && stackedRows.contains(where: { $0.secondaryPercent != nil })
        let stackedColumnWidth = stackedIdentityWidth + rowIdentityGap + stackedValueWidth
            + (showsStackedMiniBars ? (miniBarGap + miniBarWidth) : 0)

        struct PreparedSingle {
            let provider: QuotaProvider
            let percent: Int?
            let secondaryPercent: Int?
            let shortTag: NSAttributedString?
            let logo: NSImage?
            let valueText: NSAttributedString
            let valueFont: NSFont
            let identityWidth: CGFloat
            let valueWidth: CGFloat
            let columnWidth: CGFloat
        }

        let trailingSource = Array(effectiveItems.dropFirst(2))
        let singleLogoSize: CGFloat = 11.5
        let singleIdentityGap: CGFloat = 3
        let separatorSlotWidth: CGFloat = 9
        let trailingColumns: [PreparedSingle] = trailingSource.map { item in
            let clamped = clamp(item.remainingPercent)
            let secondary = clamp(item.secondaryRemainingPercent)
            let tag = usesTextIdentity
                ? NSAttributedString(string: Self.compactTag(for: item.provider), attributes: singleLabelAttributes)
                : nil
            let logo = usesTextIdentity ? nil : Self.logoImage(for: item.provider, size: singleLogoSize)
            let raw = clamped.map(String.init) ?? "--"
            let usesDual = secondary != nil
            let font = usesDual ? singleDualFont : singleFont
            let attrs = usesDual ? singleDualValueAttributes : singleValueAttributes
            let valueText = NSAttributedString(string: raw, attributes: attrs)
            let identityWidth = tag.map { ceil($0.size().width) } ?? singleLogoSize
            let valueWidth = ceil(valueText.size().width)
            let textBlockWidth = usesDual ? max(valueWidth, 16) : valueWidth
            return PreparedSingle(
                provider: item.provider,
                percent: clamped,
                secondaryPercent: secondary,
                shortTag: tag,
                logo: logo,
                valueText: valueText,
                valueFont: font,
                identityWidth: identityWidth,
                valueWidth: textBlockWidth,
                columnWidth: identityWidth + singleIdentityGap + textBlockWidth
            )
        }

        let trailingTotalWidth = trailingColumns.reduce(0) { $0 + $1.columnWidth }
            + separatorSlotWidth * CGFloat(trailingColumns.count)
        let totalWidth = horizontalMargin * 2 + stackedColumnWidth + trailingTotalWidth

        var segments: [MultiStatusSegment] = []
        let firstSplitX: CGFloat = trailingColumns.isEmpty
            ? totalWidth
            : (horizontalMargin + stackedColumnWidth + separatorSlotWidth / 2)
        if stackedRows.indices.contains(0) {
            segments.append(MultiStatusSegment(
                provider: stackedRows[0].provider,
                minX: 0,
                maxX: firstSplitX,
                minY: 0,
                maxY: height / 2
            ))
        }
        if stackedRows.indices.contains(1) {
            segments.append(MultiStatusSegment(
                provider: stackedRows[1].provider,
                minX: 0,
                maxX: firstSplitX,
                minY: height / 2,
                maxY: height
            ))
        }

        var cursorX = horizontalMargin + stackedColumnWidth
        for (index, column) in trailingColumns.enumerated() {
            let minX = cursorX + separatorSlotWidth / 2
            cursorX += separatorSlotWidth + column.columnWidth
            let maxX = index == trailingColumns.count - 1
                ? totalWidth
                : (cursorX + separatorSlotWidth / 2)
            segments.append(MultiStatusSegment(
                provider: column.provider,
                minX: minX,
                maxX: maxX,
                minY: 0,
                maxY: height
            ))
        }

        // Bottom-origin drawing (flipped: false): row 0 sits on top (midY 14.75), row 1 sits below (midY 5.25).
        let rowCentersY: [CGFloat] = [14.75, 5.25]
        let composed = image(size: NSSize(width: totalWidth, height: height)) { _ in
            let leftOriginX = horizontalMargin
            for (index, row) in stackedRows.enumerated() {
                let midY = rowCentersY[index]
                if let tag = row.shortTag {
                    let tagY = midY - rowLabelFont.capHeight / 2 + rowLabelFont.descender
                    tag.draw(at: NSPoint(x: leftOriginX, y: tagY))
                } else if let logo = row.logo {
                    logo.draw(
                        in: NSRect(
                            x: leftOriginX + (stackedIdentityWidth - rowLogoSize) / 2,
                            y: midY - rowLogoSize / 2,
                            width: rowLogoSize,
                            height: rowLogoSize
                        ),
                        from: .zero,
                        operation: .sourceOver,
                        fraction: 1
                    )
                }

                let valueX = leftOriginX + stackedIdentityWidth + rowIdentityGap
                let valueY = midY - rowFont.capHeight / 2 + rowFont.descender
                row.valueText.draw(at: NSPoint(x: valueX, y: valueY))

                if showsStackedMiniBars, let barPercent = row.secondaryPercent ?? row.percent {
                    let barX = valueX + stackedValueWidth + miniBarGap
                    let barRect = NSRect(
                        x: barX,
                        y: midY - miniBarHeight / 2,
                        width: miniBarWidth,
                        height: miniBarHeight
                    )
                    Self.drawMiniProgressBar(in: barRect, percent: barPercent)
                }
            }

            var x = horizontalMargin + stackedColumnWidth
            for column in trailingColumns {
                // Crisp vertical hairline divider between columns.
                let dividerX = floor(x + separatorSlotWidth / 2)
                NSColor.black.withAlphaComponent(0.24).setFill()
                NSBezierPath(
                    roundedRect: NSRect(x: dividerX, y: 3.5, width: 1, height: height - 7),
                    xRadius: 0.5,
                    yRadius: 0.5
                ).fill()
                x += separatorSlotWidth

                let centerY = height / 2
                if let tag = column.shortTag {
                    let tagY = centerY - singleLabelFont.capHeight / 2 + singleLabelFont.descender
                    tag.draw(at: NSPoint(x: x, y: tagY))
                } else if let logo = column.logo {
                    logo.draw(
                        in: NSRect(
                            x: x,
                            y: centerY - singleLogoSize / 2,
                            width: singleLogoSize,
                            height: singleLogoSize
                        ),
                        from: .zero,
                        operation: .sourceOver,
                        fraction: 1
                    )
                }

                let valueX = x + column.identityWidth + singleIdentityGap
                if let secondary = column.secondaryPercent {
                    let textMidY: CGFloat = 12.75
                    let textY = textMidY - column.valueFont.capHeight / 2 + column.valueFont.descender
                    column.valueText.draw(at: NSPoint(x: valueX, y: textY))
                    let barRect = NSRect(
                        x: valueX,
                        y: 4,
                        width: column.valueWidth,
                        height: 2.25
                    )
                    Self.drawMiniProgressBar(in: barRect, percent: secondary)
                } else {
                    let textY = centerY - column.valueFont.capHeight / 2 + column.valueFont.descender
                    column.valueText.draw(at: NSPoint(x: valueX, y: textY))
                }
                x += column.columnWidth
            }
        }
        composed.isTemplate = true

        let separator = language == .simplifiedChinese ? "，" : ", "
        let label = effectiveItems.map { item in
            baseAccessibilityLabel(
                percent: clamp(item.remainingPercent),
                provider: item.provider,
                language: language
            )
        }.joined(separator: separator)

        return MultiStatusPresentation(
            image: composed,
            accessibilityLabel: label,
            segments: segments
        )
    }

    private static func drawMiniProgressBar(in rect: NSRect, percent: Int) {
        let radius = rect.height / 2
        NSColor.black.withAlphaComponent(0.24).setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        let clamped = min(max(percent, 0), 100)
        guard clamped > 0 else { return }
        let fillWidth = max(rect.height, rect.width * CGFloat(clamped) / 100)
        let fillRect = NSRect(
            x: rect.minX,
            y: rect.minY,
            width: min(rect.width, fillWidth),
            height: rect.height
        )
        NSColor.black.withAlphaComponent(0.86).setFill()
        NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius).fill()
    }

    private static func compactTag(for provider: QuotaProvider) -> String {
        switch provider {
        case .codex: "Cx"
        case .claude: "Cl"
        case .gemini: "Gm"
        }
    }

    private static func logoDisplayName(for provider: QuotaProvider) -> String {
        switch provider {
        case .codex: "OpenAI"
        case .claude: "Claude"
        case .gemini: "Gemini"
        }
    }

    public static func logoImage(for provider: QuotaProvider, size: CGFloat = 17) -> NSImage {
        switch provider {
        case .codex: OpenAILogoRenderer.image(size: size)
        case .claude: ClaudeLogoRenderer.image(size: size)
        case .gemini: GeminiLogoRenderer.image(size: size)
        }
    }
}
