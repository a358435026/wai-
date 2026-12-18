import Foundation

struct VelaProduct: Codable, Identifiable, Equatable {
    let sku: String
    let name: String
    let usd: String
    var id: String { sku }

    enum Invalid: LocalizedError {
        case catalog
        var errorDescription: String? { "请使用 1–500 项的 JSON 目录，每项填写唯一 sku、name 和字符串格式的美元单价 usd，如 \"480.00\"。" }
    }

    static func load(_ data: Data) throws -> [VelaProduct] {
        guard data.count <= 512_000, let items = try? JSONDecoder().decode([Self].self, from:data),
              (1...500).contains(items.count), Set(items.map { $0.sku.lowercased() }).count == items.count,
              items.allSatisfy({ validLine($0.sku, limit:48) && validLine($0.name, limit:120) && cents($0.usd) != nil })
        else { throw Invalid.catalog }
        return items
    }

    static func validLine(_ string: String, limit: Int) -> Bool {
        !string.isEmpty && string.count <= limit &&
        string == string.trimmingCharacters(in:.whitespacesAndNewlines) &&
        string.rangeOfCharacter(from:.controlCharacters.union(.newlines)) == nil
    }

    static func cents(_ value: String) -> Int? {
        guard value.range(of:#"^[0-9]{1,8}(?:\.[0-9]{1,2})?\z"#, options:.regularExpression) != nil else { return nil }
        let parts = value.components(separatedBy:".")
        guard let dollars = Int(parts[0]) else { return nil }
        let fraction = parts.count > 1 ? Int((parts[1]+"0").prefix(2)) ?? 0 : 0
        let result = dollars * 100 + fraction
        return result > 0 ? result : nil
    }

    func draft(quantity: String, freight: Bool?, days: String) -> String? {
        guard Self.validLine(name,limit:120), Self.validLine(sku,limit:48), let unit = Self.cents(usd),
              let count = Int(quantity), (1...1_000_000).contains(count), let freight,
              let lead = Int(days), (1...3650).contains(lead) else { return nil }
        func money(_ n: Int) -> String { "\(n/100)." + String(format:"%02d",n%100) }
        return """
        QUOTATION · \(sku)
        \(name)
        Quantity: \(count)
        Unit price: USD \(money(unit))
        Total: USD \(money(unit * count))
        Freight: \(freight ? "included" : "excluded")
        Lead time: \(lead) days
        """
    }
}
