import Foundation
struct SaveKeys: Sendable { let key: Data; let counter: Data; let inner: [UInt32]; let outer: [UInt32] }
struct MoneyState: Sendable { var luciaCash=0; var jasonCash=0; var luciaBank=0; var jasonBank=0; var luciaSavings=0; var jasonSavings=0; var bankCapacity=0; var savingsCapacity=0 }
enum SaveEngine {
    static func fetchKeys() async throws -> SaveKeys { SaveKeys(key: Data(), counter: Data(), inner: [], outer: []) }
    static func decodeASAV(_ data: Data, keys: SaveKeys) throws -> Data { data }
    static func encodeASAV(jsav: Data, template: Data, keys: SaveKeys) throws -> Data { jsav }
    static func buildHeader(asav: Data) throws -> Data { Data(count: 296) }
    static func selfTest() -> [String] { ["stub"] }
}
enum MoneyEditor {
    static func scan(jsav: Data) throws -> MoneyState { MoneyState() }
    static func apply(jsav: Data, target: MoneyState) throws -> Data { jsav }
}
