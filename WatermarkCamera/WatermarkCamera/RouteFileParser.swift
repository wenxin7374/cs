import Foundation
import Compression

/// 路单文件解析：CSV 与 XLSX，均为纯系统能力（Foundation + Compression），无第三方库。
/// 事实来源：每日 Excel 的订单、商品、数量、停送状态。
final class RouteFileParser {

    // MARK: - 列映射（按表头关键词自适应）

    private struct ColumnMap {
        var address = -1
        var group = -1
        var building = -1
        var product = -1
        var quantity = -1
        var note = -1
        var stop = -1

        static func detect(_ headers: [String]) -> ColumnMap {
            var m = ColumnMap()
            for (i, raw) in headers.enumerated() {
                let h = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if h.contains("地址") || h.lowercased().contains("address") { m.address = i }
                else if h.contains("组团") || h.contains("小区") { m.group = i }
                else if h.contains("楼栋") { m.building = i }
                else if h.contains("商品") || h.contains("产品") { m.product = i }
                else if h.contains("数量") || h.contains("份数") || h.lowercased().contains("qty") { m.quantity = i }
                else if h.contains("备注") || h.contains("提示") { m.note = i }
                else if h.contains("停") || h.contains("暂停") { m.stop = i }
            }
            return m
        }
    }

    // MARK: - CSV

    func parseCSV(_ data: Data) -> [Order] {
        let text = decodeText(data) ?? ""
        let rows = parseCSVRows(text)
        guard rows.count > 1 else { return [] }
        return buildOrders(headers: rows[0], rows: Array(rows.dropFirst()))
    }

    private func decodeText(_ data: Data) -> String? {
        if let s = String(data: data, encoding: .utf8) { return s }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return String(data: data, encoding: gb18030)
    }

    /// 解析 CSV 行，支持引号包裹与逗号转义
    private func parseCSVRows(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        let chars = Array(text)

        func finishField() { row.append(field); field = "" }
        func finishRow() { finishField(); rows.append(row); row = [] }

        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\"" {
                if inQuotes, i + 1 < chars.count, chars[i + 1] == "\"" {
                    field.append("\""); i += 1
                } else {
                    inQuotes.toggle()
                }
            } else if c == ",", !inQuotes {
                finishField()
            } else if (c == "\n" || c == "\r"), !inQuotes {
                if c == "\r", i + 1 < chars.count, chars[i + 1] == "\n" { i += 1 }
                finishRow()
            } else {
                field.append(c)
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty { finishRow() }
        return rows.filter { $0.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) }
    }

    // MARK: - XLSX（zip 解压 + XML 解析）

    func parseXLSX(_ data: Data) -> [Order] {
        guard let files = unzip(data),
              let sharedXML = files["xl/sharedStrings.xml"],
              let sheetXML = files["xl/worksheets/sheet1.xml"] else { return [] }

        let shared = parseSharedStrings(sharedXML)
        let rows = parseSheet(sheetXML, sharedStrings: shared)
        guard !rows.isEmpty else { return [] }
        return buildOrders(headers: rows[0], rows: Array(rows.dropFirst()))
    }

    /// 极简 ZIP 读取：遍历 local file header，按 compressionMethod 解压
    private func unzip(_ data: Data) -> [String: Data]? {
        var result: [String: Data] = [:]
        let bytes = [UInt8](data)
        var pos = 0

        func u16(_ p: Int) -> UInt16 { UInt16(bytes[p]) | (UInt16(bytes[p + 1]) << 8) }
        func u32(_ p: Int) -> UInt32 {
            UInt32(bytes[p]) | (UInt32(bytes[p + 1]) << 8) |
            (UInt32(bytes[p + 2]) << 16) | (UInt32(bytes[p + 3]) << 24)
        }

        while pos + 30 <= bytes.count {
            guard u32(pos) == 0x04034b50 else { break }   // PK\x03\x04
            let method = u16(pos + 8)
            let compressedSize = Int(u32(pos + 18))
            let uncompressedSize = Int(u32(pos + 22))
            let nameLength = Int(u16(pos + 26))
            let extraLength = Int(u16(pos + 28))
            let nameStart = pos + 30
            guard nameStart + nameLength + extraLength <= bytes.count else { break }

            guard let name = String(bytes: bytes[nameStart..<(nameStart + nameLength)], encoding: .utf8) else {
                break
            }
            let dataStart = nameStart + nameLength + extraLength
            guard dataStart + compressedSize <= bytes.count else { break }
            let payload = Array(bytes[dataStart..<(dataStart + compressedSize)])

            let output: [UInt8]
            if method == 0 {
                output = payload
            } else if method == 8 {
                output = inflate(payload, expectedSize: uncompressedSize) ?? []
            } else {
                output = []
            }
            if !output.isEmpty { result[name] = Data(output) }

            pos = dataStart + compressedSize
        }
        return result.isEmpty ? nil : result
    }

    private func inflate(_ payload: [UInt8], expectedSize: Int) -> [UInt8]? {
        func decode(_ input: [UInt8], into output: inout [UInt8]) -> Int {
            output.withUnsafeMutableBytes { outBuf -> Int in
                input.withUnsafeBytes { inBuf -> Int in
                    compression_decode_buffer(outBuf.baseAddress!.assumingMemoryBound(to: UInt8.self),
                                              outBuf.count,
                                              inBuf.baseAddress!.assumingMemoryBound(to: UInt8.self),
                                              inBuf.count, nil,
                                              COMPRESSION_ZLIB)
                }
            }
        }

        // ZIP 条目里的 deflate 是 raw deflate（RFC1951），Compression 框架只提供 zlib 算法，
        // 因此补 2 字节 zlib 头 0x78 0x9C（CMF/FLG 校验正确）后再交给 COMPRESSION_ZLIB 解码。
        var wrapped: [UInt8] = [0x78, 0x9C]
        wrapped.append(contentsOf: payload)

        var capacity = max(expectedSize, 1 << 15)
        for _ in 0..<4 {
            var output = [UInt8](repeating: 0, count: capacity)
            let n = decode(wrapped, into: &output)
            if n > 0 && n < capacity { return Array(output[0..<n]) }
            if n == capacity {
                capacity *= 2   // 输出被截断，扩容后重试
                continue
            }
            // 补头解码失败，兜底尝试原样数据（兼容少数已是 zlib 包装的情况）
            let n2 = decode(payload, into: &output)
            if n2 > 0 && n2 < capacity { return Array(output[0..<n2]) }
            return nil
        }
        return nil
    }

    // MARK: - XLSX XML

    private func parseSharedStrings(_ xmlData: Data) -> [String] {
        guard let xml = String(data: xmlData, encoding: .utf8) else { return [] }
        var result: [String] = []
        let siPattern = "<si[\\s\\S]*?</si>"
        let tPattern = "<t(?:\\s[^>]*)?>([\\s\\S]*?)</t>"
        guard let siRegex = try? NSRegularExpression(pattern: siPattern, options: []),
              let tRegex = try? NSRegularExpression(pattern: tPattern, options: []) else { return [] }
        let ns = xml as NSString
        for m in siRegex.matches(in: xml, options: [], range: NSRange(location: 0, length: ns.length)) {
            let si = ns.substring(with: m.range)
            var text = ""
            for tm in tRegex.matches(in: si, options: [], range: NSRange(location: 0, length: (si as NSString).length)) {
                text += decodeXML((si as NSString).substring(with: tm.range(at: 1)))
            }
            result.append(text)
        }
        return result
    }

    private func parseSheet(_ xmlData: Data, sharedStrings: [String]) -> [[String]] {
        guard let xml = String(data: xmlData, encoding: .utf8) else { return [] }
        let parser = SheetXMLParser(sharedStrings: sharedStrings)
        return parser.parse(xml) ? parser.rows : []
    }

    private func decodeXML(_ s: String) -> String {
        return s
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    // MARK: - 行 → 订单

    private func buildOrders(headers: [String], rows: [[String]]) -> [Order] {
        let map = ColumnMap.detect(headers)
        var knownGroups = Set<String>()
        for r in rows {
            if map.group >= 0, map.group < r.count {
                let g = r[map.group].trimmingCharacters(in: .whitespacesAndNewlines)
                if !g.isEmpty { knownGroups.insert(g) }
            }
        }

        var result: [Order] = []
        for (idx, r) in rows.enumerated() {
            func cell(_ i: Int) -> String {
                guard i >= 0, i < r.count else { return "" }
                return r[i].trimmingCharacters(in: .whitespacesAndNewlines)
            }

            let address = cell(map.address)
            let product = cell(map.product)
            guard !address.isEmpty || !product.isEmpty else { continue }

            let stop = cell(map.stop)
            if stop.contains("停") || stop.contains("暂停") || stop == "1" || stop.lowercased() == "yes" { continue }

            let qty = Int(cell(map.quantity)) ?? 1
            if qty <= 0 { continue }

            let groupCell = cell(map.group)
            let buildingCell = cell(map.building)
            let inferred = AddressParser.inferGroupAndBuilding(address, knownGroups: Array(knownGroups))
            let group = groupCell.isEmpty ? inferred.group : groupCell
            let building = buildingCell.isEmpty ? inferred.building : buildingCell

            let split = AddressParser.splitHints(address)
            let order = Order(
                id: "row-\(idx)-\(abs((address + product).hash))",
                group: group.isEmpty ? "待归类" : group,
                building: building.isEmpty ? "未分栋" : building,
                address: address,
                shortAddress: split.clean,
                product: product,
                note: cell(map.note),
                items: [LineItem(name: product.isEmpty ? "商品" : product, qty: qty)],
                hint: split.hints.joined(separator: "、")
            )
            result.append(order)
        }
        return result
    }
}

// MARK: - Sheet XML 解析

private final class SheetXMLParser: NSObject, XMLParserDelegate {
    private let sharedStrings: [String]
    private(set) var rows: [[String]] = []
    private var currentRow: [String] = []
    private var currentCellText = ""
    private var currentCellType = ""

    init(sharedStrings: [String]) { self.sharedStrings = sharedStrings }

    func parse(_ xml: String) -> Bool {
        let parser = XMLParser(data: xml.data(using: .utf8) ?? Data())
        parser.delegate = self
        return parser.parse()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        if elementName == "row" { currentRow = [] }
        else if elementName == "c" { currentCellText = ""; currentCellType = attributeDict["t"] ?? "" }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentCellText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "c" {
            let value: String
            if currentCellType == "s", let idx = Int(currentCellText), idx < sharedStrings.count {
                value = sharedStrings[idx]
            } else {
                value = currentCellText
            }
            currentRow.append(value)
        } else if elementName == "row" {
            rows.append(currentRow)
        }
    }
}

// MARK: - GB18030 编码支持

private extension String.Encoding {
    static var gb18030: String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    }
}
