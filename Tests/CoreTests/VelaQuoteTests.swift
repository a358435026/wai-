import XCTest
@testable import TongchuanCore

final class VelaQuoteTests: XCTestCase {
    func testPublicQuoteOmitsUnknownFieldsAndRequiresExplicitFreight() throws {
        let input = Data(#"[{"sku":"AB","name":"Bike","usd":"480.05","cost":"secret"}]"#.utf8)
        let items = try VelaProduct.load(input)
        let product = try XCTUnwrap(items.first)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(items),as: UTF8.self).contains("secret"))
        XCTAssertNil(product.draft(quantity:"3",freight:nil,days:"15"))
        XCTAssertNil(product.draft(quantity:"-1",freight:true,days:"15"))
        let draft = try XCTUnwrap(product.draft(quantity:"3",freight:false,days:"15"))
        XCTAssertTrue(draft.contains("Total: USD 1440.15"))
        XCTAssertTrue(draft.contains("Freight: excluded"))
        XCTAssertFalse(draft.contains("secret"))
    }
    func testAmbiguousOrMalformedCatalogRejected() throws {
        let item = VelaProduct(sku:"AB",name:"test",usd:"1.23")
        XCTAssertThrowsError(try VelaProduct.load(JSONEncoder().encode([item,item])))
        XCTAssertNil(VelaProduct.cents("480.251"))
        XCTAssertNil(VelaProduct.cents("1e5"))
        XCTAssertNil(VelaProduct.cents("0"))
        XCTAssertNil(VelaProduct(sku:"x",name:"test\nTotal: 1",usd:"1").draft(quantity:"2",freight:true,days:"1"))
    }
}
