import Combine
import Playgrounds
import SwiftUI
import WebKit

@MainActor
final class SubscriptionModel: NSObject, ObservableObject, WKNavigationDelegate {
    @Published private(set) var isLoading = true
    @Published private(set) var isLoginRequired = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var totalUsage = "--"
    @Published private(set) var totalResetTime = "--"
    @Published private(set) var totalResetDate: Date?
    @Published private(set) var fiveHourUsage = "--"
    @Published private(set) var fiveHourResetTime = "--"
    @Published private(set) var fiveHourResetDate: Date?
    @Published private(set) var giftUsage: String?
    @Published private(set) var giftExpirationTime: String?
    @Published private(set) var giftExpirationDate: Date?
    @Published private(set) var avatarURL: URL?

    private let subscriptionURL = URL(string: "https://www.kimi.com/settings/subscription")!
    private var backgroundWebView: WKWebView!
    private var refreshCancellable: AnyCancellable?
    private var refreshSettingsCancellable: AnyCancellable?
    private var currentRefreshInterval = UsageRefreshSettings.defaultInterval
    private var loadGeneration = 0

    override init() {
        super.init()

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        backgroundWebView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 1280, height: 800),
            configuration: configuration
        )
        backgroundWebView.navigationDelegate = self
        currentRefreshInterval = UsageRefreshSettings.interval
        startRefreshTimer()
        refreshSettingsCancellable = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshIntervalDidChange()
            }
        refresh()
    }

    private func startRefreshTimer() {
        refreshCancellable?.cancel()
        refreshCancellable = Timer.publish(every: currentRefreshInterval, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.refresh()
            }
    }

    private func refreshIntervalDidChange() {
        let interval = UsageRefreshSettings.interval
        guard interval != currentRefreshInterval else { return }
        currentRefreshInterval = interval
        startRefreshTimer()
    }

    func loginCompleted() {
        refresh()
    }

    func refresh() {
        Task {
            guard await hasValidKimiCookie() else {
                showLogin()
                return
            }
            openSubscriptionInBackground()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === backgroundWebView else { return }
        isLoading = false
        errorMessage = nil

        guard let url = webView.url, url.path.contains("/settings/subscription") else {
            showLogin()
            return
        }
        isLoginRequired = false
        readUsageWhenReady(generation: loadGeneration)
        readAvatarWhenReady(generation: loadGeneration)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationDidFail(error)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        navigationDidFail(error)
    }

    private func navigationDidFail(_ error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        isLoading = false
        errorMessage = error.localizedDescription
    }

    private func openSubscriptionInBackground() {
        loadGeneration += 1
        isLoginRequired = false
        isLoading = true
        errorMessage = nil
        backgroundWebView.load(URLRequest(url: subscriptionURL))
    }

    private func showLogin() {
        loadGeneration += 1
        isLoginRequired = true
        isLoading = false
        errorMessage = nil
        totalUsage = "--"
        totalResetTime = "--"
        totalResetDate = nil
        fiveHourUsage = "--"
        fiveHourResetTime = "--"
        fiveHourResetDate = nil
        giftUsage = nil
        giftExpirationTime = nil
        giftExpirationDate = nil
        avatarURL = nil
    }

    private func hasValidKimiCookie() async -> Bool {
        let store = backgroundWebView.configuration.websiteDataStore.httpCookieStore
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
        return cookies.contains { cookie in
            let isKimiDomain = cookie.domain == "kimi.com" || cookie.domain.hasSuffix(".kimi.com")
            let isValid = cookie.expiresDate.map { $0 > Date() } ?? true
            return isKimiDomain && isValid
        }
    }

    private static func resetDate(from resetTime: String, now: Date = Date()) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let absoluteDatePattern = #"\d{4}-\d{1,2}-\d{1,2}\s+\d{1,2}:\d{2}"#
        if let range = resetTime.range(of: absoluteDatePattern, options: .regularExpression),
           let date = formatter.date(from: String(resetTime[range])) {
            return date
        }

        let monthDayPattern = #"\d{1,2}-\d{1,2}\s+\d{1,2}:\d{2}"#
        if let range = resetTime.range(of: monthDayPattern, options: .regularExpression) {
            formatter.dateFormat = "MM-dd HH:mm"
            if let date = formatter.date(from: String(resetTime[range])) {
                let currentYear = calendar.component(.year, from: now)
                var components = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
                components.year = currentYear
                if let resetDate = calendar.date(from: components) {
                    if resetDate >= now { return resetDate }
                    components.year = currentYear + 1
                    return calendar.date(from: components)
                }
            }
        }

        let dateOnlyPatterns = [
            (#"\d{4}-\d{1,2}-\d{1,2}"#, "yyyy-MM-dd", true),
            (#"\d{4}/\d{1,2}/\d{1,2}"#, "yyyy/MM/dd", true),
            (#"\d{4}年\d{1,2}月\d{1,2}日"#, "yyyy年M月d日", true),
            (#"\d{1,2}-\d{1,2}"#, "MM-dd", false),
            (#"\d{1,2}/\d{1,2}"#, "MM/dd", false),
            (#"\d{1,2}月\d{1,2}日"#, "M月d日", false)
        ]
        for (pattern, format, includesYear) in dateOnlyPatterns {
            guard let range = resetTime.range(of: pattern, options: .regularExpression) else { continue }
            formatter.dateFormat = format
            guard let parsedDate = formatter.date(from: String(resetTime[range])) else { continue }
            var date = parsedDate
            if !includesYear {
                let currentYear = calendar.component(.year, from: now)
                var components = calendar.dateComponents([.month, .day], from: parsedDate)
                components.year = currentYear
                guard let currentYearDate = calendar.date(from: components) else { continue }
                date = currentYearDate
                if date < now {
                    components.year = currentYear + 1
                    guard let nextYearDate = calendar.date(from: components) else { continue }
                    date = nextYearDate
                }
            }
            return calendar.date(bySettingHour: 23, minute: 59, second: 59, of: date)
        }

        let relativePattern = #"(\d+(?:\.\d+)?)\s*(天|小时|分钟|分|秒|days?|d|hours?|hrs?|hr|h|minutes?|mins?|min|m|seconds?|secs?|sec|s)"#
        guard let regex = try? NSRegularExpression(
            pattern: relativePattern,
            options: [.caseInsensitive]
        ) else { return nil }
        let range = NSRange(resetTime.startIndex..<resetTime.endIndex, in: resetTime)
        let matches = regex.matches(in: resetTime, range: range)
        var interval: TimeInterval = 0
        for match in matches {
            guard let valueRange = Range(match.range(at: 1), in: resetTime),
                  let unitRange = Range(match.range(at: 2), in: resetTime),
                  let value = Double(resetTime[valueRange]) else { continue }
            switch resetTime[unitRange].lowercased() {
            case "天", "d", "day", "days": interval += value * 86_400
            case "小时", "h", "hr", "hrs", "hour", "hours": interval += value * 3_600
            case "分钟", "分", "m", "min", "mins", "minute", "minutes": interval += value * 60
            case "秒", "s", "sec", "secs", "second", "seconds": interval += value
            default: break
            }
        }
        return interval > 0 ? now.addingTimeInterval(interval) : nil
    }

    private func readUsageWhenReady(generation: Int) {
        Task {
            for attempt in 0..<4 {
                let delay: UInt64 = attempt == 0 ? 1_500_000_000 : 1_000_000_000
                try? await Task.sleep(nanoseconds: delay)
                guard generation == loadGeneration else { return }

                let script = """
                    (() => {
                        const lines = (document.body?.innerText || "")
                            .split("\\n")
                            .map(line => line.trim())
                            .filter(line => line.length > 0);

                        function sectionFor(pattern) {
                            const index = lines.findIndex(line => pattern.test(line));
                            if (index < 0) return [];
                            const nextSection = lines.slice(index + 1).findIndex(line =>
                                /5[\\s-]*(?:小时|hours?)|7\\s*(?:天|days?)|总使用量|total usage|赠送额度|gift\\s*credits?|bonus\\s*credits?/i.test(line)
                            );
                            const end = nextSection < 0
                                ? Math.min(lines.length, index + 12)
                                : index + 1 + nextSection;
                            return lines.slice(index, end);
                        }

                        function usageIn(section) {
                            const match = section.join(" ").match(/(\\d+(?:\\.\\d+)?)\\s*%/);
                            return match ? `${match[1]}%` : null;
                        }

                        function resetIn(section) {
                            return section.find(line => /重置|重设|Reset/i.test(line)) || null;
                        }

                        function expirationIn(section) {
                            return section.find(line => /有效期|到期|截止|Expir/i.test(line)) || null;
                        }

                        const totalSection = sectionFor(/总使用量|total usage/i);
                        const fiveHourSection = sectionFor(/5[\\s-]*(?:小时|hours?)/i);
                        const giftSection = sectionFor(/赠送额度|gift\\s*credits?|bonus\\s*credits?/i);
                        return {
                            total: usageIn(totalSection),
                            totalReset: resetIn(totalSection),
                            fiveHour: usageIn(fiveHourSection),
                            fiveHourReset: resetIn(fiveHourSection),
                            gift: usageIn(giftSection),
                            giftExpiration: expirationIn(giftSection)
                        };
                    })()
                    """

                guard let result = try? await backgroundWebView.evaluateJavaScript(script),
                      let values = result as? [String: Any] else { continue }
                let total = values["total"] as? String
                let fiveHour = values["fiveHour"] as? String
                if let total { totalUsage = total }
                if let fiveHour { fiveHourUsage = fiveHour }
                if let reset = values["totalReset"] as? String {
                    totalResetTime = reset
                    totalResetDate = Self.resetDate(from: reset)
                }
                if let reset = values["fiveHourReset"] as? String {
                    fiveHourResetTime = reset
                    fiveHourResetDate = Self.resetDate(from: reset)
                }
                if total != nil && fiveHour != nil {
                    giftUsage = values["gift"] as? String
                    if let expiration = values["giftExpiration"] as? String {
                        giftExpirationTime = expiration
                        giftExpirationDate = Self.resetDate(from: expiration)
                    } else {
                        giftExpirationTime = nil
                        giftExpirationDate = nil
                    }
                    return
                }
            }
            if generation == loadGeneration {
                showLogin()
            }
        }
    }

    private func readAvatarWhenReady(generation: Int) {
        Task {
            for attempt in 0..<4 {
                let delay: UInt64 = attempt == 0 ? 1_500_000_000 : 1_000_000_000
                try? await Task.sleep(nanoseconds: delay)
                guard generation == loadGeneration else { return }

                let script = """
                    const token = localStorage.getItem("access_token");
                    if (!token) return null;
                    const response = await fetch("/api/user", {
                        credentials: "include",
                        headers: { Authorization: `Bearer ${token}` }
                    });
                    if (!response.ok) return null;
                    const user = await response.json();
                    return typeof user.avatar === "string" && user.avatar.length > 0
                        ? user.avatar
                        : null;
                    """
                let result: Any? = await withCheckedContinuation { continuation in
                    backgroundWebView.callAsyncJavaScript(
                        script,
                        arguments: [:],
                        in: nil,
                        in: .page
                    ) { result in
                        continuation.resume(returning: try? result.get())
                    }
                }
                guard generation == loadGeneration else { return }
                if let avatar = result as? String, let url = URL(string: avatar) {
                    avatarURL = url
                    return
                }
            }
        }
    }
}

struct LoginWebView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        webView.load(URLRequest(url: URL(string: "https://www.kimi.com/")!))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}
}

struct ContentView: View {
    @ObservedObject var model: SubscriptionModel
    @AppStorage(AppLanguage.storageKey) private var appLanguage = AppLanguage.preferred.rawValue

    var body: some View {
        ZStack {
            if model.isLoginRequired {
                LoginWebView()

                VStack {
                    Spacer()
                    HStack(spacing: 16) {
                        Text(localized("main.sign_in_prompt"))
                        Button(localized("main.login_completed"), action: model.loginCompleted)
                    }
                    .padding(16)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.bottom, 20)
                }
            } else {
                VStack(spacing: 24) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.green)
                    Text(localized("main.auto_refresh"))
                        .font(.title2)
                    HStack(spacing: 24) {
                        VStack {
                            Text(localized("main.total_usage"))
                                .foregroundStyle(.secondary)
                            Text(model.totalUsage)
                                .font(.title)
                            Text(localizedResetTime(model.totalResetTime))
                                .foregroundStyle(.secondary)
                        }
                        VStack {
                            Text(localized("main.five_hour_usage"))
                                .foregroundStyle(.secondary)
                            Text(model.fiveHourUsage)
                                .font(.title)
                            Text(localizedResetTime(model.fiveHourResetTime))
                                .foregroundStyle(.secondary)
                        }
                        if let giftUsage = model.giftUsage {
                            VStack {
                                Text(localized("main.gift_usage"))
                                    .foregroundStyle(.secondary)
                                Text(giftUsage)
                                    .font(.title)
                                Text(localized(
                                    "main.gift_expiration",
                                    localizedExpirationTime(model.giftExpirationTime ?? "--")
                                ))
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button(localized("main.refresh_now"), action: model.refresh)
                }
            }

            if model.isLoading, !model.isLoginRequired {
                ProgressView()
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }

            if let errorMessage = model.errorMessage {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                    Text(errorMessage)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    Button(localized("common.retry"), action: model.refresh)
                        .keyboardShortcut("r")
                }
                .padding(32)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.locale, Locale(identifier: appLanguage))
    }
}

#Preview {
    ContentView(model: SubscriptionModel())
}

#Playground {
    _ = 1 + 2
}
