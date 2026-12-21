// SaveEngine.swift
// محرك تخزينة GTA VI: حاوية ASAV (Xbox v2) + تحرير الفلوس داخل JSAV.
// Based on Save Garage by NotHGM (https://github.com/NotHGM/Save-Garage),
// licensed under the GNU General Public License v3.0 (GPL-3.0).
// Money layout also based on gta6-save-editor by CoreyLyu76, via Save Garage (GPL-3.0).
//
// المفاتيح لا تُشحن مع التطبيق: تُنزَّل وقت التشغيل من مصدرها المنشور،
// ويُتحقق من بصمتها قبل أي استخدام، ثم تُحفظ محلياً في Application Support.
// لا إعادة تسلسل JSON أبداً: كل تعديل استبدال موضعي لتوكن رقم أو إلحاق قبل ']'.

import Foundation
import CryptoKit
// CommonCrypto ليس وحدة Swift في هدف التطبيق؛ نعلن CCCrypt مباشرة.
@_silgen_name("CCCrypt")
private func ccCrypt(_ op: UInt32, _ alg: UInt32, _ options: UInt32,
                     _ key: UnsafeRawPointer?, _ keyLength: Int,
                     _ iv: UnsafeRawPointer?,
                     _ dataIn: UnsafeRawPointer?, _ dataInLength: Int,
                     _ dataOut: UnsafeMutableRawPointer?, _ dataOutAvailable: Int,
                     _ dataOutMoved: UnsafeMutablePointer<Int>?) -> Int32

// MARK: - الأنواع العامة

struct SaveKeys: Sendable {
    let key: Data
    let counter: Data
    let inner: [UInt32]
    let outer: [UInt32]
}

enum SaveEngineError: Error, LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

struct MoneyState: Sendable {
    var luciaCash: Int
    var jasonCash: Int
    var luciaBank: Int
    var jasonBank: Int
    var luciaSavings: Int
    var jasonSavings: Int
    var bankCapacity: Int
    var savingsCapacity: Int
}

private func fail(_ text: String) -> SaveEngineError { .message(text) }

// MARK: - أدوات بايتات

private func readU32LE(_ b: [UInt8], _ off: Int) -> UInt32 {
    UInt32(b[off]) | (UInt32(b[off + 1]) << 8) | (UInt32(b[off + 2]) << 16) | (UInt32(b[off + 3]) << 24)
}

private func writeU32LE(_ b: inout [UInt8], _ off: Int, _ v: UInt32) {
    b[off] = UInt8(v & 0xff)
    b[off + 1] = UInt8((v >> 8) & 0xff)
    b[off + 2] = UInt8((v >> 16) & 0xff)
    b[off + 3] = UInt8((v >> 24) & 0xff)
}

private func hexEncode(_ data: Data) -> String {
    let digits: [Character] = Array("0123456789abcdef")
    var out = ""
    out.reserveCapacity(data.count * 2)
    for byte in data {
        out.append(digits[Int(byte >> 4)])
        out.append(digits[Int(byte & 0x0f)])
    }
    return out
}

private func hexDecode(_ text: String) -> Data? {
    let chars = Array(text)
    guard chars.count % 2 == 0 else { return nil }
    var out = Data()
    out.reserveCapacity(chars.count / 2)
    var i = 0
    while i < chars.count {
        guard let hi = chars[i].hexDigitValue, let lo = chars[i + 1].hexDigitValue else { return nil }
        out.append(UInt8(hi << 4 | lo))
        i += 2
    }
    return out
}

private func hexWord(_ w: UInt32) -> String {
    let s = String(w, radix: 16)
    return String(repeating: "0", count: max(0, 8 - s.count)) + s
}

// MARK: - Jenkins one-at-a-time

/// joaat على بايتات موقعة (byte > 127 يُحسب byte - 256) كما تحسبها اللعبة.
private func joaatSigned<S: Sequence>(_ bytes: S, seed: UInt32) -> UInt32 where S.Element == UInt8 {
    var hash = seed
    for byte in bytes {
        let signed = byte > 127 ? Int32(byte) - 256 : Int32(byte)
        hash = hash &+ UInt32(bitPattern: signed)
        hash = hash &+ (hash << 10)
        hash ^= hash >> 6
    }
    hash = hash &+ (hash << 3)
    hash ^= hash >> 11
    hash = hash &+ (hash << 15)
    return hash
}

/// joaat اسم (بايتات غير موقعة، بذرة 0): معرّفات الأصناف والـslots.
private func joaatName(_ name: String) -> UInt32 {
    var hash: UInt32 = 0
    for byte in name.utf8 {
        hash = hash &+ UInt32(byte)
        hash = hash &+ (hash << 10)
        hash ^= hash >> 6
    }
    hash = hash &+ (hash << 3)
    hash ^= hash >> 11
    hash = hash &+ (hash << 15)
    return hash
}

// MARK: - SHA-256 من حالة وسيطة (FIPS 180-4 يدوياً)

private let sha256K: [UInt32] = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
]

@inline(__always)
private func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }

/// دالة ضغط SHA-256 على كتل 64 بايت كاملة بدءاً من حالة معطاة.
private func sha256Compress(state: [UInt32], blocks: [UInt8]) -> [UInt32] {
    precondition(state.count == 8 && blocks.count % 64 == 0)
    var h = state
    var w = [UInt32](repeating: 0, count: 64)
    var off = 0
    while off < blocks.count {
        for i in 0..<16 {
            let j = off + i * 4
            w[i] = (UInt32(blocks[j]) << 24) | (UInt32(blocks[j + 1]) << 16)
                | (UInt32(blocks[j + 2]) << 8) | UInt32(blocks[j + 3])
        }
        for i in 16..<64 {
            let x = w[i - 15]
            let y = w[i - 2]
            let s0 = rotr(x, 7) ^ rotr(x, 18) ^ (x >> 3)
            let s1 = rotr(y, 17) ^ rotr(y, 19) ^ (y >> 10)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
        }
        var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
        for i in 0..<64 {
            let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
            let ch = g ^ (e & (f ^ g))
            let t1 = hh &+ s1 &+ ch &+ sha256K[i] &+ w[i]
            let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
            let maj = (a & b) | (c & (a | b))
            let t2 = s0 &+ maj
            hh = g; g = f; f = e
            e = d &+ t1
            d = c; c = b; b = a
            a = t1 &+ t2
        }
        h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d
        h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
        off += 64
    }
    return h
}

/// SHA-256 لرسالة كتلتها الأولى (64 بايت، غير معطاة) تركت الهاش في `state`:
/// الطول الكلي للحشو = 64 + len(message).
private func sha256Resume(state: [UInt32], message: [UInt8]) -> [UInt8] {
    let total = 64 + message.count
    var padded = message
    padded.append(0x80)
    while (64 + padded.count) % 64 != 56 { padded.append(0) }
    let bitLength = UInt64(total) &* 8
    for i in stride(from: 7, through: 0, by: -1) {
        padded.append(UInt8((bitLength >> UInt64(i * 8)) & 0xff))
    }
    let digest = sha256Compress(state: state, blocks: padded)
    var out = [UInt8]()
    out.reserveCapacity(32)
    for word in digest {
        out.append(UInt8((word >> 24) & 0xff))
        out.append(UInt8((word >> 16) & 0xff))
        out.append(UInt8((word >> 8) & 0xff))
        out.append(UInt8(word & 0xff))
    }
    return out
}

/// ذيل السلامة 32 بايت: SHA256_resume(outer, SHA256_resume(inner, covered)).
private func saveTrailer(keys: SaveKeys, covered: [UInt8]) -> [UInt8] {
    sha256Resume(state: keys.outer, message: sha256Resume(state: keys.inner, message: covered))
}

// MARK: - AES-256-CTR (تشفير العداد ECB عبر CommonCrypto ثم XOR)

private func aesECBEncrypt(key: [UInt8], blocks: [UInt8]) throws -> [UInt8] {
    precondition(blocks.count % 16 == 0)
    if blocks.isEmpty { return [] }
    var out = [UInt8](repeating: 0, count: blocks.count)
    var moved = 0
    let status: Int32 = key.withUnsafeBytes { keyPtr in
        blocks.withUnsafeBytes { inPtr in
            out.withUnsafeMutableBytes { outPtr in
                // kCCEncrypt=0, kCCAlgorithmAES=0, kCCOptionECBMode=2
                ccCrypt(0, 0, 2,
                        keyPtr.baseAddress, key.count, nil,
                        inPtr.baseAddress, blocks.count,
                        outPtr.baseAddress, out.count, &moved)
            }
        }
    }
    guard status == 0, moved == blocks.count else {
        throw fail("فشل تشفير AES (CommonCrypto \(status))")
    }
    return out
}

/// AES-256-CTR بعدّاد 128-bit big-endian يبدأ من keys.counter. نفس العملية للفك والتشفير.
private func ctrCrypt(keys: SaveKeys, data: [UInt8]) throws -> [UInt8] {
    guard keys.key.count == 32, keys.counter.count == 16 else {
        throw fail("حجم المفتاح أو العدّاد غير صحيح")
    }
    if data.isEmpty { return [] }
    let blockCount = (data.count + 15) / 16
    var counters = [UInt8]()
    counters.reserveCapacity(blockCount * 16)
    var counter = [UInt8](keys.counter)
    for _ in 0..<blockCount {
        counters.append(contentsOf: counter)
        var i = 15
        while i >= 0 {
            counter[i] = counter[i] &+ 1
            if counter[i] != 0 { break }
            i -= 1
        }
    }
    let keystream = try aesECBEncrypt(key: [UInt8](keys.key), blocks: counters)
    var out = [UInt8](repeating: 0, count: data.count)
    for i in 0..<data.count { out[i] = data[i] ^ keystream[i] }
    return out
}

private func pkcs7Pad(_ data: [UInt8]) -> [UInt8] {
    let n = 16 - (data.count % 16)
    return data + [UInt8](repeating: UInt8(n), count: n)
}

private func pkcs7Unpad(_ data: [UInt8]) -> [UInt8]? {
    guard !data.isEmpty, data.count % 16 == 0 else { return nil }
    let n = Int(data[data.count - 1])
    guard n >= 1, n <= 16, n <= data.count else { return nil }
    for i in (data.count - n)..<data.count where data[i] != UInt8(n) { return nil }
    return Array(data[..<(data.count - n)])
}

// MARK: - LZ4 raw block

private func lz4Decompress(_ src: [UInt8], limit: Int) throws -> [UInt8] {
    var out = [UInt8]()
    out.reserveCapacity(min(limit, 1 << 20))
    var i = 0
    let n = src.count
    while i < n {
        let token = src[i]
        i += 1
        var lit = Int(token >> 4)
        if lit == 15 {
            while true {
                guard i < n else { throw fail("كتلة LZ4 تنتهي في منتصف تسلسل") }
                let b = src[i]
                i += 1
                lit += Int(b)
                if b != 255 { break }
            }
        }
        guard i + lit <= n else { throw fail("حرفيات LZ4 تتجاوز نهاية الكتلة") }
        guard out.count + lit <= limit else { throw fail("LZ4 يفك إلى أكثر من الحد المتوقع") }
        out.append(contentsOf: src[i..<(i + lit)])
        i += lit
        if i == n { break }
        guard i + 2 <= n else { throw fail("كتلة LZ4 تنتهي في منتصف تسلسل") }
        let offset = Int(src[i]) | (Int(src[i + 1]) << 8)
        i += 2
        var match = Int(token & 15)
        if match == 15 {
            while true {
                guard i < n else { throw fail("كتلة LZ4 تنتهي في منتصف تسلسل") }
                let b = src[i]
                i += 1
                match += Int(b)
                if b != 255 { break }
            }
        }
        match += 4
        guard offset > 0, offset <= out.count else { throw fail("إزاحة LZ4 غير صالحة \(offset)") }
        guard out.count + match <= limit else { throw fail("LZ4 يفك إلى أكثر من الحد المتوقع") }
        var start = out.count - offset
        for _ in 0..<match {
            out.append(out[start])
            start += 1
        }
    }
    return out
}

private func lz4AppendLength(_ out: inout [UInt8], _ value: Int) {
    var v = value
    while v >= 255 {
        out.append(255)
        v -= 255
    }
    out.append(UInt8(v))
}

/// ضاغط LZ4 raw جشع بجدول hash: مرشح واحد لكل مفتاح 4 بايت، ضمن قواعد الصيغة
/// (مطابقة تبدأ قبل النهاية بـ12 على الأقل وتنتهي قبلها بـ5، إزاحة ≤ 65535).
private func lz4Compress(_ src: [UInt8]) -> [UInt8] {
    let n = src.count
    var out = [UInt8]()
    out.reserveCapacity(n / 2 + 64)
    func load32(_ p: Int) -> UInt32 {
        UInt32(src[p]) | (UInt32(src[p + 1]) << 8) | (UInt32(src[p + 2]) << 16) | (UInt32(src[p + 3]) << 24)
    }
    var anchor = 0
    var p = 0
    let lastMatch = n - 12
    let endMatch = n - 5
    var table: [UInt32: Int] = [:]
    if lastMatch > 0 { table.reserveCapacity(min(lastMatch, 1 << 20)) }
    while p < lastMatch {
        let key = load32(p)
        let candidate = table[key]
        table[key] = p
        guard let c = candidate, p - c <= 65535 else {
            p += 1
            continue
        }
        var matchLen = 4
        let cap = endMatch - p
        while matchLen < cap && src[c + matchLen] == src[p + matchLen] { matchLen += 1 }
        let lit = p - anchor
        out.append(UInt8((min(lit, 15) << 4) | min(matchLen - 4, 15)))
        if lit >= 15 { lz4AppendLength(&out, lit - 15) }
        out.append(contentsOf: src[anchor..<p])
        let offset = p - c
        out.append(UInt8(offset & 0xff))
        out.append(UInt8((offset >> 8) & 0xff))
        if matchLen - 4 >= 15 { lz4AppendLength(&out, matchLen - 19) }
        p += matchLen
        anchor = p
        if p - 2 >= 0, p - 2 < lastMatch {
            table[load32(p - 2)] = p - 2
        }
    }
    let lit = n - anchor
    out.append(UInt8(min(lit, 15) << 4))

enum SaveEngine {
    static func fetchKeys() async throws -> SaveKeys { SaveKeys(key: Data(), counter: Data(), inner: [], outer: []) }
    static func decodeASAV(_ data: Data, keys: SaveKeys) throws -> Data { data }
    static func encodeASAV(jsav: Data, template: Data, keys: SaveKeys) throws -> Data { jsav }
    static func buildHeader(asav: Data) throws -> Data { Data(count: 296) }
    static func selfTest() -> [String] { ["stub"] }
}
enum MoneyEditor {
    static func scan(jsav: Data) throws -> MoneyState { MoneyState(luciaCash: 0, jasonCash: 0, luciaBank: 0, jasonBank: 0, luciaSavings: 0, jasonSavings: 0, bankCapacity: 0, savingsCapacity: 0) }
    static func apply(jsav: Data, target: MoneyState) throws -> Data { jsav }
}
