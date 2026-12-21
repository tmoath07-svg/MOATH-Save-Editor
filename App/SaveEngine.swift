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
    if lit >= 15 { lz4AppendLength(&out, lit - 15) }
    out.append(contentsOf: src[anchor..<n])
    return out
}

// MARK: - SaveEngine: حاوية ASAV

enum SaveEngine {
    private static let headerSize = 0x170
    private static let trailerSize = 32
    private static let checksumSeed: UInt32 = 0x4BF672ED
    private static let maxJSAV = 64 * 1024 * 1024
    private static let maxContainer = 64 * 1024 * 1024

    private static let keysSourceURL =
        "https://raw.githubusercontent.com/alfizari/GTA-6-Save-decrypt/" +
        "ea3b8f4b83cd50c49c253016258994c5e912d7a9/gta6_save_tool.py"
    private static let keysSourceSHA256 =
        "c3d68ab1112b276d2bb91ceab80ad757e29e5216860b111b9e23ed3574605be4"
    private static let keysFingerprint =
        "b988fa760a79070220eefecbf274a5fc549f49d4d983a1d54cb6ac878ec09ebb"
    private static let maxKeyFile = 256 * 1024

    // MARK: جلب المفاتيح

    /// المفاتيح من التخزين المحلي إن وُجدت وتحقق بصمتها، وإلا تنزيل تلقائي من المصدر
    /// المنشور (حد 256KB)، تحقق SHA256 الملف وبصمة القيم، ثم حفظ في Application Support.
    static func fetchKeys() async throws -> SaveKeys {
        if let cached = loadCachedKeys() { return cached }

        guard let url = URL(string: keysSourceURL) else { throw fail("رابط مصدر المفاتيح غير صالح") }
        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await URLSession.shared.bytes(from: url)
        } catch {
            throw fail("تعذر تنزيل ملف المفاتيح: \(error.localizedDescription)")
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw fail("تنزيل ملف المفاتيح فشل (HTTP \(http.statusCode))")
        }
        var data = Data()
        data.reserveCapacity(64 * 1024)
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxKeyFile { throw fail("ملف المفاتيح أكبر من الحد المسموح") }
            }
        } catch let error as SaveEngineError {
            throw error
        } catch {
            throw fail("تعذر تنزيل ملف المفاتيح: \(error.localizedDescription)")
        }
        guard hexEncode(Data(SHA256.hash(data: data))) == keysSourceSHA256 else {
            throw fail("بصمة ملف المفاتيح لا تطابق المصدر المتوقع")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw fail("ملف المفاتيح ليس نصاً صالحاً")
        }
        let keys = try parseKeys(text: text)
        try verifyFingerprint(keys)
        storeCachedKeys(keys) // فشل الحفظ لا يمنع استخدام مفاتيح تحققنا منها للتو
        return keys
    }

    private static func verifyFingerprint(_ keys: SaveKeys) throws {
        guard keys.key.count == 32, keys.counter.count == 16,
              keys.inner.count == 8, keys.outer.count == 8 else {
            throw fail("أحجام قيم المفاتيح غير صحيحة")
        }
        var material = Data("save-garage xbox keys v1\u{0}".utf8)
        material.append(keys.key)
        material.append(keys.counter)
        for word in keys.inner + keys.outer {
            material.append(UInt8((word >> 24) & 0xff))
            material.append(UInt8((word >> 16) & 0xff))
            material.append(UInt8((word >> 8) & 0xff))
            material.append(UInt8(word & 0xff))
        }
        guard hexEncode(Data(SHA256.hash(data: material))) == keysFingerprint else {
            throw fail("قيم المفاتيح لا تطابق بصمة مفاتيح اللعبة")
        }
    }

    /// قراءة SAVE_KEY / INITIAL_COUNTER / INNER_STATE / OUTER_STATE نصياً فقط، دون تنفيذ أي شيء.
    private static func parseKeys(text: String) throws -> SaveKeys {
        func firstCapture(_ pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else {
                return nil
            }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            guard let match = regex.firstMatch(in: text, range: range),
                  match.numberOfRanges > 1,
                  let capture = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[capture])
        }
        func hexValue(_ name: String) throws -> Data {
            guard let hex = firstCapture("^\(name)\\s*=\\s*bytes\\.fromhex\\(\\s*\"([0-9a-fA-F]+)\"\\s*\\)"),
                  let data = hexDecode(hex) else {
                throw fail("لم أجد قيمة \(name) في ملف المفاتيح")
            }
            return data
        }
        func words(_ name: String) throws -> [UInt32] {
            guard let tuple = firstCapture("^\(name)\\s*=\\s*\\(([^)]*)\\)"),
                  let regex = try? NSRegularExpression(pattern: "0[xX][0-9a-fA-F]{1,8}\\b") else {
                throw fail("لم أجد قيمة \(name) في ملف المفاتيح")
            }
            let range = NSRange(tuple.startIndex..<tuple.endIndex, in: tuple)
            let found = regex.matches(in: tuple, range: range).compactMap { match -> UInt32? in
                guard let r = Range(match.range, in: tuple) else { return nil }
                return UInt32(tuple[r].dropFirst(2), radix: 16)
            }
            guard found.count == 8 else { throw fail("قيمة \(name) ليست 8 كلمات") }
            return found
        }
        return SaveKeys(key: try hexValue("SAVE_KEY"),
                        counter: try hexValue("INITIAL_COUNTER"),
                        inner: try words("INNER_STATE"),
                        outer: try words("OUTER_STATE"))
    }

    private static func cacheFileURL() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                                  in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent("SaveEngine", isDirectory: true)
            .appendingPathComponent("keys.json")
    }

    private static func loadCachedKeys() -> SaveKeys? {
        guard let url = cacheFileURL(),
              let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any],
              let keyHex = dict["key"] as? String,
              let counterHex = dict["counter"] as? String,
              let innerHex = dict["inner"] as? [String],
              let outerHex = dict["outer"] as? [String],
              let key = hexDecode(keyHex),
              let counter = hexDecode(counterHex) else { return nil }
        let inner = innerHex.compactMap { UInt32($0, radix: 16) }
        let outer = outerHex.compactMap { UInt32($0, radix: 16) }
        guard inner.count == 8, outer.count == 8 else { return nil }
        let keys = SaveKeys(key: key, counter: counter, inner: inner, outer: outer)
        guard (try? verifyFingerprint(keys)) != nil else { return nil }
        return keys
    }

    private static func storeCachedKeys(_ keys: SaveKeys) {
        guard let url = cacheFileURL() else { return }
        let dict: [String: Any] = [
            "key": hexEncode(keys.key),
            "counter": hexEncode(keys.counter),
            "inner": keys.inner.map(hexWord),
            "outer": keys.outer.map(hexWord),
            "fingerprint": keysFingerprint,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: فك الحاوية

    private static func headerChecksum(_ header: [UInt8]) -> UInt32 {
        var h = Array(header[..<headerSize])
        writeU32LE(&h, 0x160, 0)
        return joaatSigned(h, seed: checksumSeed)
    }

    /// ASAV -> JSAV مع تحقق magic وchecksum الرأس وذيل السلامة والحشو والأحجام.
    static func decodeASAV(_ data: Data, keys: SaveKeys) throws -> Data {
        let raw = [UInt8](data)
        guard raw.count >= headerSize, Array(raw[..<4]) == Array("ASAV".utf8) else {
            throw fail("الملف ليس حاوية ASAV")
        }
        let version = readU32LE(raw, 0x004)
        guard version == 1 || version == 2 else { throw fail("نسخة ASAV غير معروفة: \(version)") }
        guard readU32LE(raw, 0x014) == UInt32(headerSize) else { throw fail("حجم رأس ASAV غير متوقع") }
        guard readU32LE(raw, 0x160) == headerChecksum(raw) else {
            throw fail("checksum رأس ASAV لا يطابق: الملف تالف أو ليس من اللعبة")
        }
        let clearEnd = Int(readU32LE(raw, 0x018))     // 0x170 + طول LZ4 قبل الحشو
        let decodedEnd = Int(readU32LE(raw, 0x01C))   // 0x170 + طول JSAV
        let end = Int(readU32LE(raw, 0x168))          // 0x170 + ciphertext + 32
        guard end >= headerSize + 16 + trailerSize,
              (end - headerSize - trailerSize) % 16 == 0,
              end <= maxContainer else { throw fail("حقل نهاية حاوية ASAV غير صالح") }
        guard end <= raw.count else { throw fail("ملف ASAV مقطوع: الرأس يقول \(end) بايت والملف \(raw.count)") }
        guard clearEnd > headerSize, clearEnd <= end - trailerSize,
              decodedEnd > headerSize, decodedEnd - headerSize <= maxJSAV else {
            throw fail("أحجام ASAV في الرأس غير صالحة")
        }
        let covered = Array(raw[..<(end - trailerSize)])
        let trailer = Array(raw[end - trailerSize..<end])
        guard saveTrailer(keys: keys, covered: covered) == trailer else {
            throw fail("ذيل سلامة ASAV لا يطابق: الملف تالف أو المفاتيح خاطئة")
        }
        let ciphertext = Array(raw[headerSize..<end - trailerSize])
        let padded = try ctrCrypt(keys: keys, data: ciphertext)
        guard let compressed = pkcs7Unpad(padded) else { throw fail("حشو PKCS#7 غير صالح بعد فك التشفير") }
        guard compressed.count == clearEnd - headerSize else {
            throw fail("طول LZ4 المفكوك \(compressed.count) لا يطابق الرأس \(clearEnd - headerSize)")
        }
        let jsav = try lz4Decompress(compressed, limit: decodedEnd - headerSize)
        guard jsav.count == decodedEnd - headerSize else {
            throw fail("طول JSAV المفكوك \(jsav.count) لا يطابق الرأس \(decodedEnd - headerSize)")
        }
        guard jsav.count >= 4, Array(jsav[..<4]) == Array("JSAV".utf8) else {
            throw fail("محتوى الحاوية ليس JSAV")
        }
        return Data(jsav)
    }

    // MARK: بناء الحاوية

    /// JSAV + قالب رأس الأصل -> ASAV نسخة 2 (Xbox)، مع تحقق عكسي إلزامي بايت-ببايت.
    static func encodeASAV(jsav: Data, template: Data, keys: SaveKeys) throws -> Data {
        let jsavBytes = [UInt8](jsav)
        guard jsavBytes.count >= 4, Array(jsavBytes[..<4]) == Array("JSAV".utf8) else {
            throw fail("المحتوى المراد حزمه ليس JSAV")
        }
        guard jsavBytes.count <= maxJSAV else { throw fail("JSAV أكبر من الحد المسموح") }
        let templateBytes = [UInt8](template)
        guard templateBytes.count >= headerSize,
              Array(templateBytes[..<4]) == Array("ASAV".utf8),
              readU32LE(templateBytes, 0x014) == UInt32(headerSize) else {
            throw fail("قالب رأس ASAV غير صالح")
        }
        let compressed = lz4Compress(jsavBytes)
        var header = Array(templateBytes[..<headerSize])
        writeU32LE(&header, 0x004, 2)
        writeU32LE(&header, 0x018, UInt32(headerSize + compressed.count))
        writeU32LE(&header, 0x01C, UInt32(headerSize + jsavBytes.count))
        let ciphertext = try ctrCrypt(keys: keys, data: pkcs7Pad(compressed))
        writeU32LE(&header, 0x168, UInt32(headerSize + ciphertext.count + trailerSize))
        writeU32LE(&header, 0x160, 0)
        writeU32LE(&header, 0x160, headerChecksum(header))
        let covered = header + ciphertext
        let out = Data(covered + saveTrailer(keys: keys, covered: covered))
        let back = try decodeASAV(out, keys: keys)
        guard back == jsav else { throw fail("التحقق العكسي فشل: الحاوية الجديدة لا تعيد نفس JSAV") }
        return out
    }

    // MARK: Xbox "Save Game Header" (296 بايت)

    /// رأس 296 بايت المرافق لبيانات ASAV نسخة Xbox.
    static func buildHeader(asav: Data) throws -> Data {
        let raw = [UInt8](asav)
        guard raw.count >= headerSize, Array(raw[..<4]) == Array("ASAV".utf8) else {
            throw fail("الملف ليس حاوية ASAV")
        }
        guard readU32LE(raw, 0x004) == 2 else { throw fail("رأس Xbox يحتاج حاوية ASAV نسخة 2") }
        guard readU32LE(raw, 0x014) == UInt32(headerSize) else { throw fail("حجم رأس ASAV غير متوقع") }
        guard readU32LE(raw, 0x160) == headerChecksum(raw) else { throw fail("checksum رأس ASAV لا يطابق") }
        let end = Int(readU32LE(raw, 0x168))
        guard end >= headerSize + 16 + trailerSize, end <= raw.count else {
            throw fail("حقل نهاية حاوية ASAV غير صالح")
        }
        let container = Array(raw[..<end])
        var blob = [UInt8](repeating: 0, count: 296)
        writeU32LE(&blob, 0x00, 6)
        writeU32LE(&blob, 0x04, UInt32(container.count))
        writeU32LE(&blob, 0x08, joaatSigned(container, seed: 0))
        blob.replaceSubrange(0x10..<0x18, with: container[0x020..<0x028]) // وقت الحفظ u64
        blob.replaceSubrange(0x18..<0x1C, with: container[0x154..<0x158]) // list_param
        blob.replaceSubrange(0x1C..<0x24, with: container[0x018..<0x020]) // حقلا الأحجام
        blob.replaceSubrange(0x24..<0x124, with: container[0x028..<0x128]) // العنوان UTF-16
        var chain: UInt32 = 0
        for (lo, hi) in [(0x10, 0x18), (0x24, 0x124), (0x18, 0x1C), (0x1C, 0x20), (0x20, 0x24), (0x08, 0x0C)] {

enum MoneyEditor {
    static func scan(jsav: Data) throws -> MoneyState { MoneyState(luciaCash: 0, jasonCash: 0, luciaBank: 0, jasonBank: 0, luciaSavings: 0, jasonSavings: 0, bankCapacity: 0, savingsCapacity: 0) }
    static func apply(jsav: Data, target: MoneyState) throws -> Data { jsav }
}
extension SaveEngine { static func selfTest() -> [String] { ["stub"] } }
