import Foundation
import Compression
import CryptoKit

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
        return buildOrders(from: rows)
    }

    private func decodeText(_ data: Data) -> String? {
        if let s = String(data: data, encoding: .utf8) { return s }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let s = String(data: data, encoding: gb18030) { return s }
        let gbk = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_2312_80.rawValue)))
        return String(data: data, encoding: gbk)
    }

    /// 解析 CSV 行，支持引号包裹与逗号转义
    func parseCSVRows(_ data: Data) -> [[String]] {
        parseCSVRows(decodeText(data) ?? "")
    }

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
              let workbookXML = files["xl/workbook.xml"],
              let relsXML = files["xl/_rels/workbook.xml.rels"] else { return [] }

        let shared = files["xl/sharedStrings.xml"].map(parseSharedStrings) ?? []
        guard let sheetPath = firstSheetPath(workbookXML: workbookXML, relationshipsXML: relsXML),
              let sheetXML = files[sheetPath] else { return [] }
        let rows = parseSheet(sheetXML, sharedStrings: shared)
        return buildOrders(from: rows)
    }

    /// 读取首张工作表的原始行，供结构不同的接奶表单独解析。
    func parseXLSXRows(_ data: Data) -> [[String]] {
        guard let files = unzip(data),
              let workbookXML = files["xl/workbook.xml"],
              let relationshipsXML = files["xl/_rels/workbook.xml.rels"],
              let sheetPath = firstSheetPath(workbookXML: workbookXML, relationshipsXML: relationshipsXML),
              let sheetXML = files[sheetPath] else { return [] }
        let shared = files["xl/sharedStrings.xml"].map(parseSharedStrings) ?? []
        return parseSheet(sheetXML, sharedStrings: shared)
    }

    /// 诊断用：报告当前 XLSX 是否成功提取了必要部件及工作表行数。
    func diagnoseXLSX(_ data: Data) -> String {
        guard let files = unzip(data) else { return "ZIP 解包失败" }
        let required = ["xl/workbook.xml", "xl/_rels/workbook.xml.rels", "xl/sharedStrings.xml"]
        let missing = required.filter { files[$0] == nil }
        guard missing.isEmpty else { return "缺少部件：" + missing.joined(separator: ",") }
        guard let wb = files["xl/workbook.xml"], let rel = files["xl/_rels/workbook.xml.rels"],
              let sheetPath = firstSheetPath(workbookXML: wb, relationshipsXML: rel), let sheet = files[sheetPath] else {
            return "无法定位首张工作表"
        }
        let rows = parseSheet(sheet, sharedStrings: files["xl/sharedStrings.xml"].map(parseSharedStrings) ?? [])
        return "已读取 \(sheetPath)，\(rows.count) 行，\(rows.first?.count ?? 0) 列"
    }

    private func firstSheetPath(workbookXML: Data, relationshipsXML: Data) -> String? {
        guard let workbook = String(data: workbookXML, encoding: .utf8),
              let relationships = String(data: relationshipsXML, encoding: .utf8),
              let sheetRegex = try? NSRegularExpression(pattern: #"<sheet\b[^>]*r:id="([^"]+)""#),
              let relationshipRegex = try? NSRegularExpression(pattern: #"<Relationship\b(?=[^>]*\bId="([^"]+)")(?=[^>]*\bTarget="([^"]+)")[^>]*/?>"#) else { return nil }
        let workbookNS = workbook as NSString
        guard let sheetMatch = sheetRegex.firstMatch(in: workbook, range: NSRange(location: 0, length: workbookNS.length)),
              sheetMatch.numberOfRanges > 1 else { return nil }
        let relationshipID = workbookNS.substring(with: sheetMatch.range(at: 1))
        let relationshipsNS = relationships as NSString
        let matches = relationshipRegex.matches(in: relationships, range: NSRange(location: 0, length: relationshipsNS.length))
        guard let relationshipMatch = matches.first(where: {
            $0.numberOfRanges > 2 && relationshipsNS.substring(with: $0.range(at: 1)) == relationshipID
        }) else { return nil }
        let value = relationshipsNS.substring(with: relationshipMatch.range(at: 2)).replacingOccurrences(of: "\\", with: "/")
        if value.hasPrefix("/") { return String(value.dropFirst()) }
        if value.hasPrefix("xl/") { return value }
        return "xl/" + value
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

        while pos + 46 <= bytes.count {
            // 0x02014b50 为 central directory：local header 无数据描述符时也可安全结束。
            if u32(pos) == 0x02014b50 || u32(pos) == 0x06054b50 { break }
            guard u32(pos) == 0x04034b50 else { break }   // PK\x03\x04
            let method = u16(pos + 8)
            var compressedSize = Int(u32(pos + 18))
            var uncompressedSize = Int(u32(pos + 22))
            let nameLength = Int(u16(pos + 26))
            let extraLength = Int(u16(pos + 28))
            let flags = u16(pos + 6)
            let nameStart = pos + 30
            guard nameStart + nameLength + extraLength <= bytes.count else { break }

            guard let name = String(bytes: bytes[nameStart..<(nameStart + nameLength)], encoding: .utf8) else {
                break
            }
            let dataStart = nameStart + nameLength + extraLength
            // WPS/Excel XLSX commonly stores explicit directory records (for example `xl/`)
            // with zero sizes. They have no payload; advance to the next local entry instead
            // of stopping before workbook.xml/sharedStrings.xml are reached.
            if name.hasSuffix("/"), compressedSize == 0 {
                pos = dataStart
                continue
            }
            if flags & 0x0008 != 0 {
                // ZIP data descriptor sets sizes after the compressed payload. Read its CRC/size tuple from
                // the central-directory record instead of treating zero local-header sizes as empty data.
                var cursor = dataStart
                while cursor + 30 <= bytes.count {
                    if u32(cursor) == 0x02014b50 {
                        let recordNameLength = Int(u16(cursor + 28))
                        let recordExtraLength = Int(u16(cursor + 30))
                        let recordCommentLength = Int(u16(cursor + 32))
                        guard cursor + 46 + recordNameLength <= bytes.count else { break }
                        let recordName = String(bytes: bytes[(cursor + 46)..<(cursor + 46 + recordNameLength)], encoding: .utf8)
                        if recordName == name {
                            compressedSize = Int(u32(cursor + 20))
                            uncompressedSize = Int(u32(cursor + 24))
                            break
                        }
                        cursor += 46 + recordNameLength + recordExtraLength + recordCommentLength
                    } else if u32(cursor) == 0x06054b50 {
                        break
                    } else {
                        cursor += 1
                    }
                }
            }
            guard compressedSize > 0 else { break }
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
        guard parser.parse(xml) else { return [] }
        return expandMergedCells(parser.rows, mergeReferences: parser.mergeReferences)
    }

    private func expandMergedCells(_ rows: [[String]], mergeReferences: [String]) -> [[String]] {
        var result = rows
        for reference in mergeReferences {
            let ends = reference.split(separator: ":", omittingEmptySubsequences: false)
            guard ends.count == 2,
                  let start = spreadsheetCell(String(ends[0])),
                  let end = spreadsheetCell(String(ends[1])),
                  end.row >= start.row, end.column >= start.column,
                  start.row < result.count, start.column < result[start.row].count else { continue }
            let value = result[start.row][start.column]
            guard !value.isEmpty else { continue }
            for rowIndex in start.row...min(end.row, result.count - 1) {
                if result[rowIndex].count <= end.column {
                    result[rowIndex].append(contentsOf: repeatElement("", count: end.column + 1 - result[rowIndex].count))
                }
                for columnIndex in start.column...end.column where result[rowIndex][columnIndex].isEmpty {
                    result[rowIndex][columnIndex] = value
                }
            }
        }
        return result
    }

    private func spreadsheetCell(_ reference: String) -> (row: Int, column: Int)? {
        let letters = String(reference.prefix { $0.isLetter })
        let digits = String(reference.dropFirst(letters.count).prefix { $0.isNumber })
        guard !letters.isEmpty, let row = Int(digits), row > 0 else { return nil }
        let column = letters.uppercased().unicodeScalars.reduce(0) { partial, scalar in
            partial * 26 + Int(scalar.value - 64)
        } - 1
        return (row - 1, column)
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

    private func buildOrders(from allRows: [[String]]) -> [Order] {
        guard !allRows.isEmpty else { return [] }
        let headerIndex = findHeaderRow(in: allRows)
        let headers = allRows[headerIndex]
        let rows = Array(allRows.dropFirst(headerIndex + 1))
        let map = ColumnMap.detect(headers)
        guard map.address >= 0 || map.product >= 0 else { return [] }
        var knownGroups = Set<String>()
        for r in rows {
            if map.group >= 0, map.group < r.count {
                let g = r[map.group].trimmingCharacters(in: .whitespacesAndNewlines)
                if !g.isEmpty { knownGroups.insert(g) }
            }
        }

        var result: [Order] = []
        var lastAddress = ""
        var lastProduct = ""
        var lastNote = ""
        for (idx, r) in rows.enumerated() {
            func cell(_ i: Int) -> String {
                guard i >= 0, i < r.count else { return "" }
                return r[i].trimmingCharacters(in: .whitespacesAndNewlines)
            }

            var address = cell(map.address)
            var product = cell(map.product)
            var note = cell(map.note)
            if address.isEmpty {
                address = lastAddress
            } else {
                lastAddress = address
            }
            if product.isEmpty {
                product = lastProduct
            } else {
                lastProduct = product
            }
            if note.isEmpty { note = lastNote } else { lastNote = note }
            guard !address.isEmpty, !product.isEmpty else { continue }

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
                id: stableOrderID(address: address, product: product, rowIndex: idx),
                group: group.isEmpty ? "待归类" : group,
                building: building.isEmpty ? "未分栋" : building,
                address: address,
                shortAddress: split.clean,
                product: product,
                note: note,
                items: [LineItem(name: product.isEmpty ? "商品" : product, qty: qty)],
                hint: split.hints.joined(separator: "、")
            )
            result.append(order)
        }
        return result
    }

    /// 表头可能位于标题、配送日期和商品合计等说明行之后。
    private func findHeaderRow(in rows: [[String]]) -> Int {
        let limit = min(rows.count, 30)
        for index in 0..<limit {
            let headers = rows[index].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            let hasAddress = headers.contains { $0.contains("地址") || $0.localizedCaseInsensitiveContains("address") }
            let hasProduct = headers.contains { header in
                ["今日配送", "配送", "商品", "产品", "奶品"].contains { header.contains($0) }
            }
            if hasAddress && hasProduct { return index }
        }
        return 0
    }

    /// Swift 的 hashValue 会在每次启动时随机化，不能用于跨次导入的订单主键。
    private func stableOrderID(address: String, product: String, rowIndex: Int) -> String {
        let source = "\(address.trimmingCharacters(in: .whitespacesAndNewlines))|\(product.trimmingCharacters(in: .whitespacesAndNewlines))|\(rowIndex)"
        let digest = SHA256.hash(data: Data(source.utf8))
        return "order-" + digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Sheet XML 解析

private final class SheetXMLParser: NSObject, XMLParserDelegate {
    private let sharedStrings: [String]
    private(set) var rows: [[String]] = []
    private var currentRow: [String] = []
    private var currentCellText = ""
    private var currentCellType = ""
    private var currentColumn = 0
    private(set) var mergeReferences: [String] = []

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
        else if elementName == "c" {
            currentCellText = ""
            currentCellType = attributeDict["t"] ?? ""
            if let ref = attributeDict["r"] { currentColumn = Self.columnIndex(from: ref) }
        } else if elementName == "mergeCell", let ref = attributeDict["ref"] {
            mergeReferences.append(ref)
        }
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
            if currentRow.count <= currentColumn {
                currentRow.append(contentsOf: repeatElement("", count: currentColumn + 1 - currentRow.count))
            }
            currentRow[currentColumn] = value
        } else if elementName == "row" {
            rows.append(currentRow)
        }
    }

    private static func columnIndex(from reference: String) -> Int {
        let letters = reference.prefix { $0.isLetter }
        return letters.uppercased().unicodeScalars.reduce(0) { partial, scalar in
            partial * 26 + Int(scalar.value - 64)
        } - 1
    }
}

// MARK: - GB18030 编码支持

private extension String.Encoding {
    static var gb18030: String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    }
}
