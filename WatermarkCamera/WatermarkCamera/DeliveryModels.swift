import Foundation

// MARK: - 配送数据模型
// 方案要求：RouteBatch / Order / LineItem / DeliveryEvent / PhotoRecord / ActiveTask
// 全部使用 Codable，便于通过 JS 桥以 JSON 注入 WKWebView，并以 JSON 文件持久化。

/// 单个商品行
struct LineItem: Codable, Equatable, Hashable {
    var name: String
    var qty: Int

    enum CodingKeys: String, CodingKey {
        case name
        case qty
        case quantity
    }

    init(name: String, qty: Int) {
        self.name = name
        self.qty = qty
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        if let q = try c.decodeIfPresent(Int.self, forKey: .qty) {
            qty = q
        } else if let q = try c.decodeIfPresent(Int.self, forKey: .quantity) {
            qty = q
        } else {
            qty = 1
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(qty, forKey: .qty)
    }
}

/// 送达方式
enum DeliveryMethod: String, Codable {
    case photo = "拍照送达"
    case manual = "手动确认"
    case bulk = "整栋确认"
}

/// 送达事件（保留状态变更记录，不直接删除历史）
struct DeliveryEvent: Codable, Equatable {
    var orderID: String
    var method: DeliveryMethod
    var time: Date
    var batchID: String
}

/// 照片记录（与订单 ID 绑定，补拍不重复计数）
struct PhotoRecord: Codable, Equatable {
    var orderID: String
    var batchID: String
    var createdAt: Date
    var assetLocalIdentifier: String?
}

/// 当前拍摄任务（快门冻结的快照）
struct ActiveTask: Codable, Equatable {
    var orderID: String
    var batchID: String
    var timeText: String
    var note: String
    var capturedAt: Date
}

/// 一条配送订单
struct Order: Codable, Equatable, Identifiable {
    var id: String                 // 稳定订单 ID，不用数组下标
    var group: String              // 组团（含"中天未来方舟"等前缀）
    var building: String           // 楼栋
    var address: String            // 完整地址原文（含括号提示）
    var shortAddress: String       // 门牌/简短地址
    var product: String            // 商品文案原文
    var note: String               // 客户备注
    var items: [LineItem]          // 商品与数量
    var hint: String               // 括号提示，如"冰袋""门口有奶箱"

    enum CodingKeys: String, CodingKey {
        case id
        case group
        case building
        case address
        case shortAddress
        case product
        case note
        case items
        case hint
    }

    init(id: String,
         group: String,
         building: String,
         address: String,
         shortAddress: String,
         product: String,
         note: String = "",
         items: [LineItem] = [],
         hint: String = "") {
        self.id = id
        self.group = group
        self.building = building
        self.address = address
        self.shortAddress = shortAddress
        self.product = product
        self.note = Self.cleanCustomerMarker(note)
        self.items = items
        self.hint = hint
    }

    private static func cleanCustomerMarker(_ raw: String) -> String {
        raw.replacingOccurrences(of: "【新客】", with: "")
            .replacingOccurrences(of: "[新客]", with: "")
            .replacingOccurrences(of: "（新客）", with: "")
            .replacingOccurrences(of: "(新客)", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 水印备注：完整地址（原提示），与 V4 HTML 一致
    var watermarkNote: String {
        var s = address
        if !hint.isEmpty, !s.contains(hint) {
            s += "（" + hint + "）"
        }
        return s
    }

    /// 商品汇总文案："玻璃瓶鲜奶 ×2 · 24小时塑瓶 ×1"
    var productSummary: String {
        items.map { "\($0.name) ×\($0.qty)" }.joined(separator: "\n")
    }

    /// 取证水印中同时记录订单地址/备注和实际配送商品，便于事后核对。
    var evidenceWatermarkNote: String {
        var location = Self.cleanCustomerMarker(address)
        for raw in [hint, note] {
            let detail = Self.cleanCustomerMarker(raw)
            if !detail.isEmpty && !location.contains(detail) {
                location += "(" + detail + ")"
            }
        }
        let products = items.isEmpty
            ? Self.cleanCustomerMarker(product)
            : items.map { "\(Self.cleanCustomerMarker($0.name))x\($0.qty)" }.joined(separator: "、")
        return [location, products].filter { !$0.isEmpty }.joined(separator: "\t ")
    }

    /// 用于向 HTML 输出的字典（键名与 V4 HTML 保持一致）
    func htmlDictionary() -> [String: Any] {
        return [
            "id": id,
            "g": group,
            "b": building,
            "a": Self.cleanCustomerMarker(address),
            "t": Self.cleanCustomerMarker(shortAddress),
            "p": product,
            "n": Self.cleanCustomerMarker(note),
            "h": Self.cleanCustomerMarker(hint),
            "items": items.map { ["q": $0.qty, "name": $0.name] }
        ]
    }
}

/// 一个配送批次（按日期隔离，跨零点不自动清空）
struct RouteBatch: Codable, Equatable, Identifiable {
    var id: String                 // 批次 ID，例如 "2026-11-27"
    var displayDate: String        // 展示日期
    var createdAt: Date
    var orders: [Order]

    enum CodingKeys: String, CodingKey {
        case id
        case displayDate
        case createdAt
        case orders
    }
}

// MARK: - 固定路线（34 节点，三号线顺序）

enum FixedRoute {
    /// 上段 17 节点
    static let upper: [String] = [
        "中天甜蜜小镇南11组团", "中天甜蜜小镇南组团", "中天甜蜜小镇02组团",
        "中天甜蜜小镇06组团", "中天甜蜜小镇07组团", "中天甜蜜小镇01组团",
        "中天未来方舟E4组团洋房", "中天未来方舟E4组团", "中天未来方舟E3组团洋房",
        "中天未来方舟E3组团", "中天未来方舟E8组团", "中天未来方舟E2组团",
        "中天未来方舟H7组团", "中天未来方舟H6组团", "中天未来方舟E1组团",
        "中天未来方舟H4组团", "中天未来方舟H3组团"
    ]

    /// 下段 17 节点
    static let lower: [String] = [
        "中天未来方舟H1组团", "中天未来方舟C2组团", "中天未来方舟H2组团",
        "中天未来方舟F12组团", "中天未来方舟F11组团", "中天未来方舟F10组团",
        "中天未来方舟F4组团", "中天未来方舟F9组团", "中天未来方舟G4组团",
        "中天未来方舟G5组团", "中天未来方舟G8组团", "中天未来方舟G1组团",
        "中天未来方舟G3组团", "中天未来方舟G10组团", "中天未来方舟F1组团",
        "中天未来方舟G7组团", "中天未来方舟F6组团"
    ]

    static let all: [String] = upper + lower

    /// 固定路线按既有顺序显示，其他小区/组团保留路单出现顺序并正常显示。
    static func sortedGroups(_ groups: [String]) -> [String] {
        let present = Set(groups)
        let fixed = all.filter { present.contains($0) }
        let unknown = groups.enumerated()
            .filter { !all.contains($0.element) }
            .sorted { $0.offset < $1.offset }
            .map(\.element)
        return fixed + unknown
    }

    static func section(of group: String) -> String {
        if upper.contains(group) { return "上段" }
        if lower.contains(group) { return "下段" }
        return "其他组团"
    }

    /// 简短组团名（V4 HTML 的 short()）
    static func shortName(_ group: String) -> String {
        return group
            .replacingOccurrences(of: "中天未来方舟", with: "")
            .replacingOccurrences(of: "中天甜蜜小镇", with: "甜蜜")
            .replacingOccurrences(of: "组团", with: "")
    }
}

// MARK: - 地址解析（括号提示提取，保留前导零）

enum AddressParser {
    /// 从地址中提取括号提示（中英文括号），返回 (纯地址, 提示列表)
    static func splitHints(_ raw: String) -> (clean: String, hints: [String]) {
        var clean = raw
        var hints: [String] = []
        let patterns = ["（([^）]+)）", "\\(([^)]+)\\)"]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { continue }
            let ns = clean as NSString
            let matches = regex.matches(in: clean, options: [], range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                if m.numberOfRanges > 1 {
                    let r = m.range(at: 1)
                    if r.location != NSNotFound {
                        let hint = ns.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !hint.isEmpty { hints.insert(hint, at: 0) }
                    }
                }
                _ = m.range(at: 0)
            }
            // 去掉匹配到的整段括号
            var result = clean
            for m in matches.reversed() {
                let r = m.range(at: 0)
                if r.location != NSNotFound, let range = Range(r, in: result) {
                    result.removeSubrange(range)
                }
            }
            clean = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (clean, hints)
    }

    /// 从地址推断组团与楼栋（用于 Excel 导入时补全）
    static func inferGroupAndBuilding(_ address: String, knownGroups: [String]) -> (group: String, building: String) {
        let clean = splitHints(address).clean
        var matchedGroup = ""
        for g in knownGroups.sorted(by: { $0.count > $1.count }) {
            if clean.localizedCaseInsensitiveContains(g) { matchedGroup = g; break }
        }
        // 洋房优先匹配：含"洋房"的地址不得混入同名高层组团
        if clean.contains("洋房") {
            for g in knownGroups where g.contains("洋房") {
                if clean.localizedCaseInsensitiveContains(g) { matchedGroup = g; break }
            }
        }
        if matchedGroup.isEmpty {
            let patterns = ["(.+?)(?:\\d+\\s*[-－—])", "(.+?)(?:\\d+\\s*栋)"]
            for pattern in patterns {
                guard let regex = try? NSRegularExpression(pattern: pattern),
                      let match = regex.firstMatch(in: clean, range: NSRange(clean.startIndex..., in: clean)),
                      let range = Range(match.range(at: 1), in: clean) else { continue }
                let candidate = String(clean[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                var normalized = candidate.replacingOccurrences(of: #"[\s,，、:：#－—-]+$"#, with: "", options: .regularExpression)
                normalized = normalized.replacingOccurrences(of: #"[A-Za-z]$"#, with: "", options: .regularExpression)
                if normalized.count >= 2, normalized.count <= 32 { matchedGroup = normalized; break }
            }
        }
        var building = ""
        let ns = clean as NSString
        if let regex = try? NSRegularExpression(pattern: "(\\d+)\\s*栋", options: []),
           let m = regex.firstMatch(in: clean, options: [], range: NSRange(location: 0, length: ns.length)),
           m.numberOfRanges > 1 {
            building = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces) + "栋"
        } else if !matchedGroup.isEmpty,
                  let range = clean.range(of: matchedGroup, options: [.caseInsensitive]),
                  let regex = try? NSRegularExpression(pattern: #"^\s*(\d+)\s*[-－—]"#) {
            let suffix = String(clean[range.upperBound...])
            let suffixNS = suffix as NSString
            if let match = regex.firstMatch(in: suffix, range: NSRange(location: 0, length: suffixNS.length)) {
                building = suffixNS.substring(with: match.range(at: 1)) + "栋"
            }
        }
        if building.isEmpty, !matchedGroup.isEmpty,
           let range = clean.range(of: matchedGroup, options: [.caseInsensitive]) {
            let suffix = String(clean[range.upperBound...])
            let patterns = [#"^\s*([A-Za-z])\s*[-－—]\s*\d+\s*[-－—]"#, #"^\s*(\d+)\s*[-－—]\s*\d+"#]
            for pattern in patterns {
                guard let regex = try? NSRegularExpression(pattern: pattern),
                      let match = regex.firstMatch(in: suffix, range: NSRange(suffix.startIndex..., in: suffix)),
                      let valueRange = Range(match.range(at: 1), in: suffix) else { continue }
                building = String(suffix[valueRange]).uppercased() + "栋"
                break
            }
        }
        return (matchedGroup, building)
    }
}
