import AppKit
import Combine
import Sparkle
import SwiftUI

@MainActor
final class StatusBarController: NSObject {
    private let model: SubscriptionModel
    private let updaterController: SPUStandardUpdaterController
    private let openMainWindowAction: () -> Void
    private let showHowToUseAction: () -> Void
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let contentStackView = NSStackView()
    private var cancellables = Set<AnyCancellable>()
    private var totalUsageItem: NSMenuItem!
    private var totalResetItem: NSMenuItem!
    private var fiveHourUsageItem: NSMenuItem!
    private var fiveHourResetItem: NSMenuItem!
    private var giftUsageItem: NSMenuItem!
    private var giftExpirationItem: NSMenuItem!
    private var refreshItem: NSMenuItem!
    private var howToUseItem: NSMenuItem!
    private var settingsItem: NSMenuItem!
    private var updateItem: NSMenuItem!
    private var quitItem: NSMenuItem!
    private var isUpdateAvailable = false
    private var avatarLoadTask: Task<Void, Never>?
    private var loadedAvatarURL: URL?
    private var avatarImage: NSImage?

    init(
        model: SubscriptionModel,
        updaterController: SPUStandardUpdaterController,
        openMainWindow: @escaping () -> Void,
        showHowToUse: @escaping () -> Void
    ) {
        self.model = model
        self.updaterController = updaterController
        openMainWindowAction = openMainWindow
        showHowToUseAction = showHowToUse
        super.init()
        StatusBarDisplaySettings.migrateIfNeeded()
        setupStatusItem()
        setupMenu()
        updateContent()
        model.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateContent()
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateContent()
            }
            .store(in: &cancellables)
        Timer.publish(every: 60, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.updateStatusContent()
            }
            .store(in: &cancellables)
    }

    private func setupStatusItem() {
        guard let button = statusItem.button else { return }
        button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        button.toolTip = localized("app.title")

        contentStackView.orientation = .horizontal
        contentStackView.alignment = .centerY
        contentStackView.distribution = .gravityAreas
        contentStackView.spacing = 4
        contentStackView.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(contentStackView)
        NSLayoutConstraint.activate([
            contentStackView.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            contentStackView.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            contentStackView.leadingAnchor.constraint(greaterThanOrEqualTo: button.leadingAnchor, constant: 4),
            contentStackView.trailingAnchor.constraint(lessThanOrEqualTo: button.trailingAnchor, constant: -4)
        ])
    }

    private func setupMenu() {
        let menu = NSMenu()
        totalUsageItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        totalResetItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        fiveHourUsageItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        fiveHourResetItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        giftUsageItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        giftExpirationItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        menu.addItem(totalUsageItem)
        menu.addItem(totalResetItem)
        menu.addItem(fiveHourUsageItem)
        menu.addItem(fiveHourResetItem)
        menu.addItem(giftUsageItem)
        menu.addItem(giftExpirationItem)

        refreshItem = NSMenuItem(
            title: localized("menu.refresh_now"),
            action: #selector(refresh),
            keyEquivalent: "r"
        )
        refreshItem.target = self
        menu.addItem(refreshItem)
        menu.addItem(.separator())

        howToUseItem = NSMenuItem(
            title: localized("settings.how_to_use"),
            action: #selector(showHowToUse),
            keyEquivalent: ""
        )
        howToUseItem.target = self
        menu.addItem(howToUseItem)

        settingsItem = NSMenuItem(
            title: localized("menu.settings"),
            action: #selector(showSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        updateItem = NSMenuItem(
            title: localized("menu.check_updates"),
            action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
            keyEquivalent: ""
        )
        updateItem.target = updaterController
        menu.addItem(updateItem)
        menu.addItem(.separator())

        quitItem = NSMenuItem(
            title: localized("menu.quit"),
            action: #selector(quit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
        statusItem.menu = menu
    }

    private var displaySettings: (
        avatar: Bool,
        text: Bool,
        circularProgress: Bool,
        expirationProgress: Bool,
        contentOrder: [StatusBarContentItem]
    ) {
        let defaults = UserDefaults.standard
        func value(forKey key: String, default defaultValue: Bool) -> Bool {
            defaults.object(forKey: key) == nil ? defaultValue : defaults.bool(forKey: key)
        }

        let settings = (
            avatar: value(forKey: StatusBarDisplaySettings.showsAvatarKey, default: true),
            text: value(forKey: StatusBarDisplaySettings.showsTextKey, default: true),
            circularProgress: value(forKey: StatusBarDisplaySettings.showsCircularProgressKey, default: false),
            expirationProgress: value(forKey: StatusBarDisplaySettings.showsExpirationProgressKey, default: true),
            contentOrder: StatusBarDisplaySettings.contentOrder
        )
        return settings.avatar || settings.text || settings.circularProgress
            ? settings
            : (
                avatar: false,
                text: true,
                circularProgress: false,
                expirationProgress: settings.expirationProgress,
                contentOrder: settings.contentOrder
            )
    }

    private var placeholderAvatar: NSImage? {
        NSImage(
            systemSymbolName: "person.circle.fill",
            accessibilityDescription: localized("accessibility.avatar")
        )
    }

    private func updateContent() {
        let settings = displaySettings

        if model.isLoginRequired {
            avatarLoadTask?.cancel()
            loadedAvatarURL = nil
            avatarImage = settings.avatar ? placeholderAvatar : nil
        } else if settings.avatar {
            if loadedAvatarURL != model.avatarURL || avatarImage == nil {
                loadedAvatarURL = model.avatarURL
                loadAvatar()
            }
        } else {
            avatarLoadTask?.cancel()
            loadedAvatarURL = nil
            avatarImage = nil
        }
        updateStatusContent()
        updateLocalizedContent()
    }

    private var activeGiftUsage: String? {
        guard !model.isLoginRequired,
              usageProgress(model.totalUsage) >= 1,
              let giftUsage = model.giftUsage else { return nil }
        return giftUsage
    }

    private func updateLocalizedContent() {
        statusItem.button?.toolTip = localized("app.title")
        totalUsageItem.title = localized("menu.total_usage", model.totalUsage)
        totalResetItem.title = localized(
            "menu.total_reset",
            localizedResetTime(model.totalResetTime)
        )
        fiveHourUsageItem.title = localized("menu.five_hour_usage", model.fiveHourUsage)
        fiveHourResetItem.title = localized(
            "menu.five_hour_reset",
            localizedResetTime(model.fiveHourResetTime)
        )
        giftUsageItem.isHidden = activeGiftUsage == nil
        giftExpirationItem.isHidden = activeGiftUsage == nil
        giftUsageItem.title = localized("menu.gift_usage", activeGiftUsage ?? "--")
        giftExpirationItem.title = localized(
            "menu.gift_expiration",
            localizedExpirationTime(model.giftExpirationTime ?? "--")
        )
        refreshItem.title = localized("menu.refresh_now")
        howToUseItem.title = localized("settings.how_to_use")
        settingsItem.title = localized("menu.settings")
        updateItem.title = localized(isUpdateAvailable ? "menu.update_available" : "menu.check_updates")
        quitItem.title = localized("menu.quit")
        avatarImage?.accessibilityDescription = localized("accessibility.avatar")
    }

    private func updateStatusContent() {
        let settings = displaySettings
        for view in contentStackView.arrangedSubviews {
            contentStackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        if !model.isLoginRequired,
           usageProgress(model.totalUsage) >= 1,
           activeGiftUsage.map({ usageProgress($0) >= 1 }) ?? true {
            if settings.avatar, let avatarImage {
                contentStackView.addArrangedSubview(NSImageView(image: avatarImage))
            }
            let textField = NSTextField(labelWithString: localizedResetTime(model.totalResetTime))
            textField.font = statusItem.button?.font
            textField.textColor = statusBarContentColor
            contentStackView.addArrangedSubview(textField)
            statusItem.length = max(20, ceil(contentStackView.fittingSize.width + 8))
            return
        }

        for item in settings.contentOrder {
            switch item {
            case .avatar:
                guard settings.avatar, let avatarImage else { continue }
                contentStackView.addArrangedSubview(NSImageView(image: avatarImage))
            case .text:
                guard settings.text else { continue }
                let text: String
                if model.isLoginRequired {
                    text = localized("status.sign_in_required")
                } else if let giftUsage = activeGiftUsage {
                    text = localized("status.gift_usage", giftUsage)
                } else {
                    text = localized("status.usage_summary", model.totalUsage, model.fiveHourUsage)
                }
                let textField = NSTextField(labelWithString: text)
                textField.font = statusItem.button?.font
                textField.textColor = statusBarContentColor
                contentStackView.addArrangedSubview(textField)
            case .circularProgress:
                guard settings.circularProgress else { continue }
                let isTemplate = !settings.avatar || avatarImage == nil
                contentStackView.addArrangedSubview(NSImageView(
                    image: circularUsageImage(
                        isTemplate: isTemplate,
                        showsExpirationProgress: settings.expirationProgress
                    )
                ))
            }
        }
        statusItem.length = max(20, ceil(contentStackView.fittingSize.width + 8))
    }

    private func loadAvatar() {
        avatarLoadTask?.cancel()
        avatarImage = placeholderAvatar
        guard let url = model.avatarURL else { return }

        avatarLoadTask = Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  !Task.isCancelled,
                  let image = NSImage(data: data) else { return }
            self?.applyAvatar(image, for: url)
        }
    }

    private func applyAvatar(_ image: NSImage, for url: URL) {
        guard !model.isLoginRequired, displaySettings.avatar, model.avatarURL == url else { return }
        avatarImage = circularAvatar(from: image)
        updateStatusContent()
    }

    private var statusBarContentColor: NSColor {
        guard let appearance = statusItem.button?.effectiveAppearance else { return .labelColor }
        return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .white : .black
    }

    private func circularUsageImage(
        isTemplate: Bool = true,
        showsExpirationProgress: Bool = true
    ) -> NSImage {
        let color: NSColor = isTemplate ? .labelColor : statusBarContentColor
        if let giftUsage = activeGiftUsage {
            let image = NSImage(size: NSSize(width: 18, height: 18))
            image.lockFocus()
            let rect = NSRect(x: 0, y: 0, width: 18, height: 18)
            drawCircularProgress(usageProgress(giftUsage), in: rect, color: color)
            if showsExpirationProgress {
                drawExpirationProgress(
                    resetDate: model.giftExpirationDate,
                    period: .month,
                    value: 1,
                    in: rect,
                    color: color
                )
            }
            image.unlockFocus()
            image.isTemplate = isTemplate
            image.accessibilityDescription = localized(
                "accessibility.gift_usage",
                giftUsage,
                localizedExpirationTime(model.giftExpirationTime ?? "--")
            )
            return image
        }

        let image = NSImage(size: NSSize(width: 40, height: 18))
        image.lockFocus()
        let totalRect = NSRect(x: 0, y: 0, width: 18, height: 18)
        let fiveHourRect = NSRect(x: 22, y: 0, width: 18, height: 18)
        drawCircularProgress(usageProgress(model.totalUsage), in: totalRect, color: color)
        if showsExpirationProgress {
            drawExpirationProgress(
                resetDate: model.totalResetDate,
                period: .month,
                value: 1,
                in: totalRect,
                color: color
            )
        }
        drawCircularProgress(usageProgress(model.fiveHourUsage), in: fiveHourRect, color: color)
        if showsExpirationProgress {
            drawExpirationProgress(
                resetDate: model.fiveHourResetDate,
                period: .hour,
                value: 5,
                in: fiveHourRect,
                color: color
            )
        }
        image.unlockFocus()
        image.isTemplate = isTemplate
        image.accessibilityDescription = localized(
            "accessibility.usage",
            model.totalUsage,
            model.fiveHourUsage
        )
        return image
    }

    private func usageProgress(_ usage: String) -> Double {
        let value = usage.replacingOccurrences(of: "%", with: "")
        guard let percentage = Double(value) else { return 0 }
        return min(max(percentage / 100, 0), 1)
    }

    private func drawExpirationProgress(
        resetDate: Date?,
        period: Calendar.Component,
        value: Int,
        in rect: NSRect,
        color: NSColor
    ) {
        guard let progress = expirationProgress(resetDate: resetDate, period: period, value: value) else { return }
        drawCircularProgress(
            progress,
            in: rect.insetBy(dx: 4.5, dy: 4.5),
            color: color,
            lineWidth: 2,
            trackInset: 1
        )
    }

    private func expirationProgress(
        resetDate: Date?,
        period: Calendar.Component,
        value: Int
    ) -> Double? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        guard let resetDate,
              let startDate = calendar.date(byAdding: period, value: -value, to: resetDate) else {
            return nil
        }
        let duration = resetDate.timeIntervalSince(startDate)
        guard duration > 0 else { return nil }
        let elapsed = Date().timeIntervalSince(startDate) / duration
        return min(max(elapsed, 0), 1)
    }

    private func drawCircularProgress(
        _ progress: Double,
        in rect: NSRect,
        color: NSColor,
        lineWidth: CGFloat = 2,
        trackInset: CGFloat = 2
    ) {
        let track = NSBezierPath(ovalIn: rect.insetBy(dx: trackInset, dy: trackInset))
        track.lineWidth = lineWidth
        color.withAlphaComponent(0.25).setStroke()
        track.stroke()
        guard progress > 0 else { return }

        let path = NSBezierPath()
        path.appendArc(
            withCenter: NSPoint(x: rect.midX, y: rect.midY),
            radius: min(rect.width, rect.height) / 2 - trackInset,
            startAngle: 90,
            endAngle: 90 - 360 * progress,
            clockwise: true
        )
        path.lineWidth = lineWidth
        path.lineCapStyle = .round
        color.setStroke()
        path.stroke()
    }

    private func circularAvatar(from source: NSImage) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        guard source.size.width > 0, source.size.height > 0 else { return source }

        let image = NSImage(size: size)
        image.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        NSBezierPath(ovalIn: NSRect(origin: .zero, size: size)).addClip()
        let scale = max(size.width / source.size.width, size.height / source.size.height)
        let drawSize = NSSize(width: source.size.width * scale, height: source.size.height * scale)
        let drawRect = NSRect(
            x: (size.width - drawSize.width) / 2,
            y: (size.height - drawSize.height) / 2,
            width: drawSize.width,
            height: drawSize.height
        )
        source.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1)
        image.unlockFocus()
        image.isTemplate = false
        image.accessibilityDescription = localized("accessibility.avatar")
        return image
    }

    func setUpdateAvailable(_ available: Bool) {
        isUpdateAvailable = available
        updateItem.title = localized(available ? "menu.update_available" : "menu.check_updates")
    }

    @objc private func refresh() {
        model.refresh()
    }

    @objc private func showHowToUse() {
        showHowToUseAction()
    }

    @objc private func showSettings() {
        openMainWindowAction()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
