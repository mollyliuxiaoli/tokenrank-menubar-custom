import AppKit
import Foundation

struct UsageRow: Decodable {
    let date: String
    let tool: String
    let model: String?
    let normalized: Double
    let input: Double?
    let output: Double?
    let cacheRead: Double?
    let cacheWrite: Double?

    enum CodingKeys: String, CodingKey {
        case date
        case tool
        case model
        case normalized
        case input
        case output
        case cacheRead = "cache_read"
        case cacheWrite = "cache_write"
    }

    var totalTokens: Double {
        let inputTokens = input ?? 0
        let outputTokens = output ?? 0
        let cacheReadTokens = cacheRead ?? 0
        let cacheWriteTokens = cacheWrite ?? 0
        let rawTotal = inputTokens + outputTokens + cacheReadTokens + cacheWriteTokens
        return rawTotal > 0 ? rawTotal : normalized
    }
}

struct OpenTokenPreviewResponse: Decodable {
    let rows: [UsageRow]
}

struct UsageItem {
    let name: String
    let total: Double
}

struct UsageSummary {
    let date: String
    let rows: [UsageRow]

    var total: Double {
        rows.reduce(0) { $0 + $1.totalTokens }
    }

    var tools: [UsageItem] {
        grouped { $0.tool }
    }

    var models: [UsageItem] {
        grouped { row in
            let value = row.model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return value.isEmpty ? "unknown" : value
        }
    }

    private func grouped(_ key: (UsageRow) -> String) -> [UsageItem] {
        var totals: [String: Double] = [:]

        for row in rows where row.totalTokens > 0 {
            totals[key(row), default: 0] += row.totalTokens
        }

        return totals
            .map { UsageItem(name: $0.key, total: $0.value) }
            .sorted { $0.total == $1.total ? $0.name < $1.name : $0.total > $1.total }
    }
}

struct AppConfig: Decodable {
    let userId: Int?
    let refreshSeconds: TimeInterval?
}

struct Snapshot {
    let local: UsageSummary?
    let remote: RemoteSnapshot?
    let codexQuota: CodexQuotaSnapshot?
}

struct LeaderboardResponse: Decodable {
    let status: Int
    let entries: [LeaderboardEntry]
    let myRank: MyRankEntry?
    let totalMembers: Int?
}

struct LeaderboardEntry: Decodable {
    let rank: Int
    let userId: Int
    let name: String
    let score: Double
    let cost: Double?
    let byTool: [String: Double]?
}

struct MyRankEntry: Decodable {
    let rank: Int
    let score: Double
    let cost: Double?
}

struct BoardResponse: Decodable {
    let status: Int
    let boards: [String]?
}

struct RemoteSnapshot {
    let totalEntries: [LeaderboardEntry]
    let toolEntries: [String: LeaderboardEntry]
    let userId: Int?
    let exactRank: LeaderboardEntry?
    let totalMembers: Int?

    var me: LeaderboardEntry? {
        if let exactRank {
            return exactRank
        }

        guard let userId else {
            return nil
        }

        return totalEntries.first { $0.userId == userId }
    }
}

struct CodexQuotaWindow {
    let label: String
    let remainingPercent: Double
    let windowMinutes: Double
    let resetsAt: Date?
}

struct CodexQuotaSnapshot {
    let planType: String?
    let primary: CodexQuotaWindow?
    let secondary: CodexQuotaWindow?
    let updatedAt: Date?
    let source: String
    let isFresh: Bool
}

struct CodexAuthFile: Decodable {
    struct Tokens: Decodable {
        let accessToken: String?
        let accountId: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case accountId = "account_id"
        }
    }

    let tokens: Tokens?
}

struct CodexUsageAPIResponse: Decodable {
    struct RateLimit: Decodable {
        let primaryWindow: Window?
        let secondaryWindow: Window?

        enum CodingKeys: String, CodingKey {
            case primaryWindow = "primary_window"
            case secondaryWindow = "secondary_window"
        }
    }

    struct Window: Decodable {
        let usedPercent: Double
        let resetAt: Double
        let limitWindowSeconds: Double

        enum CodingKeys: String, CodingKey {
            case usedPercent = "used_percent"
            case resetAt = "reset_at"
            case limitWindowSeconds = "limit_window_seconds"
        }
    }

    let planType: String?
    let rateLimit: RateLimit?

    enum CodingKeys: String, CodingKey {
        case planType = "plan_type"
        case rateLimit = "rate_limit"
    }
}

enum ConfigStore {
    static var path: String {
        "\(NSHomeDirectory())/.tokenrank-menubar/config.json"
    }

    static var codexQuotaCachePath: String {
        "\(NSHomeDirectory())/.tokenrank-menubar/codex-quota-cache.json"
    }

    static func read() -> AppConfig {
        guard let data = FileManager.default.contents(atPath: path) else {
            return AppConfig(userId: nil, refreshSeconds: nil)
        }

        return (try? JSONDecoder().decode(AppConfig.self, from: data)) ?? AppConfig(userId: nil, refreshSeconds: nil)
    }
}

enum OpenTokenReader {
    static func readToday() throws -> UsageSummary {
        let date = localDateKey()
        let data = try runOpenToken(arguments: ["preview", "--json", "--since", date])
        let rows = try decodePreviewRows(from: data)
            .filter { $0.date == date && $0.totalTokens > 0 }

        return UsageSummary(date: date, rows: rows)
    }

    private static func decodePreviewRows(from data: Data) throws -> [UsageRow] {
        let decoder = JSONDecoder()

        if let rows = try? decoder.decode([UsageRow].self, from: data) {
            return rows
        }

        return try decoder.decode(OpenTokenPreviewResponse.self, from: data).rows
    }

    private static func runOpenToken(arguments: [String]) throws -> Data {
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()

        if let explicit = explicitOpenTokenPath() {
            process.executableURL = URL(fileURLWithPath: explicit)
            process.arguments = arguments
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["opentoken"] + arguments
            process.environment = environmentWithUserBin()
        }

        process.standardOutput = stdout
        process.standardError = stderr

        try process.run()

        let deadline = Date().addingTimeInterval(30)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }

        if process.isRunning {
            process.terminate()
            Thread.sleep(forTimeInterval: 0.2)
            if process.isRunning {
                process.interrupt()
            }
            throw NSError(domain: "TokenRankMenuBar", code: -3, userInfo: [
                NSLocalizedDescriptionKey: "opentoken timed out"
            ])
        }

        let output = stdout.fileHandleForReading.readDataToEndOfFile()

        if process.terminationStatus == 0 {
            return output
        }

        let errorData = stderr.fileHandleForReading.readDataToEndOfFile()
        let message = String(data: errorData, encoding: .utf8) ?? "opentoken failed"
        throw NSError(domain: "TokenRankMenuBar", code: Int(process.terminationStatus), userInfo: [
            NSLocalizedDescriptionKey: message
        ])
    }

    private static func explicitOpenTokenPath() -> String? {
        let candidates = [
            "\(NSHomeDirectory())/.local/bin/opentoken",
            "/opt/homebrew/bin/opentoken",
            "/usr/local/bin/opentoken"
        ]

        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func environmentWithUserBin() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let prefix = "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin"
        env["PATH"] = "\(prefix):\(env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")"

        return env
    }
}

enum RemoteRankReader {
    static func read(config: AppConfig) throws -> RemoteSnapshot {
        let totalResponse = try readLeaderboard(board: "total", userId: config.userId)
        let total = totalResponse.entries
        var toolEntries: [String: LeaderboardEntry] = [:]
        var exactRank = totalResponse.myRank.map { rank in
            LeaderboardEntry(
                rank: rank.rank,
                userId: config.userId ?? 0,
                name: "我",
                score: rank.score,
                cost: rank.cost,
                byTool: nil
            )
        }

        if let userId = config.userId {
            if let codexRank = try? readLeaderboard(board: "codex", userId: userId).myRank {
                toolEntries["codex"] = LeaderboardEntry(
                    rank: codexRank.rank,
                    userId: userId,
                    name: "我",
                    score: codexRank.score,
                    cost: nil,
                    byTool: ["codex": codexRank.score]
                )
            }

            if exactRank == nil, let inList = total.first(where: { $0.userId == userId }) {
                exactRank = inList
            }
        }

        return RemoteSnapshot(
            totalEntries: total,
            toolEntries: toolEntries,
            userId: config.userId,
            exactRank: exactRank,
            totalMembers: totalResponse.totalMembers
        )
    }

    private static func readLeaderboard(board: String, userId: Int?) throws -> LeaderboardResponse {
        let escapedBoard = board.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? board
        let me = userId.map { "&me=\($0)" } ?? ""
        let url = URL(string: "https://scys.com/tokenrank/api/subapp/leaderboard?board=\(escapedBoard)&range=today&limit=1\(me)")!
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        let data = try runRequest(request)

        return try JSONDecoder().decode(LeaderboardResponse.self, from: data)
    }

    private static func runRequest(_ request: URLRequest) throws -> Data {
        let semaphore = DispatchSemaphore(value: 0)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 4
        let session = URLSession(configuration: configuration)
        var result: Result<Data, Error>!

        let task = session.dataTask(with: request) { data, response, error in
            defer { semaphore.signal() }

            if let error {
                result = .failure(error)
                return
            }

            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let data else {
                result = .failure(NSError(domain: "TokenRankMenuBar", code: -1, userInfo: [
                    NSLocalizedDescriptionKey: "leaderboard request failed"
                ]))
                return
            }

            result = .success(data)
        }

        task.resume()

        if semaphore.wait(timeout: .now() + 4) == .timedOut {
            task.cancel()
            session.invalidateAndCancel()
            throw NSError(domain: "TokenRankMenuBar", code: -2, userInfo: [
                NSLocalizedDescriptionKey: "leaderboard request timed out"
            ])
        }

        session.invalidateAndCancel()
        return try result.get()
    }
}

enum CodexQuotaReader {
    static func readLatest() -> CodexQuotaSnapshot? {
        if readAuthFile() != nil {
            if let api = readOAuthUsage() {
                writeCache(api)
                return api
            }

            return readCachedQuota()
        }

        if let configured = readConfiguredQuota() {
            return configured
        }

        let roots = [
            URL(fileURLWithPath: "\(NSHomeDirectory())/.codex/sessions"),
            URL(fileURLWithPath: "\(NSHomeDirectory())/.codex/archived_sessions")
        ]
        let files = roots.flatMap(jsonlFiles)
            .compactMap { url -> (URL, Date)? in
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                return (url, values?.contentModificationDate ?? .distantPast)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(80)
            .map(\.0)

        for file in files {
            if let snapshot = readLatest(from: file), snapshot.isFresh {
                return snapshot
            }
        }

        return nil
    }

    private static func readOAuthUsage() -> CodexQuotaSnapshot? {
        guard let auth = readAuthFile(),
              let accessToken = auth.tokens?.accessToken,
              !accessToken.isEmpty else {
            return nil
        }

        let urls = [
            "https://chatgpt.com/backend-api/wham/usage"
        ].compactMap(URL.init(string:))

        for url in urls {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 4
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("TokenRankMenuBar", forHTTPHeaderField: "User-Agent")

            if let accountId = auth.tokens?.accountId, !accountId.isEmpty {
                request.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-Id")
            }

            guard let data = runRequest(request),
                  let response = try? JSONDecoder().decode(CodexUsageAPIResponse.self, from: data) else {
                continue
            }

            let updatedAt = Date()

            let windows = normalizedAPIWindows(response.rateLimit)
            return CodexQuotaSnapshot(
                planType: response.planType,
                primary: windows.primary,
                secondary: windows.secondary,
                updatedAt: updatedAt,
                source: "Codex",
                isFresh: true
            )
        }

        return nil
    }

    private static func readAuthFile() -> CodexAuthFile? {
        let codexHome = ProcessInfo.processInfo.environment["CODEX_HOME"]
            .flatMap { $0.isEmpty ? nil : $0 }
            ?? "\(NSHomeDirectory())/.codex"
        let path = "\(codexHome)/auth.json"

        guard let data = FileManager.default.contents(atPath: path) else {
            return nil
        }

        return try? JSONDecoder().decode(CodexAuthFile.self, from: data)
    }

    private static func runRequest(_ request: URLRequest) -> Data? {
        let semaphore = DispatchSemaphore(value: 0)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 5
        let session = URLSession(configuration: configuration)
        var result: Data?

        let task = session.dataTask(with: request) { data, response, _ in
            defer { semaphore.signal() }

            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let data else {
                return
            }

            result = data
        }

        task.resume()

        if semaphore.wait(timeout: .now() + 5) == .timedOut {
            task.cancel()
        }

        session.invalidateAndCancel()
        return result
    }

    private static func apiWindow(_ value: CodexUsageAPIResponse.Window?) -> CodexQuotaWindow? {
        guard let value else {
            return nil
        }

        let windowMinutes = value.limitWindowSeconds / 60
        let remaining = max(0, min(100, 100 - value.usedPercent))

        return CodexQuotaWindow(
            label: quotaWindowLabel(minutes: windowMinutes),
            remainingPercent: remaining,
            windowMinutes: windowMinutes,
            resetsAt: Date(timeIntervalSince1970: value.resetAt)
        )
    }

    private static func normalizedAPIWindows(_ rateLimit: CodexUsageAPIResponse.RateLimit?) -> (primary: CodexQuotaWindow?, secondary: CodexQuotaWindow?) {
        let windows = [
            apiWindow(rateLimit?.primaryWindow),
            apiWindow(rateLimit?.secondaryWindow)
        ].compactMap { $0 }

        let short = windows
            .filter { $0.windowMinutes <= 6 * 60 }
            .sorted { $0.windowMinutes < $1.windowMinutes }
            .first
        let weekly = windows
            .filter { $0.windowMinutes >= 6 * 24 * 60 }
            .sorted { $0.windowMinutes > $1.windowMinutes }
            .first

        if let short {
            return (short, weekly)
        }

        if let weekly {
            return (weekly, nil)
        }

        return (windows.first, windows.dropFirst().first)
    }

    private static func writeCache(_ snapshot: CodexQuotaSnapshot) {
        var object: [String: Any] = [
            "updatedAt": isoDateFormatter.string(from: snapshot.updatedAt ?? Date())
        ]
        if let planType = snapshot.planType {
            object["planType"] = planType
        }
        if let primary = cacheWindow(snapshot.primary) {
            object["primary"] = primary
        }
        if let secondary = cacheWindow(snapshot.secondary) {
            object["secondary"] = secondary
        }

        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }

        let url = URL(fileURLWithPath: ConfigStore.codexQuotaCachePath)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url)
    }

    private static func readCachedQuota() -> CodexQuotaSnapshot? {
        guard let data = FileManager.default.contents(atPath: ConfigStore.codexQuotaCachePath),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let updatedAt = parseISODate(object["updatedAt"] as? String),
              Date().timeIntervalSince(updatedAt) < 2 * 60 * 60 else {
            return nil
        }

        return CodexQuotaSnapshot(
            planType: object["planType"] as? String,
            primary: cachedWindow(object["primary"] as? [String: Any]),
            secondary: cachedWindow(object["secondary"] as? [String: Any]),
            updatedAt: updatedAt,
            source: "Codex 缓存",
            isFresh: true
        )
    }

    private static func cacheWindow(_ window: CodexQuotaWindow?) -> [String: Any]? {
        guard let window else {
            return nil
        }

        var object: [String: Any] = [
            "label": window.label,
            "remainingPercent": window.remainingPercent,
            "windowMinutes": window.windowMinutes
        ]
        if let resetsAt = window.resetsAt {
            object["resetsAt"] = isoDateFormatter.string(from: resetsAt)
        }
        return object
    }

    private static func cachedWindow(_ value: [String: Any]?) -> CodexQuotaWindow? {
        guard let value,
              let label = value["label"] as? String,
              let remainingPercent = number(value["remainingPercent"]),
              let windowMinutes = number(value["windowMinutes"]) else {
            return nil
        }

        return CodexQuotaWindow(
            label: label,
            remainingPercent: max(0, min(100, remainingPercent)),
            windowMinutes: windowMinutes,
            resetsAt: parseISODate(value["resetsAt"] as? String)
        )
    }

    private static func readConfiguredQuota() -> CodexQuotaSnapshot? {
        guard let data = FileManager.default.contents(atPath: ConfigStore.path),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let quota = object["codexQuota"] as? [String: Any] else {
            return nil
        }

        let updatedAt = (quota["updatedAt"] as? String).flatMap { isoDateFormatter.date(from: $0) } ?? Date()

        return CodexQuotaSnapshot(
            planType: quota["planType"] as? String,
            primary: configuredWindow(from: quota["primary"] as? [String: Any], label: "5 小时", minutes: 300),
            secondary: configuredWindow(from: quota["secondary"] as? [String: Any], label: "1 周", minutes: 10_080),
            updatedAt: updatedAt,
            source: "配置",
            isFresh: Date().timeIntervalSince(updatedAt) < 12 * 60 * 60
        )
    }

    private static func configuredWindow(from value: [String: Any]?, label: String, minutes: Double) -> CodexQuotaWindow? {
        guard let value else {
            return nil
        }

        let remaining = number(value["remainingPercent"]) ?? number(value["remaining"]) ?? 0
        let resetsAt = (value["resetsAt"] as? String).flatMap { isoDateFormatter.date(from: $0) }

        return CodexQuotaWindow(
            label: label,
            remainingPercent: max(0, min(100, remaining)),
            windowMinutes: minutes,
            resetsAt: resetsAt
        )
    }

    private static func jsonlFiles(root: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return enumerator.compactMap { item in
            guard let url = item as? URL, url.pathExtension == "jsonl" else {
                return nil
            }

            return url
        }
    }

    private static func readLatest(from file: URL) -> CodexQuotaSnapshot? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else {
            return nil
        }

        for line in text.split(separator: "\n").reversed() {
            guard let data = String(line).data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let payload = object["payload"] as? [String: Any],
                  let limits = payload["rate_limits"] as? [String: Any] else {
                continue
            }

            let timestamp = (object["timestamp"] as? String).flatMap { isoDateFormatter.date(from: $0) }

            guard limits["limit_id"] as? String == "codex" else {
                continue
            }

            let isFresh = timestamp.map { Date().timeIntervalSince($0) < 6 * 60 * 60 } ?? false

            return CodexQuotaSnapshot(
                planType: limits["plan_type"] as? String,
                primary: window(from: limits["primary"] as? [String: Any]),
                secondary: window(from: limits["secondary"] as? [String: Any]),
                updatedAt: timestamp,
                source: "Codex 日志",
                isFresh: isFresh
            )
        }

        return nil
    }

    private static func window(from value: [String: Any]?) -> CodexQuotaWindow? {
        guard let value,
              let usedPercent = number(value["used_percent"]),
              let windowMinutes = number(value["window_minutes"]) else {
            return nil
        }

        let resetsAt = number(value["resets_at"]).map { Date(timeIntervalSince1970: $0) }
        let remaining = max(0, min(100, 100 - usedPercent))

        return CodexQuotaWindow(
            label: quotaWindowLabel(minutes: windowMinutes),
            remainingPercent: remaining,
            windowMinutes: windowMinutes,
            resetsAt: resetsAt
        )
    }

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? Double {
            return value
        }

        if let value = value as? Int {
            return Double(value)
        }

        if let value = value as? String {
            return Double(value)
        }

        return nil
    }
}

final class QuotaCardView: NSView {
    private let quota: CodexQuotaSnapshot

    init(quota: CodexQuotaSnapshot) {
        self.quota = quota
        super.init(frame: NSRect(x: 0, y: 0, width: 330, height: 154))
    }

    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawBackground()
        drawHeader()
        drawGauge()
        drawRows()
    }

    private func drawBackground() {
        NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.14, alpha: 1).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 4), xRadius: 10, yRadius: 10).fill()
    }

    private func drawHeader() {
        NSColor.systemGreen.setFill()
        NSBezierPath(ovalIn: NSRect(x: 18, y: 20, width: 11, height: 11)).fill()

        drawText(
            "Codex 额度",
            at: NSPoint(x: 36, y: 15),
            font: .boldSystemFont(ofSize: 13),
            color: .white
        )

        let plan = planLabel(quota.planType)
        drawText(
            plan,
            at: NSPoint(x: 274, y: 15),
            font: .boldSystemFont(ofSize: 12),
            color: .white,
            alignment: .right,
            width: 40
        )
    }

    private func drawGauge() {
        let remaining = quota.primary?.remainingPercent ?? 0
        let center = NSPoint(x: 70, y: 88)
        let radius: CGFloat = 36
        let lineWidth: CGFloat = 10
        let rect = NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)

        NSColor(calibratedWhite: 1, alpha: 0.12).setStroke()
        let base = NSBezierPath(ovalIn: rect)
        base.lineWidth = lineWidth
        base.stroke()

        NSColor.systemGreen.setStroke()
        let arc = NSBezierPath()
        arc.lineWidth = lineWidth
        arc.lineCapStyle = .round
        arc.appendArc(
            withCenter: center,
            radius: radius,
            startAngle: -90,
            endAngle: -90 + CGFloat(remaining / 100 * 360),
            clockwise: false
        )
        arc.stroke()

        drawText(
            "\(Int(remaining.rounded()))%",
            at: NSPoint(x: 44, y: 76),
            font: .boldSystemFont(ofSize: 24),
            color: .white,
            alignment: .center,
            width: 52
        )
        drawText(
            quota.primary?.label ?? "5 小时",
            at: NSPoint(x: 45, y: 105),
            font: .systemFont(ofSize: 11),
            color: NSColor(calibratedWhite: 1, alpha: 0.68),
            alignment: .center,
            width: 50
        )
    }

    private func drawRows() {
        let rows = [
            quota.primary.map { ($0.label, "\(Int($0.remainingPercent.rounded()))%", resetLabel($0.resetsAt)) },
            quota.secondary.map { ($0.label, "\(Int($0.remainingPercent.rounded()))%", resetLabel($0.resetsAt)) },
            ("套餐", planLabel(quota.planType), quota.updatedAt.map { timeFormatter.string(from: $0) } ?? "")
        ].compactMap { $0 }

        for (index, row) in rows.enumerated() {
            let y = CGFloat(54 + index * 34)
            drawRoundedRow(y: y)
            drawText(row.0, at: NSPoint(x: 144, y: y + 9), font: .systemFont(ofSize: 12), color: rowLabelColor)
            drawText(row.1, at: NSPoint(x: 236, y: y + 8), font: .boldSystemFont(ofSize: 12), color: .white, alignment: .right, width: 46)
            drawText(row.2, at: NSPoint(x: 288, y: y + 9), font: .systemFont(ofSize: 10), color: rowLabelColor, alignment: .right, width: 32)
        }
    }

    private func drawRoundedRow(y: CGFloat) {
        NSColor(calibratedRed: 0.14, green: 0.16, blue: 0.19, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 136, y: y, width: 184, height: 26), xRadius: 6, yRadius: 6).fill()
    }

    private func drawText(
        _ text: String,
        at point: NSPoint,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment = .left,
        width: CGFloat = 180
    ) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        (text as NSString).draw(
            in: NSRect(x: point.x, y: point.y, width: width, height: 22),
            withAttributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraph
            ]
        )
    }

    private var rowLabelColor: NSColor {
        NSColor(calibratedWhite: 1, alpha: 0.62)
    }
}

final class DashboardPanelView: NSView {
    private var snapshot: Snapshot?
    private var lastUpdated: Date?
    private var isRefreshing: Bool
    private var refreshMessage: String?
    private var liveRefreshMessage: String?
    private weak var refreshButton: NSButton?
    private let onRefresh: (@escaping (Bool) -> Void) -> Void
    private let onOpenLeaderboard: () -> Void
    private let onOpenConfig: () -> Void
    private let onQuit: () -> Void

    init(
        snapshot: Snapshot?,
        lastUpdated: Date?,
        isRefreshing: Bool,
        refreshMessage: String?,
        onRefresh: @escaping (@escaping (Bool) -> Void) -> Void,
        onOpenLeaderboard: @escaping () -> Void,
        onOpenConfig: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.snapshot = snapshot
        self.lastUpdated = lastUpdated
        self.isRefreshing = isRefreshing
        self.refreshMessage = refreshMessage
        self.onRefresh = onRefresh
        self.onOpenLeaderboard = onOpenLeaderboard
        self.onOpenConfig = onOpenConfig
        self.onQuit = onQuit
        super.init(frame: NSRect(x: 0, y: 0, width: 390, height: 500))
        wantsLayer = true
        layer?.backgroundColor = panelBackground.cgColor
        addActionButtons()
    }

    func update(snapshot: Snapshot?, lastUpdated: Date?, isRefreshing: Bool, refreshMessage: String?) {
        self.snapshot = snapshot
        self.lastUpdated = lastUpdated
        self.isRefreshing = isRefreshing
        self.refreshMessage = refreshMessage
        if let refreshButton {
            refreshButton.isEnabled = !isRefreshing
            setButtonTitle(refreshButton, title: refreshButtonTitle, isRefresh: true)
        }
        needsDisplay = true
    }

    required init?(coder: NSCoder) {
        nil
    }

    override var isFlipped: Bool {
        true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawBackground()
        drawQuotaBlock()
        drawRankBlock()
        drawLocalUsageBlock()
        drawMetricSections()
        drawFooter()
    }

    private func drawBackground() {
        panelBackground.setFill()
        bounds.fill()
        NSColor(calibratedWhite: 1, alpha: 0.10).setStroke()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 12, yRadius: 12)
        border.lineWidth = 1
        border.stroke()
    }

    private func drawQuotaBlock() {
        drawStatusDot(x: 20, y: 20)
        drawText("Codex 套餐", x: 38, y: 14, font: .boldSystemFont(ofSize: 13), color: primaryText)

        guard let quota = snapshot?.codexQuota else {
            drawText("未读取到可信额度", x: 190, y: 14, font: .systemFont(ofSize: 11), color: secondaryText, alignment: .right, width: 128)
            drawEmptyGauge()
            drawQuotaRow(y: 56, label: "5 小时", value: "--", detail: "未同步")
            drawQuotaRow(y: 90, label: "1 周", value: "--", detail: "未同步")
            drawQuotaRow(y: 124, label: "套餐", value: "--", detail: "")
            return
        }

        drawText(planLabel(quota.planType), x: 332, y: 14, font: .boldSystemFont(ofSize: 12), color: accentGreen, alignment: .right, width: 38)
        let primaryLabel = quota.primary?.label ?? "额度"
        let secondaryLabel = quota.secondary?.label ?? "1 周"
        drawGauge(percent: quota.primary?.remainingPercent ?? 0, subtitle: "\(primaryLabel)剩余")
        drawQuotaRow(y: 56, label: primaryLabel, value: percentText(quota.primary), detail: quotaWindowRangeText(quota.primary))
        drawQuotaRow(y: 90, label: secondaryLabel, value: percentText(quota.secondary), detail: quotaWindowRangeText(quota.secondary))
        drawQuotaRow(y: 124, label: "来源", value: quota.source, detail: quota.updatedAt.map { timeFormatter.string(from: $0) } ?? "")
    }

    private func drawLocalUsageBlock() {
        let y: CGFloat = 258
        drawSeparator(y: y - 10)

        if let local = snapshot?.local, local.total > 0 {
            drawText("本机今日用量", x: 18, y: y, font: .systemFont(ofSize: 12), color: secondaryText)
            drawText(formatCount(local.total), x: 200, y: y - 4, font: .boldSystemFont(ofSize: 20), color: accentGreen, alignment: .right, width: 158)
            drawText("来自 OpenToken 本地统计", x: 18, y: y + 24, font: .systemFont(ofSize: 11), color: secondaryText)
            drawText("\(local.rows.count) 条记录", x: 18, y: y + 44, font: .systemFont(ofSize: 11), color: secondaryText)
        } else {
            drawText("本机今日用量", x: 18, y: y, font: .boldSystemFont(ofSize: 13), color: .white)
            drawText("今日暂无 Token 记录", x: 18, y: y + 24, font: .systemFont(ofSize: 11), color: secondaryText)
        }
    }

    private func drawRankBlock() {
        let y: CGFloat = 176
        drawSeparator(y: y - 10)

        if let me = snapshot?.remote?.me {
            drawText("我的今日排名", x: 18, y: y, font: .systemFont(ofSize: 12), color: secondaryText)
            drawText("#\(me.rank)", x: 120, y: y - 4, font: .boldSystemFont(ofSize: 20), color: primaryText, alignment: .right, width: 72)
            drawText(formatCount(me.score), x: 220, y: y, font: .boldSystemFont(ofSize: 14), color: accentGreen, alignment: .right, width: 140)
            drawText("生财账号：\(me.name)", x: 18, y: y + 24, font: .systemFont(ofSize: 11), color: secondaryText, width: 220)
            if let codexPercent = codexQuotaPercentText(snapshot?.codexQuota) {
                drawText("Codex 用量：\(codexPercent)", x: 216, y: y + 24, font: .systemFont(ofSize: 11, weight: .medium), color: accentGreen, alignment: .right, width: 144)
            }
            if let cost = me.cost {
                drawText("估算成本：$\(formatCost(cost))", x: 18, y: y + 44, font: .systemFont(ofSize: 11), color: secondaryText)
            }
            if let codexDetail = codexQuotaDetailText(snapshot?.codexQuota) {
                drawText(codexDetail, x: 142, y: y + 44, font: .systemFont(ofSize: 11), color: secondaryText, alignment: .right, width: 220)
            }
        } else if snapshot?.remote?.userId != nil {
            drawText("生财排名", x: 18, y: y, font: .boldSystemFont(ofSize: 13), color: .white)
            drawText("今日榜未匹配到 userId", x: 18, y: y + 24, font: .systemFont(ofSize: 11), color: secondaryText)
            drawText("OpenToken 上报后会自动出现", x: 18, y: y + 44, font: .systemFont(ofSize: 11), color: secondaryText)
        } else {
            drawText("生财排名", x: 18, y: y, font: .boldSystemFont(ofSize: 13), color: .white)
            drawText("未配置 userId", x: 18, y: y + 24, font: .systemFont(ofSize: 11), color: secondaryText)
        }
    }

    private func drawMetricSections() {
        var y: CGFloat = 340
        let maxY = bounds.height - 84

        if let byTool = snapshot?.remote?.me?.byTool, !byTool.isEmpty {
            drawCompactSection(title: "远端工具", items: usageItems(from: byTool), y: &y, maxY: maxY)
        }

        if let local = snapshot?.local, local.total > 0 {
            drawCompactSection(title: "本机今日新增", items: local.tools, y: &y, maxY: maxY)
            drawCompactSection(title: "本机模型", items: local.models, y: &y, maxY: maxY)
        }
    }

    private func drawFooter() {
        drawSeparator(y: bounds.height - 74)
        let updated = lastUpdated.map { timeFormatter.string(from: $0) } ?? "-"
        drawText("更新于 \(updated) · 刷新频率 60 秒", x: 18, y: bounds.height - 60, font: .systemFont(ofSize: 10), color: secondaryText, width: 220)
        if let message = liveRefreshMessage ?? refreshMessage {
            drawText(message, x: 236, y: bounds.height - 60, font: .systemFont(ofSize: 10, weight: .medium), color: message == "刷新失败" ? warningText : accentGreen, alignment: .right, width: 92)
        }
    }

    private func drawCompactSection(title: String, items: [UsageItem], y: inout CGFloat, maxY: CGFloat) {
        guard y + 40 < maxY else {
            return
        }

        drawSeparator(y: y - 8)
        drawText(title, x: 18, y: y, font: .systemFont(ofSize: 11), color: secondaryText)
        y += 20

        for item in items.prefix(3) {
            guard y + 18 < maxY else {
                drawText("还有更多...", x: 22, y: y, font: .systemFont(ofSize: 11), color: secondaryText)
                y += 18
                return
            }
            drawText(displayName(item.name), x: 22, y: y, font: .systemFont(ofSize: 12), color: primaryText)
            drawText(formatCount(item.total), x: 198, y: y, font: .boldSystemFont(ofSize: 12), color: primaryText, alignment: .right, width: 120)
            y += 20
        }
    }

    private func drawGauge(percent: Double, subtitle: String) {
        let center = NSPoint(x: 70, y: 94)
        let radius: CGFloat = 36
        let rect = NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)

        NSColor(calibratedWhite: 1, alpha: 0.12).setStroke()
        let base = NSBezierPath(ovalIn: rect)
        base.lineWidth = 10
        base.stroke()

        accentGreen.setStroke()
        let arc = NSBezierPath()
        arc.lineWidth = 10
        arc.lineCapStyle = .round
        arc.appendArc(withCenter: center, radius: radius, startAngle: -90, endAngle: -90 + CGFloat(percent / 100 * 360), clockwise: false)
        arc.stroke()

        drawText("\(Int(percent.rounded()))%", x: 31, y: 80, font: .boldSystemFont(ofSize: 22), color: primaryText, alignment: .center, width: 78)
        drawText(subtitle, x: 30, y: 107, font: .systemFont(ofSize: 10), color: secondaryText, alignment: .center, width: 80)
    }

    private func drawEmptyGauge() {
        let center = NSPoint(x: 70, y: 94)
        let radius: CGFloat = 36
        let rect = NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)

        NSColor(calibratedWhite: 1, alpha: 0.12).setStroke()
        let base = NSBezierPath(ovalIn: rect)
        base.lineWidth = 10
        base.stroke()

        drawText("--", x: 31, y: 80, font: .boldSystemFont(ofSize: 22), color: primaryText, alignment: .center, width: 78)
        drawText("未同步", x: 30, y: 107, font: .systemFont(ofSize: 10), color: secondaryText, alignment: .center, width: 80)
    }

    private func drawQuotaRow(y: CGFloat, label: String, value: String, detail: String) {
        rowBackground.setFill()
        NSBezierPath(roundedRect: NSRect(x: 126, y: y, width: 246, height: 26), xRadius: 6, yRadius: 6).fill()
        drawText(label, x: 136, y: y + 8, font: .systemFont(ofSize: 12), color: secondaryText, width: 48)
        drawText(value, x: 184, y: y + 7, font: .boldSystemFont(ofSize: 12), color: primaryText, alignment: .right, width: 44)
        drawText(detail, x: 236, y: y + 8, font: .systemFont(ofSize: 9), color: secondaryText, alignment: .right, width: 126)
    }

    private func addActionButtons() {
        let actions: [(String, Selector)] = [
            (refreshButtonTitle, #selector(refreshTapped)),
            ("生财排名", #selector(leaderboardTapped)),
            ("配置", #selector(configTapped)),
            ("退出", #selector(quitTapped))
        ]
        let startX: CGFloat = 18
        let buttonY = bounds.height - 38
        let width: CGFloat = 80
        let gap: CGFloat = 8

        for (index, action) in actions.enumerated() {
            let button = NSButton(frame: NSRect(x: startX + CGFloat(index) * (width + gap), y: buttonY, width: width, height: 26))
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.cornerRadius = 6
            button.layer?.backgroundColor = rowBackground.cgColor
            button.target = self
            button.action = action.1
            setButtonTitle(button, title: action.0, isRefresh: index == 0)
            button.isEnabled = !(isRefreshing && index == 0)
            if index == 0 {
                refreshButton = button
            }
            addSubview(button)
        }
    }

    @objc private func refreshTapped() {
        liveRefreshMessage = "刷新中"
        if let refreshButton {
            refreshButton.isEnabled = false
            setButtonTitle(refreshButton, title: "刷新中...", isRefresh: true)
        }
        needsDisplay = true

        onRefresh { [weak self] success in
            DispatchQueue.main.async {
                guard let self else {
                    return
                }

                self.liveRefreshMessage = success ? "已刷新" : "刷新失败"
                if let refreshButton = self.refreshButton {
                    refreshButton.isEnabled = true
                    self.setButtonTitle(refreshButton, title: success ? "✓ 已刷新" : "刷新失败", isRefresh: true)
                }
                self.needsDisplay = true
            }
        }
    }

    @objc private func configTapped() {
        onOpenConfig()
    }

    @objc private func leaderboardTapped() {
        onOpenLeaderboard()
    }

    @objc private func quitTapped() {
        onQuit()
    }

    private func drawSeparator(y: CGFloat) {
        NSColor(calibratedWhite: 1, alpha: 0.10).setStroke()
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 18, y: y))
        path.line(to: NSPoint(x: bounds.width - 18, y: y))
        path.stroke()
    }

    private func drawStatusDot(x: CGFloat, y: CGFloat) {
        accentGreen.setFill()
        NSBezierPath(ovalIn: NSRect(x: x, y: y, width: 11, height: 11)).fill()
    }

    private func drawText(
        _ text: String,
        x: CGFloat,
        y: CGFloat,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment = .left,
        width: CGFloat = 180
    ) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        (text as NSString).draw(
            in: NSRect(x: x, y: y, width: width, height: 22),
            withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        )
    }

    private var panelBackground: NSColor { NSColor(calibratedRed: 0.04, green: 0.06, blue: 0.06, alpha: 1) }
    private var rowBackground: NSColor { NSColor(calibratedRed: 0.08, green: 0.12, blue: 0.11, alpha: 1) }
    private var accentGreen: NSColor { NSColor(calibratedRed: 0.18, green: 0.82, blue: 0.34, alpha: 1) }
    private var primaryText: NSColor { NSColor(calibratedWhite: 1, alpha: 0.86) }
    private var secondaryText: NSColor { NSColor(calibratedWhite: 1, alpha: 0.56) }
    private var warningText: NSColor { NSColor(calibratedRed: 1.0, green: 0.52, blue: 0.38, alpha: 1) }
    private var refreshButtonTitle: String {
        if isRefreshing {
            return "刷新中..."
        }

        if refreshMessage == "已刷新" {
            return "✓ 已刷新"
        }

        return "刷新"
    }

    private func setButtonTitle(_ button: NSButton, title: String, isRefresh: Bool) {
        let color: NSColor
        if title == "退出" {
            color = secondaryText
        } else if title == "刷新失败" {
            color = warningText
        } else {
            color = accentGreen
        }

        button.attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.systemFont(ofSize: isRefresh && title.count > 3 ? 11 : 12, weight: .medium),
                .foregroundColor: color
            ]
        )
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var timer: Timer?
    private var snapshot: Snapshot?
    private var lastError: String?
    private var lastUpdated: Date?
    private var config = ConfigStore.read()
    private var isRefreshing = false
    private var refreshMessage: String?
    private var clearFeedbackTimer: Timer?
    private weak var currentPanel: DashboardPanelView?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        if let button = statusItem.button {
            button.title = "Token ..."
            button.toolTip = "本机 Token 用量"
        }

        rebuildMenu()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: max(30, config.refreshSeconds ?? 60), repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    private func refresh(showFeedback: Bool = false, completion: ((Bool) -> Void)? = nil) {
        if showFeedback {
            clearFeedbackTimer?.invalidate()
            isRefreshing = true
            refreshMessage = nil
            currentPanel?.update(snapshot: snapshot, lastUpdated: lastUpdated, isRefreshing: isRefreshing, refreshMessage: refreshMessage)
        }

        DispatchQueue.global(qos: .utility).async {
                let config = ConfigStore.read()
                let result = Result {
                    let group = DispatchGroup()
                    let lock = NSLock()
                    var local: UsageSummary?
                    var remote: RemoteSnapshot?
                    var codexQuota: CodexQuotaSnapshot?

                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let value = try? OpenTokenReader.readToday()
                        lock.lock()
                        local = value
                        lock.unlock()
                        group.leave()
                    }

                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let value = try? RemoteRankReader.read(config: config)
                        lock.lock()
                        remote = value
                        lock.unlock()
                        group.leave()
                    }

                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let value = CodexQuotaReader.readLatest()
                        lock.lock()
                        codexQuota = value
                        lock.unlock()
                        group.leave()
                    }

                    group.wait()

                return Snapshot(local: local, remote: remote, codexQuota: codexQuota)
            }

            DispatchQueue.main.async {
                self.config = config
                var success = false

                switch result {
                case .success(let snapshot):
                    self.snapshot = self.mergedSnapshot(new: snapshot)
                    self.lastError = nil
                    self.lastUpdated = Date()
                    success = true
                    if showFeedback {
                        self.refreshMessage = "已刷新"
                    }
                case .failure(let error):
                    self.lastError = error.localizedDescription
                    self.lastUpdated = Date()
                    if showFeedback {
                        self.refreshMessage = "刷新失败"
                    }
                }

                if showFeedback {
                    self.isRefreshing = false
                    self.scheduleFeedbackClear()
                }
                self.updateTitle()
                self.currentPanel?.update(snapshot: self.snapshot, lastUpdated: self.lastUpdated, isRefreshing: self.isRefreshing, refreshMessage: self.refreshMessage)
                if !showFeedback {
                    self.rebuildMenu()
                }
                completion?(success)
            }
        }
    }

    private func mergedSnapshot(new: Snapshot) -> Snapshot {
        Snapshot(
            local: new.local ?? snapshot?.local,
            remote: new.remote ?? snapshot?.remote,
            codexQuota: new.codexQuota ?? snapshot?.codexQuota
        )
    }

    private func scheduleFeedbackClear() {
        clearFeedbackTimer?.invalidate()
        clearFeedbackTimer = Timer.scheduledTimer(withTimeInterval: 2.2, repeats: false) { [weak self] _ in
            self?.refreshMessage = nil
            self?.currentPanel?.update(snapshot: self?.snapshot, lastUpdated: self?.lastUpdated, isRefreshing: self?.isRefreshing ?? false, refreshMessage: nil)
        }
    }

    private func updateTitle() {
        guard let button = statusItem.button else {
            return
        }

        if let me = snapshot?.remote?.me {
            let codexPercent = codexQuotaPercentText(snapshot?.codexQuota).map { " · Codex \($0)" } ?? ""
            let codexDetail = codexQuotaDetailText(snapshot?.codexQuota).map { " · \($0)" } ?? ""
            button.title = "#\(me.rank) \(formatCount(me.score))\(codexPercent)"
            button.toolTip = "生财今日排名 #\(me.rank) · \(formatCount(me.score)) tokens\(codexDetail)"
        } else if let local = snapshot?.local, local.total > 0 {
            let quota = snapshot?.codexQuota?.primary.map { " · 5h \(Int($0.remainingPercent.rounded()))%" } ?? ""
            button.title = "Token 本机 \(formatCount(local.total))\(quota)"
            button.toolTip = "本机今日新增 \(formatCount(local.total)) tokens\(quota)"
        } else if lastError != nil {
            button.title = "Token !"
            button.toolTip = "OpenToken 未就绪"
        } else {
            button.title = "Token 0"
            button.toolTip = "今日暂无 Token 记录"
        }
    }

    private func rebuildMenu() {
        let menu = NSMenu()

        let panelItem = NSMenuItem()
        let panelView = DashboardPanelView(
            snapshot: snapshot,
            lastUpdated: lastUpdated,
            isRefreshing: isRefreshing,
            refreshMessage: refreshMessage,
            onRefresh: { [weak self] completion in self?.refresh(showFeedback: true, completion: completion) },
            onOpenLeaderboard: { [weak self] in self?.openLeaderboard() },
            onOpenConfig: { [weak self] in self?.openConfig() },
            onQuit: { [weak self] in self?.quit() }
        )
        currentPanel = panelView
        panelItem.view = panelView
        menu.addItem(panelItem)
        statusItem.menu = menu
    }

    private func addHeader(_ menu: NSMenu, title: String) {
        let item = disabledItem(title)
        item.attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize),
                .foregroundColor: NSColor.labelColor
            ]
        )
        menu.addItem(item)
    }

    private func addSection(_ menu: NSMenu, title: String, items: [UsageItem]) {
        menu.addItem(.separator())
        menu.addItem(disabledItem(title))

        for item in items.prefix(5) {
            menu.addItem(disabledItem("\(displayName(item.name))  \(formatCount(item.total))"))
        }
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func actionItem(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func refreshAction() {
        refresh(showFeedback: true)
    }

    @objc private func openLeaderboard() {
        let urlString: String
        if let userId = config.userId {
            urlString = "https://scys.com/tokenrank/u/\(userId)"
        } else {
            urlString = "https://scys.com/tokenrank"
        }

        NSWorkspace.shared.open(URL(string: urlString)!)
    }

    @objc private func openConfig() {
        let path = ConfigStore.path
        let dir = URL(fileURLWithPath: path).deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        if !FileManager.default.fileExists(atPath: path) {
            let sample = """
            {
              "refreshSeconds": 300
            }
            """
            try? sample.write(toFile: path, atomically: true, encoding: .utf8)
        }

        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

private let timeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm:ss"
    return formatter
}()

private let minuteFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm"
    return formatter
}()

private let compactDateTimeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "M/d HH:mm"
    return formatter
}()

private let isoDateFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
}()

private let isoDateFormatterWithoutFractions: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
}()

private func parseISODate(_ value: String?) -> Date? {
    guard let value else {
        return nil
    }

    return isoDateFormatter.date(from: value) ?? isoDateFormatterWithoutFractions.date(from: value)
}

private func localDateKey(_ date: Date = Date()) -> String {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = .current
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
}

private func quotaWindowRangeText(_ window: CodexQuotaWindow?) -> String {
    guard let window, let end = window.resetsAt else {
        return "-"
    }

    let start = end.addingTimeInterval(-window.windowMinutes * 60)
    if Calendar.current.isDate(start, inSameDayAs: end) {
        return "\(compactDateTimeFormatter.string(from: start))->\(minuteFormatter.string(from: end))"
    }

    return "\(compactDateTimeFormatter.string(from: start))->\(compactDateTimeFormatter.string(from: end))"
}

private func quotaWindowLabel(minutes: Double) -> String {
    if minutes == 300 {
        return "5 小时"
    }

    if minutes == 10_080 {
        return "1 周"
    }

    if minutes >= 1_440 {
        return "\(Int((minutes / 1_440).rounded())) 天"
    }

    if minutes >= 60 {
        return "\(Int((minutes / 60).rounded())) 小时"
    }

    return "\(Int(minutes.rounded())) 分钟"
}

private func resetLabel(_ date: Date?) -> String {
    guard let date else {
        return ""
    }

    let calendar = Calendar.current
    if calendar.isDateInToday(date) {
        return timeFormatter.string(from: date)
    }

    let formatter = DateFormatter()
    formatter.dateFormat = "M/d"
    return formatter.string(from: date)
}

private func planLabel(_ value: String?) -> String {
    switch value?.lowercased() {
    case "prolite":
        return "Pro"
    case "pro":
        return "Pro"
    case "team":
        return "Team"
    case "enterprise":
        return "Ent"
    case .some(let value):
        return value
    case nil:
        return "-"
    }
}

private func formatCount(_ value: Double) -> String {
    if value >= 100_000_000 {
        return "\(trimmed(value / 100_000_000, digits: value >= 1_000_000_000 ? 1 : 2)) 亿"
    }

    if value >= 10_000_000 {
        return "\(trimmed(value / 10_000_000, digits: 1)) 千万"
    }

    if value >= 10_000 {
        return "\(trimmed(value / 10_000, digits: 1)) 万"
    }

    return NumberFormatter.localizedString(from: NSNumber(value: Int(value.rounded())), number: .decimal)
}

private func percentText(_ window: CodexQuotaWindow?) -> String {
    guard let window else {
        return "-"
    }

    return "\(Int(window.remainingPercent.rounded()))%"
}

private func formatCost(_ value: Double) -> String {
    if value >= 100 {
        return String(Int(value.rounded()))
    }

    return String(format: "%.2f", value)
}

private func codexQuotaPercentText(_ quota: CodexQuotaSnapshot?) -> String? {
    guard let primary = quota?.primary else {
        return nil
    }

    return "\(Int(primary.remainingPercent.rounded()))%"
}

private func codexQuotaDetailText(_ quota: CodexQuotaSnapshot?) -> String? {
    guard let primary = quota?.primary else {
        return nil
    }

    let range = quotaWindowRangeText(primary)
    return range == "-" ? "\(primary.label) 剩余 \(Int(primary.remainingPercent.rounded()))%" : "\(primary.label) 剩余 \(Int(primary.remainingPercent.rounded()))% · \(range)"
}

private func usageItems(from dictionary: [String: Double]) -> [UsageItem] {
    dictionary
        .map { UsageItem(name: $0.key, total: $0.value) }
        .sorted { $0.total == $1.total ? $0.name < $1.name : $0.total > $1.total }
}

private func trimmed(_ value: Double, digits: Int) -> String {
    let formatter = NumberFormatter()
    formatter.minimumFractionDigits = 0
    formatter.maximumFractionDigits = digits
    formatter.numberStyle = .decimal
    return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
}

private func displayName(_ value: String) -> String {
    switch value {
    case "claude-code":
        return "Claude Code"
    case "codex":
        return "Codex"
    default:
        return value
    }
}

private func shortError(_ value: String) -> String {
    let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if cleaned.count <= 72 {
        return cleaned
    }

    return "\(cleaned.prefix(69))..."
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
