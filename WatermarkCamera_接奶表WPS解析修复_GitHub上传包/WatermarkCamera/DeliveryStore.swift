import Foundation
import Combine

/// 配送状态唯一数据源。
/// - 状态机：待送 → 拍照送达 / 手动确认 / 整栋确认
/// - 历史以 DeliveryEvent 记录，恢复不删除照片，补拍不重复计数
/// - 按批次隔离，JSON 文件持久化到 Documents，跨零点不自动清空
final class DeliveryStore: ObservableObject {
    @Published var batch: RouteBatch
    @Published var events: [String: DeliveryEvent]      // orderID -> event
    @Published var photos: [String: PhotoRecord]        // orderID -> photo
    @Published var activeTask: ActiveTask?
    @Published var lastChange: String = ""

    private let fileManager = FileManager.default
    private var storeURL: URL {
        let dir = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("delivery-store.json")
    }

    init() {
        // 默认从当天批次初始化；如有持久化文件则恢复
        let calendar = Calendar(identifier: .gregorian)
        let now = Date()
        let batchID = Self.batchID(for: now, calendar: calendar)
        let seeded = RouteBatch(
            id: batchID,
            displayDate: Self.displayDate(for: now, calendar: calendar),
            createdAt: now,
            orders: DeliveryStore.sampleOrders()
        )
        if let loaded = DeliveryStore.load(from: nil) {
            self.batch = loaded.batch
            self.events = loaded.events
            self.photos = loaded.photos
        } else {
            self.batch = seeded
            self.events = [:]
            self.photos = [:]
        }
        self.activeTask = nil
    }

    private static func batchID(for date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func displayDate(for date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.month, .day], from: date)
        return "\(c.month ?? 0)月\(c.day ?? 0)日"
    }

    init(storeURL: URL) {
        // 便于测试的初始化（指定文件位置）
        let now = Date()
        let calendar = Calendar(identifier: .gregorian)
        let seeded = RouteBatch(id: Self.batchID(for: now, calendar: calendar),
                                displayDate: Self.displayDate(for: now, calendar: calendar),
                                createdAt: now,
                                orders: [])
        if let loaded = DeliveryStore.load(from: storeURL) {
            self.batch = loaded.batch
            self.events = loaded.events
            self.photos = loaded.photos
        } else {
            self.batch = seeded
            self.events = [:]
            self.photos = [:]
        }
        self.activeTask = nil
    }

    // MARK: - 持久化结构

    private struct Persisted: Codable {
        var batch: RouteBatch
        var events: [String: DeliveryEvent]
        var photos: [String: PhotoRecord]
    }

    private static func load(from url: URL?) -> Persisted? {
        let target = url ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("delivery-store.json")
        guard let data = try? Data(contentsOf: target) else { return nil }
        return try? JSONDecoder().decode(Persisted.self, from: data)
    }

    func save() {
        let p = Persisted(batch: batch, events: events, photos: photos)
        guard let data = try? JSONEncoder().encode(p) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }

    /// 覆盖导入（重复导入按稳定 ID 合并，保留未变订单完成记录）
    func importOrders(_ orders: [Order], batchID: String) {
        let sameBatch = batch.id == batchID
        if !sameBatch {
            events = [:]
            photos = [:]
        }
        var merged: [Order] = []
        var seen = Set<String>()
        lastChange = ""
        for o in orders {
            seen.insert(o.id)
            if sameBatch, let idx = batch.orders.firstIndex(where: { $0.id == o.id }) {
                let old = batch.orders[idx]
                // 地址、商品、数量或分组变化时保留完成记录，但提示人工核对。
                if old.product != o.product || old.address != o.address || old.items != o.items ||
                    old.group != o.group || old.building != o.building || old.note != o.note {
                    lastChange = "订单 \(o.id) 内容有变化，已更新但保留完成状态，请核对"
                }
                merged.append(o)
            } else {
                merged.append(o)
            }
        }
        let missingPending = sameBatch ? batch.orders.filter { !seen.contains($0.id) && events[$0.id] == nil }.count : 0
        if missingPending > 0 {
            lastChange = "本次导入有 \(missingPending) 条未完成旧订单未出现在新表中，请确认是否为新路单"
        }
        // 保留本次导入未出现、但已完成的订单（防止历史丢失）
        if sameBatch {
            for o in batch.orders where !seen.contains(o.id) && events[o.id] != nil {
                merged.append(o)
            }
        }
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        let parsedDate = dateFormatter.date(from: batchID)
        let newDisplayDate = parsedDate.map { Self.displayDate(for: $0, calendar: Calendar(identifier: .gregorian)) } ?? batch.displayDate
        batch = RouteBatch(id: batchID,
                           displayDate: newDisplayDate,
                           createdAt: Date(),
                           orders: merged)
        save()
    }

    // MARK: - 查询

    func order(id: String) -> Order? { batch.orders.first { $0.id == id } }

    func isDone(_ id: String) -> Bool { events[id] != nil }

    func pendingOrders(group: String? = nil, building: String? = nil) -> [Order] {
        batch.orders.filter { o in
            events[o.id] == nil &&
            (group == nil || o.group == group) &&
            (building == nil || o.building == building)
        }
    }

    func doneOrders() -> [Order] {
        batch.orders.filter { events[$0.id] != nil }
    }

    func groups() -> [String] {
        FixedRoute.sortedGroups(Array(Set(batch.orders.map { $0.group })))
    }

    func buildings(group: String) -> [String] {
        Array(Set(pendingOrders(group: group).map { $0.building })).sorted()
    }

    /// 取奶汇总：只统计当前楼栋待送、正数量商品
    func stockSummary(group: String, building: String) -> [(name: String, qty: Int)] {
        var totals: [String: Int] = [:]
        for o in pendingOrders(group: group, building: building) {
            for i in o.items where i.qty > 0 {
                totals[i.name, default: 0] += i.qty
            }
        }
        return totals.map { (name: $0.key, qty: $0.value) }
            .filter { $0.qty > 0 }
            .sorted { $0.name < $1.name }
    }

    // MARK: - 状态变更（状态机）

    /// 拍照送达：只有照片保存成功才调用
    func completeByPhoto(orderID: String, assetIdentifier: String?) {
        guard events[orderID] == nil else {
            lastChange = "补拍不重复计数"
            return
        }
        let now = Date()
        events[orderID] = DeliveryEvent(orderID: orderID, method: .photo, time: now, batchID: batch.id)
        photos[orderID] = PhotoRecord(orderID: orderID, batchID: batch.id,
                                      createdAt: now, assetLocalIdentifier: assetIdentifier)
        activeTask = nil
        lastChange = "拍照送达成功"
        save()
    }

    /// 单户手动送达：不伪造照片
    func completeManually(orderID: String) {
        guard events[orderID] == nil else { return }
        events[orderID] = DeliveryEvent(orderID: orderID, method: .manual,
                                        time: Date(), batchID: batch.id)
        lastChange = "已手动确认送达（无照片）"
        save()
    }

    /// 整栋批量确认：仅作用于本栋当前待送订单
    func completeBuilding(group: String, building: String) -> Int {
        let ids = pendingOrders(group: group, building: building).map { $0.id }
        let now = Date()
        for id in ids {
            events[id] = DeliveryEvent(orderID: id, method: .bulk, time: now, batchID: batch.id)
        }
        lastChange = "本栋 \(ids.count) 条已确认送达"
        save()
        return ids.count
    }

    /// 撤销本户完成（保留照片记录）
    func undo(orderID: String) {
        events.removeValue(forKey: orderID)
        lastChange = "已撤销完成状态（照片保留）"
        save()
    }

    /// 恢复整栋 / 整组团
    func restore(group: String, building: String?) {
        let ids = batch.orders.filter { o in
            o.group == group && (building == nil || o.building == building)
        }.map { $0.id }
        for id in ids {
            events.removeValue(forKey: id)
        }
        lastChange = "已恢复 \(ids.count) 条为待送（照片保留）"
        save()
    }

    // MARK: - 拍摄任务快照

    /// 快门按下瞬间冻结订单 ID、批次、时间、水印
    func freezeTask(orderID: String, timeText: String) -> ActiveTask? {
        guard let o = order(id: orderID) else { return nil }
        let task = ActiveTask(orderID: orderID,
                              batchID: batch.id,
                              timeText: timeText,
                              note: o.evidenceWatermarkNote,
                              capturedAt: Date())
        activeTask = task
        return task
    }

    // MARK: - 输出给 HTML 的状态

    /// 结构化状态注入 WKWebView（V4 HTML 用 data/done/records 渲染）
    func webState() -> [String: Any] {
        let orderDicts = batch.orders.map { $0.htmlDictionary() }
        var doneDict: [String: Any] = [:]
        for (id, e) in events {
            doneDict[id] = [
                "method": e.method.rawValue,
                "time": WatermarkRenderer.format(e.time)
            ]
        }
        return [
            "data": orderDicts,
            "done": doneDict,
            "batchID": batch.id,
            "displayDate": batch.displayDate,
            "batchDate": batch.id,
            "change": lastChange
        ]
    }

    // MARK: - V4 样例订单（与 HTML 内置 65 条一致的核心样例）

    static func sampleOrders() -> [Order] {
        let rows: [(String, String, String, String, String, String, Int)] = [
            ("中天甜蜜小镇01组团", "01栋", "中天甜蜜小镇01组团01-2207", "01-2207", "2-玻璃瓶鲜奶", "【新客】", 2),
            ("中天甜蜜小镇02组团", "06栋", "中天甜蜜小镇02组团06-3306（不能晚点，不锁）", "06-3306（不能晚点，不锁）", "1-彩云牧语A2鲜奶", "", 1),
            ("中天甜蜜小镇02组团", "07栋", "中天甜蜜小镇02组团07-1506 (冰袋)", "07-1506 (冰袋)", "1-24小时塑瓶", "", 1),
            ("中天甜蜜小镇02组团", "11栋", "中天甜蜜小镇02组团11-3005", "11-3005", "1-玻璃瓶鲜奶", "", 1),
            ("中天甜蜜小镇02组团", "13栋", "中天甜蜜小镇02组团13-2705", "13-2705", "1-玻璃瓶24", "", 1),
            ("中天甜蜜小镇06组团", "11栋", "中天甜蜜小镇06组团11栋01楼工程办公室", "11栋01楼工程办公室", "1-初心自立袋", "【新客】", 1),
            ("中天甜蜜小镇07组团", "02栋", "中天甜蜜小镇07组团02-0302 (冰袋)", "02-0302 (冰袋)", "1-玻璃瓶初心", "", 1),
            ("中天未来方舟C2组团", "04栋", "中天未来方舟C2组团04-01-0302（鞋柜）", "04-01-0302（鞋柜）", "2-小黄金", "", 2),
            ("中天未来方舟C2组团", "14栋", "中天未来方舟C2组团14-02-0101", "14-02-0101", "1-玻璃瓶24", "", 1),
            ("中天未来方舟C2组团", "14栋", "中天未来方舟C2组团14栋物业秩序部（不要放冰袋）", "14栋物业秩序部（不要放冰袋）", "1-24小盒", "", 1),
            ("中天未来方舟C2组团", "15栋", "中天未来方舟C2组团15-1104（门口有奶箱）", "15-1104（门口有奶箱）", "1-玻璃瓶24", "【新客】", 1),
            ("中天未来方舟C2组团", "17栋", "中天未来方舟C2组团17-3305", "17-3305", "1-玻璃瓶24", "", 1),
            ("中天未来方舟C2组团", "18栋", "中天未来方舟C2组团18-0804", "18-0804", "1-24小时塑瓶", "", 1)
        ]
        return rows.enumerated().map { index, row in
            let (group, building, address, short, product, note, qty) = row
            let split = AddressParser.splitHints(address)
            let productName = product.contains("-") ? String(product.split(separator: "-").last!) : product
            return Order(
                id: "seed-\(index)",
                group: group,
                building: building,
                address: address,
                shortAddress: short,
                product: product,
                note: note,
                items: [LineItem(name: productName, qty: qty)],
                hint: split.hints.joined(separator: "、")
            )
        }
    }
}
