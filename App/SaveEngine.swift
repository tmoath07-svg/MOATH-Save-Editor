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
    var luciaCashAvailable = true
    var jasonCashAvailable = true
    var luciaBankAvailable = true
    var jasonBankAvailable = true
    var luciaSavingsAvailable = true
    var jasonSavingsAvailable = true
}

func fail(_ text: String) -> SaveEngineError { .message(text) }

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
func joaatName(_ name: String) -> UInt32 {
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

// Pure Swift AES-256 ECB encryption (no libraries).
// key: 32 bytes, blocks: multiple of 16 bytes (no padding added/removed).

private enum aesError: Error {
    case invalidKeyLength
    case invalidBlocksLength
}

private let aesSBox: [UInt8] = [
    0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
    0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
    0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
    0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
    0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
    0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
    0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
    0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
    0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
    0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
    0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
    0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
    0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
    0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
    0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
    0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16
]

// Rcon[1...7] is enough for AES-256 (Nk = 8, Nr = 14, 60 words);
// index 0 is unused padding so aesRcon[i] matches the standard Rcon[i].
private let aesRcon: [UInt8] = [0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40]

private func aesSubWord(_ word: [UInt8]) -> [UInt8] {
    return word.map { aesSBox[Int($0)] }
}

private func aesRotWord(_ word: [UInt8]) -> [UInt8] {
    return [word[1], word[2], word[3], word[0]]
}

// Expands a 32-byte key into 15 round keys (240 bytes).
private func aesExpandKey(_ key: [UInt8]) -> [UInt8] {
    let nk = 8          // key length in 32-bit words
    let totalWords = 60 // 4 * (Nr + 1), Nr = 14
    var w = key
    w.reserveCapacity(totalWords * 4)
    var i = nk
    while i < totalWords {
        var temp = Array(w[((i - 1) * 4)..<(i * 4)])
        if i % nk == 0 {
            temp = aesSubWord(aesRotWord(temp))
            temp[0] ^= aesRcon[i / nk]
        } else if i % nk == 4 {
            // AES-256-specific extra SubWord.
            temp = aesSubWord(temp)
        }
        for j in 0..<4 {
            w.append(w[(i - nk) * 4 + j] ^ temp[j])
        }
        i += 1
    }
    return w
}

private func aesAddRoundKey(_ state: inout [UInt8], _ roundKeys: [UInt8], _ round: Int) {
    for i in 0..<16 {
        state[i] ^= roundKeys[round * 16 + i]
    }
}

private func aesSubBytes(_ state: inout [UInt8]) {
    for i in 0..<16 {
        state[i] = aesSBox[Int(state[i])]
    }
}

// State is column-major: state[row + 4 * col]. Row r shifts left by r.
private func aesShiftRows(_ state: inout [UInt8]) {
    let s = state
    for row in 0..<4 {
        for col in 0..<4 {
            state[row + 4 * col] = s[row + 4 * ((col + row) % 4)]
        }
    }
}

private func aesXTime(_ x: UInt8) -> UInt8 {
    return (x << 1) ^ ((x & 0x80) != 0 ? 0x1b : 0x00)
}

private func aesMixColumns(_ state: inout [UInt8]) {
    for col in 0..<4 {
        let i = 4 * col
        let a0 = state[i], a1 = state[i + 1], a2 = state[i + 2], a3 = state[i + 3]
        // Multiplication by 2 is aesXTime, by 3 is aesXTime(x) ^ x.
        state[i]     = aesXTime(a0) ^ (aesXTime(a1) ^ a1) ^ a2 ^ a3
        state[i + 1] = a0 ^ aesXTime(a1) ^ (aesXTime(a2) ^ a2) ^ a3
        state[i + 2] = a0 ^ a1 ^ aesXTime(a2) ^ (aesXTime(a3) ^ a3)
        state[i + 3] = (aesXTime(a0) ^ a0) ^ a1 ^ a2 ^ aesXTime(a3)
    }
}

private func aesEncryptBlock(_ block: ArraySlice<UInt8>, _ roundKeys: [UInt8]) -> [UInt8] {
    var state = Array(block)
    aesAddRoundKey(&state, roundKeys, 0)
    for round in 1..<14 {
        aesSubBytes(&state)
        aesShiftRows(&state)
        aesMixColumns(&state)
        aesAddRoundKey(&state, roundKeys, round)
    }
    aesSubBytes(&state)
    aesShiftRows(&state)
    aesAddRoundKey(&state, roundKeys, 14)
    return state
}

private func aesECBEncrypt(key: [UInt8], blocks: [UInt8]) throws -> [UInt8] {
    guard key.count == 32 else { throw aesError.invalidKeyLength }
    guard blocks.count % 16 == 0 else { throw aesError.invalidBlocksLength }
    let roundKeys = aesExpandKey(key)
    var out: [UInt8] = []
    out.reserveCapacity(blocks.count)
    var offset = 0
    while offset < blocks.count {
        out.append(contentsOf: aesEncryptBlock(blocks[offset..<(offset + 16)], roundKeys))
        offset += 16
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
            chain = joaatSigned(blob[lo..<hi], seed: chain)
        }
        writeU32LE(&blob, 0x0C, chain)
        return Data(blob)
    }

    /// معلومات تعريفية من رأس ASAV: العنوان UTF-16 عند 0x28، وقت الحفظ
    /// u64 (epoch) عند 0x20. القيم غير الموجودة ترجع nil ولا تُخترع.
    static func saveInfo(asav: Data) -> (title: String?, savedAt: Date?) {
        let raw = [UInt8](asav)
        guard raw.count >= headerSize, Array(raw[..<4]) == Array("ASAV".utf8) else {
            return (nil, nil)
        }
        var units: [UInt16] = []
        var i = 0x028
        while i + 1 < 0x128 {
            let unit = UInt16(raw[i]) | UInt16(raw[i + 1]) << 8
            if unit == 0 { break }
            units.append(unit)
            i += 2
        }
        let title = String(decoding: units, as: UTF16.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var epoch: UInt64 = 0
        for k in 0..<8 { epoch |= UInt64(raw[0x020 + k]) << UInt64(k * 8) }
        let date = (1_000_000_000...4_000_000_000).contains(epoch)
            ? Date(timeIntervalSince1970: TimeInterval(epoch)) : nil
        return (title.isEmpty ? nil : title, date)
    }
}

// MARK: - محلل JSON مع تتبع مواضع التوكنات (للكتابة الموضعية دون إعادة تسلسل)

indirect enum JSONNode {
    case object([(String, JSONNode)], Range<Int>)
    case array([JSONNode], Range<Int>)
    case string(String, Range<Int>)
    case number(String, Range<Int>)
    case bool(Bool, Range<Int>)
    case null(Range<Int>)

    var range: Range<Int> {
        switch self {
        case .object(_, let r), .array(_, let r), .string(_, let r),
             .number(_, let r), .bool(_, let r), .null(let r):
            return r
        }
    }

    func member(_ key: String) -> JSONNode? {
        guard case .object(let members, _) = self else { return nil }
        return members.first(where: { $0.0 == key })?.1
    }

    /// عناصر مصفوفة عادية أو مغلفة {"$content": .., "$data": [...]}.
    var dataElements: [JSONNode]? {
        switch self {
        case .array(let elements, _):
            return elements
        case .object:
            guard let data = member("$data"), case .array(let elements, _) = data else { return nil }
            return elements
        default:
            return nil
        }
    }

    /// عقدة المصفوفة نفسها (للإلحاق قبل ']') سواء كانت عادية أو داخل $data.
    var dataArrayNode: JSONNode? {
        switch self {
        case .array:
            return self
        case .object:
            guard let data = member("$data"), case .array = data else { return nil }
            return data
        default:
            return nil
        }
    }

    var int64Value: Int64? {
        guard case .number(let token, _) = self else { return nil }
        if let value = Int64(token) { return value }
        if let double = Double(token), double == double.rounded(),
           double >= Double(Int64.min), double <= Double(Int64.max) {
            return Int64(double)
        }
        return nil
    }

    var doubleValue: Double? {
        guard case .number(let token, _) = self else { return nil }
        return Double(token)
    }

    var boolValue: Bool? {
        guard case .bool(let value, _) = self else { return nil }
        return value
    }

    var members: [(String, JSONNode)] {
        guard case .object(let members, _) = self else { return [] }
        return members
    }

    func path(_ keys: [String]) -> JSONNode? {
        var node: JSONNode? = self
        for key in keys { node = node?.member(key) }
        return node
    }
}

struct JSONSpanParser {
    let bytes: [UInt8]
    var pos = 0

    mutating func parse() throws -> JSONNode {
        let node = try parseValue(depth: 0)
        skipWhitespace()
        guard pos == bytes.count else { throw fail("نص JSON فيه زوائد بعد نهايته") }
        return node
    }

    private mutating func skipWhitespace() {
        while pos < bytes.count, bytes[pos] == 0x20 || bytes[pos] == 0x09 || bytes[pos] == 0x0A || bytes[pos] == 0x0D {
            pos += 1
        }
    }

    private mutating func parseValue(depth: Int) throws -> JSONNode {
        guard depth < 200 else { throw fail("JSON متداخل بعمق غير معقول") }
        skipWhitespace()
        guard pos < bytes.count else { throw fail("JSON ينتهي فجأة") }
        switch bytes[pos] {
        case 0x7B: return try parseObject(depth: depth)   // {
        case 0x5B: return try parseArray(depth: depth)    // [
        case 0x22:                                          // "
            let (text, range) = try parseString()
            return .string(text, range)
        case 0x74: return try parseLiteral("true", .bool(true, pos..<pos + 4))
        case 0x66: return try parseLiteral("false", .bool(false, pos..<pos + 5))
        case 0x6E: return try parseLiteral("null", .null(pos..<pos + 4))
        default: return try parseNumber()
        }
    }

    private mutating func parseLiteral(_ literal: String, _ node: JSONNode) throws -> JSONNode {
        let lit = Array(literal.utf8)
        guard pos + lit.count <= bytes.count, Array(bytes[pos..<pos + lit.count]) == lit else {
            throw fail("قيمة JSON غير صالحة عند \(pos)")
        }
        pos += lit.count
        return node
    }

    private mutating func parseObject(depth: Int) throws -> JSONNode {
        let start = pos
        pos += 1
        var members: [(String, JSONNode)] = []
        skipWhitespace()
        if pos < bytes.count, bytes[pos] == 0x7D {
            pos += 1
            return .object(members, start..<pos)
        }
        while true {
            skipWhitespace()
            guard pos < bytes.count, bytes[pos] == 0x22 else { throw fail("مفتاح JSON غير صالح عند \(pos)") }
            let (key, _) = try parseString()
            skipWhitespace()
            guard pos < bytes.count, bytes[pos] == 0x3A else { throw fail("JSON ينقصه ':' عند \(pos)") }
            pos += 1
            members.append((key, try parseValue(depth: depth + 1)))
            skipWhitespace()
            guard pos < bytes.count else { throw fail("JSON ينتهي فجأة") }
            if bytes[pos] == 0x2C { pos += 1; continue }
            if bytes[pos] == 0x7D { pos += 1; break }
            throw fail("JSON غير صالح عند \(pos)")
        }
        return .object(members, start..<pos)
    }

    private mutating func parseArray(depth: Int) throws -> JSONNode {
        let start = pos
        pos += 1
        var elements: [JSONNode] = []
        skipWhitespace()
        if pos < bytes.count, bytes[pos] == 0x5D {
            pos += 1
            return .array(elements, start..<pos)
        }
        while true {
            elements.append(try parseValue(depth: depth + 1))
            skipWhitespace()
            guard pos < bytes.count else { throw fail("JSON ينتهي فجأة") }
            if bytes[pos] == 0x2C { pos += 1; continue }
            if bytes[pos] == 0x5D { pos += 1; break }
            throw fail("JSON غير صالح عند \(pos)")
        }
        return .array(elements, start..<pos)
    }

    private mutating func parseString() throws -> (String, Range<Int>) {
        let start = pos
        pos += 1
        var result = ""
        var runStart = pos
        while pos < bytes.count {
            let byte = bytes[pos]
            if byte == 0x22 {
                result += String(decoding: bytes[runStart..<pos], as: UTF8.self)
                pos += 1
                return (result, start..<pos)
            }
            if byte == 0x5C { // backslash
                result += String(decoding: bytes[runStart..<pos], as: UTF8.self)
                pos += 1
                guard pos < bytes.count else { break }
                switch bytes[pos] {
                case 0x22: result += "\""
                case 0x5C: result += "\\"
                case 0x2F: result += "/"
                case 0x62: result += "\u{08}"
                case 0x66: result += "\u{0C}"
                case 0x6E: result += "\n"
                case 0x72: result += "\r"
                case 0x74: result += "\t"
                case 0x75: // \uXXXX
                    guard let scalar = try parseUnicodeEscape() else {
                        throw fail("تسلسل \\u غير صالح في JSON")
                    }
                    result.unicodeScalars.append(scalar)
                    runStart = pos
                    continue
                default:
                    throw fail("تسلسل هروب غير صالح في JSON")
                }
                pos += 1
                runStart = pos
                continue
            }
            pos += 1
        }
        throw fail("سلسلة JSON غير منتهية")
    }

    /// pos عند 'u'؛ يستهلك uXXXX وزوج surrogate إن وجد.
    private mutating func parseUnicodeEscape() throws -> UnicodeScalar? {
        func hex4(at index: Int) -> UInt32? {
            guard index + 4 < bytes.count else { return nil }
            var value: UInt32 = 0
            for i in index + 1...index + 4 {
                guard let digit = Character(UnicodeScalar(bytes[i])).hexDigitValue else { return nil }
                value = value << 4 | UInt32(digit)
            }
            return value
        }
        guard let first = hex4(at: pos) else { return nil }
        pos += 5
        if (0xD800...0xDBFF).contains(first),
           pos + 1 < bytes.count, bytes[pos] == 0x5C, bytes[pos + 1] == 0x75,
           let second = hex4(at: pos + 1), (0xDC00...0xDFFF).contains(second) {
            pos += 6
            return UnicodeScalar(0x10000 + ((first - 0xD800) << 10) + (second - 0xDC00))
        }
        return UnicodeScalar(first)
    }

    private mutating func parseNumber() throws -> JSONNode {
        let start = pos
        while pos < bytes.count {
            let byte = bytes[pos]
            if (0x30...0x39).contains(byte) || byte == 0x2D || byte == 0x2B
                || byte == 0x2E || byte == 0x65 || byte == 0x45 {
                pos += 1
            } else { break }
        }
        guard pos > start else { throw fail("قيمة JSON غير صالحة عند \(pos)") }
        let token = String(decoding: bytes[start..<pos], as: UTF8.self)
        guard Double(token) != nil else { throw fail("رقم JSON غير صالح: \(token)") }
        return .number(token, start..<pos)
    }
}

/// تجميع تعديلات نصية على قسم واحد: استبدال توكنات أرقام (مع تحقق القديم)
/// وإلحاقات قبل ']'، تُطبق من الأكبر موضعاً للأصغر حتى لا تتحرك المواضع.
final class SectionEditor {
    let original: [UInt8]
    private var replacements: [(Range<Int>, [UInt8])] = []
    private var appends: [Int: (empty: Bool, values: [String])] = [:] // موضع ']' -> قيم

    init(_ bytes: [UInt8]) { original = bytes }

    var isDirty: Bool { !replacements.isEmpty || !appends.isEmpty }

    func rawText(_ node: JSONNode) -> String {
        String(decoding: original[node.range], as: UTF8.self)
    }
    func setNumber(_ node: JSONNode, old: Int64, new: Int64) throws {
        guard node.int64Value == old else {
            throw fail("التحقق من التوكن القديم فشل (متوقع \(old))")
        }
        if old == new { return }
        replacements.append((node.range, Array(String(new).utf8)))
    }

    /// استبدال توكن رقم بقيمة عشرية بصيغة اللعبة (6 خانات).
    func setDouble(_ node: JSONNode, old: Double, new: Double) throws {
        guard let current = node.doubleValue, abs(current - old) <= max(1e-6, abs(old) * 1e-6) else {
            throw fail("التحقق من التوكن القديم فشل (متوقع \(old))")
        }
        if abs(old - new) <= 1e-9 { return }
        replacements.append((node.range, Array(String(format: "%.6f", new).utf8)))
    }

    func setBool(_ node: JSONNode, old: Bool, new: Bool) throws {
        guard node.boolValue == old else {
            throw fail("التحقق من التوكن القديم فشل (متوقع \(old))")
        }
        if old == new { return }
        replacements.append((node.range, Array((new ? "true" : "false").utf8)))
    }

    func appendValue(arrayNode: JSONNode, value: String) throws {
        guard case .array(let elements, let range) = arrayNode else {
            throw fail("هدف الإلحاق ليس مصفوفة")
        }
        let bracket = range.upperBound - 1
        if var entry = appends[bracket] {
            entry.values.append(value)
            appends[bracket] = entry
        } else {
            appends[bracket] = (empty: elements.isEmpty, values: [value])
        }
    }

    func finalize() throws -> [UInt8] {
        var edits = replacements
        for (bracket, entry) in appends {
            let text = (entry.empty ? "" : ",") + entry.values.joined(separator: ",")
            edits.append((bracket..<bracket, Array(text.utf8)))
        }
        let ascending = edits.sorted { $0.0.lowerBound < $1.0.lowerBound }
        for i in 1..<max(ascending.count, 1) where ascending[i].0.lowerBound < ascending[i - 1].0.upperBound {
            throw fail("تعديلات نصية متداخلة")
        }
        var out = original
        for (range, replacement) in edits.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) {
            out.replaceSubrange(range, with: replacement)
        }
        // القسم المعدل يجب أن يبقى JSON صالحاً
        var parser = JSONSpanParser(bytes: out)
        _ = try parser.parse()
        return out
    }
}

// MARK: - بنية JSAV

struct JSAVFile {
    var head: [UInt8]                 // حتى أول قسم (يشمل الفهرس)
    var entries: [[UInt32]]           // [hash, ?, ?, offset, size] لكل قسم بترتيب الملف
    var sections: [[UInt8]]
    var gaps: [[UInt8]]               // بين الأقسام
    var tail: [UInt8]                 // 4 بايتات بعد آخر قسم
    let originalLength: Int

    init(_ data: Data) throws {
        let bytes = [UInt8](data)
        guard bytes.count >= 16, Array(bytes[..<4]) == Array("JSAV".utf8) else {
            throw fail("الملف ليس JSAV")
        }
        guard readU32LE(bytes, 4) == 3 else { throw fail("نسخة JSAV غير مدعومة: \(readU32LE(bytes, 4))") }
        let count = Int(readU32LE(bytes, 8)) + Int(readU32LE(bytes, 12))
        guard count > 0, count <= 4096, 16 + 20 * count <= bytes.count else {
            throw fail("عدد أقسام JSAV غير صالح: \(count)")
        }
        var parsed: [[UInt32]] = []
        for i in 0..<count {
            let base = 16 + 20 * i
            parsed.append((0..<5).map { readU32LE(bytes, base + 4 * $0) })
        }
        // الأقسام بترتيب الملف، غير متداخلة، بعد الفهرس
        var cursor = 16 + 20 * count
        for entry in parsed {
            let offset = Int(entry[3])
            let size = Int(entry[4])
            guard offset >= cursor, offset + size <= bytes.count else {
                throw fail("قسم JSAV ‏\(hexWord(entry[0])) يشير خارج الملف أو يتداخل")
            }
            cursor = offset + size
        }
        entries = parsed
        head = Array(bytes[..<Int(parsed[0][3])])
        sections = parsed.map { Array(bytes[Int($0[3])..<Int($0[3]) + Int($0[4])]) }
        gaps = (0..<count - 1).map { i in
            Array(bytes[Int(parsed[i][3]) + Int(parsed[i][4])..<Int(parsed[i + 1][3])])
        }
        let end = Int(parsed[count - 1][3]) + Int(parsed[count - 1][4])
        tail = Array(bytes[end..<min(end + 4, bytes.count)])
        originalLength = bytes.count
    }

    func sectionIndex(hash: UInt32) -> Int? {
        entries.firstIndex(where: { $0[0] == hash })
    }

    /// إعادة بناء: الرأس والفجوات والذيل كما هي، تحديث offset/size،
    /// حشو أصفار NUL+ حتى حد 16 (2-17 بايت)، وإكمال لطول الأصل إن قصُر.
    func rebuild() -> Data {
        var out = head
        var updated = entries
        for i in sections.indices {
            updated[i][3] = UInt32(out.count)
            updated[i][4] = UInt32(sections[i].count)
            out.append(contentsOf: sections[i])
            if i < gaps.count { out.append(contentsOf: gaps[i]) }
        }
        out.append(contentsOf: tail)
        for i in updated.indices {
            for field in 0..<5 {
                writeU32LE(&out, 16 + 20 * i + 4 * field, updated[i][field])
            }
        }
        let padCount = 2 + (16 - (out.count + 2) % 16) % 16
        out.append(contentsOf: [UInt8](repeating: 0, count: padCount))
        if out.count < originalLength {
            out.append(contentsOf: [UInt8](repeating: 0, count: originalLength - out.count))
        }
        return Data(out)
    }
}

// MARK: - MoneyEditor: الفلوس داخل JSAV

enum MoneyConst {
    static let sectionInventory: UInt32 = 0xd3f59a5e
    static let sectionStats: UInt32 = 0x0635cbd9
    static let sectionLedger: UInt32 = 0x6296c122

    static let moneyItem = Int64(joaatName("currency_cash"))            // 2084597891
    static let banksSlot = Int64(joaatName("slotid_banks"))
    static let boxSlot = Int64(joaatName("slotid_currency_cash_container"))
    static let cashSlot = Int64(joaatName("slotid_currency_cash_20000")) // 4163145158
    static let checkingItem = Int64(joaatName("bank_checking"))
    static let savingsItem = Int64(joaatName("bank_savings"))
    static let propertyStorageItem = Int64(joaatName("property_storage"))
    static let pendingItem: Int64 = 0x72151ac3

    static let cashMax = 20000
    static let savingsTotal = 2_000_000

    /// صناديق checking الخاصة بها بترتيب ملء اللعبة (صندوق، slot، سعة). لا تُضاف صناديق جديدة.
    static let checkingBoxes: [(box: UInt32, slot: UInt32, cap: Int)] = [
        (0x26457c8e, 0x006854cf, 15000),
        (0x33894998, 0x81cc2559, 85000),
        (0x00fc0216, 0x9e5f7b71, 400000),
        (0xdb44180c, 0x33aff5cf, 1500000),
    ]
    /// صناديق Family Savings (مجموعها 2M)؛ الناقص منها يُضاف.
    static let savingsBoxes: [(box: UInt32, slot: UInt32, cap: Int)] = [
        (0xcfefdcf1, joaatName("slotid_currency_cash_5000"), 5000),
        (0xb84a2da6, joaatName("slotid_currency_cash_95000"), 95000),
        (0xa61b8949, joaatName("slotid_currency_cash_400000"), 400000),
        (0x6ab81283, joaatName("slotid_currency_cash_500000"), 500000),
        (0x88e64edf, joaatName("slotid_currency_cash_1000000"), 1000000),
    ]

    static let kMain = "$0xfc8f2620"
    static let kGuid = "$0xb4bfeab1"
    static let kParent = "$0xc5730137"
    static let kItem = "$0xbe8e255c"
    static let kSlot = "$0x12ae4287"
    static let kQty = "$0xe3fead7a"
    static let kFlag = "$0x63b44f39"
    static let kItems = "$0xabb1e011"
    static let kParents = "$0xd558e4da"
    static let sublists = ["$0x6ebbccb1", "$0xc500ddf4", "$0x9098d12e", "$0x1085013f"]
}

struct BoxInfo {
    let boxItem: Int64
    let boxRow: Int
    let moneyRows: [Int]
    let qty: Int64
    let firstQty: Int64
    let cap: Int?        // nil = صندوق غير معروف لهذا الحساب
    let foreign: Bool    // صندوق savings تحت checking: اللعبة لا تصرف منه
    let duplicate: Bool  // صندوق معروف مكرر بعد الأول
}

struct AccountInfo {
    let rootRow: Int
    let boxes: [BoxInfo]
    let total: Int
    let unknownQty: Int  // مال صناديق غير معروفة يبقى كما هو ويُحسب من المجموع
    let capacity: Int
    var spendable: Int { total - boxes.filter { $0.foreign }.reduce(0) { $0 + Int($1.qty) } }
}

/// نموذج مخزون شخصية واحدة: المصفوفات المتوازية + التتبع بالأبناء عبر ParentGuids.
final class InventoryModel {
    let editor: SectionEditor
    let invNode: JSONNode
    private var arrayNodes: [String: JSONNode] = [:]
    var guid: [Int64] = []
    var parent: [Int64] = []
    var item: [Int64] = []
    var slot: [Int64] = []
    var qty: [Int64] = []
    private var qtyNodes: [JSONNode?] = []
    var flag: [Bool] = []
    private var flagNodes: [JSONNode?] = []
    var parents: [Int64] = []
    private var used: Set<Int64> = []

    init(invNode: JSONNode, editor: SectionEditor) throws {
        self.editor = editor
        self.invNode = invNode
        guard let main = invNode.member(MoneyConst.kMain) else {
            throw fail("بنية المخزون غير متوقعة: لا قائمة رئيسية")
        }
        func column(_ owner: JSONNode, _ key: String, required: Bool = true) throws -> [JSONNode] {
            guard let node = owner.member(key), let elements = node.dataElements else {
                if required { throw fail("بنية المخزون غير متوقعة: لا مصفوفة \(key)") }
                return []
            }
            if let arrayNode = node.dataArrayNode { arrayNodes[key] = arrayNode }
            return elements
        }
        func values(_ nodes: [JSONNode], _ key: String) throws -> [Int64] {
            try nodes.map {
                guard let value = $0.int64Value else { throw fail("قيمة غير رقمية في مصفوفة \(key)") }
                return value
            }
        }
        guid = try values(column(main, MoneyConst.kGuid), MoneyConst.kGuid)
        parent = try values(column(main, MoneyConst.kParent), MoneyConst.kParent)
        item = try values(column(main, MoneyConst.kItem), MoneyConst.kItem)
        slot = try values(column(main, MoneyConst.kSlot), MoneyConst.kSlot)
        let qtyElements = try column(main, MoneyConst.kQty)
        qty = try values(qtyElements, MoneyConst.kQty)
        qtyNodes = qtyElements.map { Optional($0) }
        let flagElements = try column(main, MoneyConst.kFlag)
        flag = flagElements.map { $0.boolValue ?? false }
        flagNodes = flagElements.map { Optional($0) }
        _ = try column(invNode, MoneyConst.kItems, required: false)
        parents = try values(column(invNode, MoneyConst.kParents, required: false), MoneyConst.kParents)
        let count = guid.count
        guard parent.count == count, item.count == count, slot.count == count, qty.count == count else {
            throw fail("مصفوفات المخزون المتوازية غير متساوية الطول")
        }
        used = Set(guid).union(parents)
        for key in MoneyConst.sublists {
            if let sub = invNode.member(key), let subGuids = sub.member(MoneyConst.kGuid)?.dataElements {
                for node in subGuids {
                    if let value = node.int64Value { used.insert(value) }
                }
            }
        }
    }

    /// صفوف الأبناء المباشرين لصف: ParentGuidIndices -> ParentGuids -> Guid الأب.
    func children(ofRow row: Int) -> [Int] {
        guard let parentIndex = parents.firstIndex(of: guid[row]) else { return [] }
        return (0..<guid.count).filter { parent[$0] == Int64(parentIndex) && $0 != row }
    }

    func account(isChecking: Bool) -> AccountInfo? {
        let rootItem = isChecking ? MoneyConst.checkingItem : MoneyConst.savingsItem
        let table = isChecking ? MoneyConst.checkingBoxes : MoneyConst.savingsBoxes
        let caps: [Int64: Int] = Dictionary(uniqueKeysWithValues: table.map { (Int64($0.box), $0.cap) })
        let savingsBoxItems = Set(MoneyConst.savingsBoxes.map { Int64($0.box) })
        let rootRow = (0..<guid.count).first { item[$0] == rootItem && slot[$0] == MoneyConst.banksSlot }
            ?? (0..<guid.count).first { item[$0] == rootItem }
        guard let root = rootRow else { return nil }
        var seenKnown: Set<Int64> = []
        var boxes: [BoxInfo] = []
        for row in children(ofRow: root) where slot[row] == MoneyConst.boxSlot {
            let moneyRows = children(ofRow: row).filter { item[$0] == MoneyConst.moneyItem }
            let cap = caps[item[row]]
            let duplicate = cap != nil && seenKnown.contains(item[row])
            if cap != nil { seenKnown.insert(item[row]) }
            boxes.append(BoxInfo(
                boxItem: item[row], boxRow: row, moneyRows: moneyRows,
                qty: moneyRows.reduce(0) { $0 + qty[$1] },
                firstQty: moneyRows.first.map { qty[$0] } ?? 0,
                cap: cap,
                foreign: isChecking && savingsBoxItems.contains(item[row]),
                duplicate: duplicate))
        }
        let total = boxes.reduce(0) { $0 + Int($1.qty) }
        let unknownQty = boxes.filter { $0.cap == nil && !$0.foreign }.reduce(0) { $0 + Int($1.qty) }
        let capacity: Int
        if isChecking {
            var sum = unknownQty
            for entry in table {
                if let box = boxes.first(where: { $0.boxItem == Int64(entry.box) && !$0.duplicate }) {
                    sum += max(entry.cap, Int(box.firstQty))
                }
            }
            capacity = sum
        } else {
            capacity = MoneyConst.savingsTotal + unknownQty
        }
        return AccountInfo(rootRow: root, boxes: boxes, total: total,
                           unknownQty: unknownQty, capacity: capacity)
    }

    /// صفوف مال يجب ألا تُحسب كاشاً: تحت صناديق الحسابات، الحساب المعلّق، صناديق العقارات.
    func nonCashMoneyRows(bank: AccountInfo?, savings: AccountInfo?) -> Set<Int> {
        var rows = Set<Int>()
        for account in [bank, savings] {
            for box in account?.boxes ?? [] { rows.formUnion(box.moneyRows) }
        }
        if let pending = (0..<guid.count).first(where: {
            item[$0] == MoneyConst.pendingItem && slot[$0] == MoneyConst.banksSlot
        }) {
            rows.formUnion(children(ofRow: pending).filter { item[$0] == MoneyConst.moneyItem })
        }
        if let storage = (0..<guid.count).first(where: { item[$0] == MoneyConst.propertyStorageItem }) {
            for boxRow in children(ofRow: storage) where slot[boxRow] == MoneyConst.boxSlot {
                rows.formUnion(children(ofRow: boxRow).filter { item[$0] == MoneyConst.moneyItem })
            }
        }
        return rows
    }

    func cashRows(excluding excluded: Set<Int>) -> [Int] {
        (0..<guid.count).filter {
            item[$0] == MoneyConst.moneyItem && slot[$0] == MoneyConst.cashSlot && !excluded.contains($0)
        }
    }

    func setQty(row: Int, newValue: Int64) throws {
        guard row < qtyNodes.count, let node = qtyNodes[row] else {
            throw fail("لا توكن كمية للصف \(row)")
        }
        try editor.setNumber(node, old: qty[row], new: newValue)
        qty[row] = newValue
    }

    func setFlag(row: Int, newValue: Bool) throws {
        guard row < flagNodes.count, let node = flagNodes[row] else {
            throw fail("لا توكن علم للصف \(row)")
        }
        try editor.setBool(node, old: flag[row], new: newValue)
        flag[row] = newValue
    }

    /// Guid الأب لصف (عبر ParentGuidIndices -> ParentGuids)، أو nil.
    func parentGuid(ofRow row: Int) -> Int64? {
        let index = Int(parent[row])
        guard parents.indices.contains(index) else { return nil }
        return parents[index]
    }

    /// فهرس Guid في ParentGuids، يُلحق عند الحاجة.
    func parentIndex(ofGuid guidValue: Int64) throws -> Int {
        if let index = parents.firstIndex(of: guidValue) { return index }
        guard let node = arrayNodes[MoneyConst.kParents] else {
            throw fail("بنية المخزون غير متوقعة: لا ParentGuids للإلحاق")
        }
        try editor.appendValue(arrayNode: node, value: String(guidValue))
        parents.append(guidValue)
        used.insert(guidValue)
        return parents.count - 1
    }

    private func freshGuid() throws -> Int64 {
        let highest = guid.max() ?? used.max() ?? 0
        guard highest < Int64.max - 1 else { throw fail("نفدت قيم Guid") }
        var candidate = highest + 1
        while used.contains(candidate) { candidate += 1 }
        guard candidate < Int64.max else { throw fail("نفدت قيم Guid") }
        used.insert(candidate)
        return candidate
    }

    /// صف جديد في القائمة الرئيسية مسجل في Items بقيمة (row << 4) | 1.
    @discardableResult
    func addRow(parentIndex: Int, item itemValue: Int64, slot slotValue: Int64, qty qtyValue: Int64) throws -> Int64 {
        let newGuid = try freshGuid()
        let row = guid.count
        let appends: [(String, String)] = [
            (MoneyConst.kGuid, String(newGuid)),
            (MoneyConst.kParent, String(parentIndex)),
            (MoneyConst.kItem, String(itemValue)),
            (MoneyConst.kSlot, String(slotValue)),
            (MoneyConst.kQty, String(qtyValue)),
            (MoneyConst.kFlag, "false"),
            (MoneyConst.kItems, String((row << 4) | 1)),
        ]
        for (key, value) in appends {
            guard let node = arrayNodes[key] else {
                throw fail("بنية المخزون غير متوقعة: لا مصفوفة \(key) للإلحاق")
            }
            try editor.appendValue(arrayNode: node, value: value)
        }
        guid.append(newGuid)
        parent.append(Int64(parentIndex))
        item.append(itemValue)
        slot.append(slotValue)
        qty.append(qtyValue)
        qtyNodes.append(nil)
        flag.append(false)
        flagNodes.append(nil)
        return newGuid
    }
    /// إضافة قطعة ملابس: صف في قائمة wardrobe (list 4) تحت حاوية wardrobe،
    /// أعمدة منسوخة البنية من صف موجود، وتسجيل Items=(row<<4)|4.
    func addWardrobeItem(item itemValue: Int64, slot slotValue: Int64) throws -> Bool {
        guard let sub = invNode.member("$0x9098d12e") else {
            throw fail("لا قائمة ملابس في التخزينة")
        }
        let existing = sub.member(MoneyConst.kItem)?.dataElements ?? []
        if existing.contains(where: { $0.int64Value == itemValue }) { return false }
        let wardrobeItem = Int64(joaatName("wardrobe"))
        let wardrobeSlot = Int64(joaatName("slotid_wardrobe"))
        guard let container = (0..<guid.count).first(where: {
            item[$0] == wardrobeItem && slot[$0] == wardrobeSlot
        }) else { throw fail("لا حاوية ملابس في التخزينة") }
        let parentIdx = try parentIndex(ofGuid: guid[container])
        let newGuid = try freshGuid()
        let row = existing.count
        for (key, column) in sub.members {
            guard let arrayNode = column.dataArrayNode,
                  let elements = column.dataElements, !elements.isEmpty else { continue }
            let value: String
            switch key {
            case MoneyConst.kGuid: value = String(newGuid)
            case MoneyConst.kParent: value = String(parentIdx)
            case MoneyConst.kItem: value = String(itemValue)
            case MoneyConst.kSlot: value = String(slotValue)
            case MoneyConst.kQty: value = "1"
            case MoneyConst.kFlag: value = "false"
            default:
                // أعمدة إضافية (حالة ارتداء/اهتراء): صفر رقمي أو نسخ أول قيمة نصية/منطقية بأمان
                if elements[0].int64Value != nil { value = "0" }
                else if elements[0].boolValue != nil { value = "false" }
                else { value = editor.rawText(elements[0]) }
            }
            try editor.appendValue(arrayNode: arrayNode, value: value)
        }
        guard let itemsNode = arrayNodes[MoneyConst.kItems] else {
            throw fail("لا مصفوفة Items للتسجيل")
        }
        try editor.appendValue(arrayNode: itemsNode, value: String((row << 4) | 4))
        return true
    }
}

enum MoneyEditor {
    private struct Loaded {
        var file: JSAVFile
        let inventorySection: Int
        let editor: SectionEditor
        let models: [InventoryModel] // 0 Lucia، 1 Jason (قد تكون واحدة فقط)
    }

    private struct Snapshot {
        var cash = 0
        var cashRows: [Int] = []
        var bank: AccountInfo?
        var savings: AccountInfo?
    }

    private static func load(_ jsav: Data) throws -> Loaded {
        let file = try JSAVFile(jsav)
        guard let section = file.sectionIndex(hash: MoneyConst.sectionInventory) else {
            throw fail("لا قسم Inventory في التخزينة")
        }
        var parser = JSONSpanParser(bytes: file.sections[section])
        let root = try parser.parse()
        guard let inventories = root.member("$0x7a47cb05")?
                .member("$0xd3f59a5e")?.member("$0x789bdd41")?.dataElements,
              !inventories.isEmpty else {
            throw fail("بنية قسم Inventory غير متوقعة")
        }
        let editor = SectionEditor(file.sections[section])
        let models = try inventories.prefix(2).map { try InventoryModel(invNode: $0, editor: editor) }
        return Loaded(file: file, inventorySection: section, editor: editor, models: models)
    }

    private static func snapshot(_ model: InventoryModel) -> Snapshot {
        let bank = model.account(isChecking: true)
        let savings = model.account(isChecking: false)
        let rows = model.cashRows(excluding: model.nonCashMoneyRows(bank: bank, savings: savings))
        return Snapshot(cash: rows.reduce(0) { $0 + Int(model.qty[$1]) },
                        cashRows: rows, bank: bank, savings: savings)
    }

    static func scan(jsav: Data) throws -> MoneyState {
        let loaded = try load(jsav)
        let snaps = loaded.models.map(snapshot)
        func value(_ index: Int, _ pick: (Snapshot) -> Int) -> Int {
            index < snaps.count ? pick(snaps[index]) : 0
        }
        // سعة واحدة للحقلين: أصغر سعة بين المخزونين الحاضرين، حتى يصلح نفس الهدف للشخصيتين
        let bankCapacity = snaps.compactMap { $0.bank?.capacity }.min() ?? 0
        let savingsCapacity = snaps.compactMap { $0.savings?.capacity }.min() ?? 0
        return MoneyState(
            luciaCash: value(0) { $0.cash },
            jasonCash: value(1) { $0.cash },
            luciaBank: value(0) { $0.bank?.total ?? 0 },
            jasonBank: value(1) { $0.bank?.total ?? 0 },
            luciaSavings: value(0) { $0.savings?.total ?? 0 },
            jasonSavings: value(1) { $0.savings?.total ?? 0 },
            bankCapacity: bankCapacity,
            savingsCapacity: savingsCapacity,
            luciaCashAvailable: snaps.count > 0 && !snaps[0].cashRows.isEmpty,
            jasonCashAvailable: snaps.count > 1 && !snaps[1].cashRows.isEmpty,
            luciaBankAvailable: snaps.count > 0 && snaps[0].bank != nil,
            jasonBankAvailable: snaps.count > 1 && snaps[1].bank != nil,
            luciaSavingsAvailable: snaps.count > 0 && snaps[0].savings != nil,
            jasonSavingsAvailable: snaps.count > 1 && snaps[1].savings != nil)
    }

    static func apply(jsav: Data, target: MoneyState) throws -> Data {
        var loaded = try load(jsav)
        let snaps = loaded.models.map(snapshot)
        let targets: [(cash: Int, bank: Int, savings: Int)] = [
            (target.luciaCash, target.luciaBank, target.luciaSavings),
            (target.jasonCash, target.jasonBank, target.jasonSavings),
        ]
        for t in targets where t.cash < 0 || t.bank < 0 || t.savings < 0 {
            throw fail("المبالغ المستهدفة لا يمكن أن تكون سالبة")
        }
        if loaded.models.count < 2 {
            let jason = targets[1]
            guard jason.cash == 0, jason.bank == 0, jason.savings == 0 else {
                throw fail("لا مخزون ثانٍ (Jason) في هذه التخزينة")
            }
        }

        for index in loaded.models.indices {
            let model = loaded.models[index]
            let snap = snaps[index]
            let t = targets[index]
            try setCash(model: model, rows: snap.cashRows, old: snap.cash, target: t.cash,
                        who: index == 0 ? "Lucia" : "Jason")
            try setAccount(model: model, account: snap.bank, isChecking: true, target: t.bank,
                           who: index == 0 ? "Lucia" : "Jason")
            try setAccount(model: model, account: snap.savings, isChecking: false, target: t.savings,
                           who: index == 0 ? "Lucia" : "Jason")
        }
        if loaded.editor.isDirty {
            loaded.file.sections[loaded.inventorySection] = try loaded.editor.finalize()
        }

        try updateStatMirrors(file: &loaded.file, snaps: snaps, targets: targets)
        try updateLedgers(file: &loaded.file, snaps: snaps, targets: targets)

        let out = loaded.file.rebuild()
        // تحقق أخير: إعادة قراءة الناتج يجب أن تعطي المستهدف تماماً
        let check = try scan(jsav: out)
        guard check.luciaCash == target.luciaCash, check.jasonCash == target.jasonCash,
              check.luciaBank == target.luciaBank, check.jasonBank == target.jasonBank,
              check.luciaSavings == target.luciaSavings, check.jasonSavings == target.jasonSavings else {
            throw fail("التحقق بعد تعديل الفلوس فشل")
        }
        return out
    }

    private static func setCash(model: InventoryModel, rows: [Int], old: Int, target: Int, who: String) throws {
        guard let first = rows.first else {
            if target != 0 {
                throw fail("لا يوجد صف كاش لـ\(who) في التخزينة، ولا يمكن اختلاقه")
            }
            return
        }
        if target > MoneyConst.cashMax, target != old {
            throw fail("كاش \(who) لا يتجاوز \(MoneyConst.cashMax)")
        }
        try model.setQty(row: first, newValue: Int64(target))
        for row in rows.dropFirst() where model.qty[row] != 0 {
            try model.setQty(row: row, newValue: 0)
        }
    }

    private static func setAccount(model: InventoryModel, account: AccountInfo?,
                                   isChecking: Bool, target: Int, who: String) throws {
        let name = isChecking ? "بنك" : "مدخرات"
        guard let account else {
            if target != 0 { throw fail("لا حساب \(name) لـ\(who) في التخزينة") }
            return
        }
        // مجموع لم يتغير: لا لمس للحساب (مال عالق في صناديق أجنبية لا يجب أن يفشل تعديلاً آخر)
        if target == account.total { return }
        guard target <= account.capacity else {
            throw fail("\(name) \(who) لا يتجاوز سعة صناديقه \(account.capacity)")
        }
        var left = target - account.unknownQty
        guard left >= 0 else {
            throw fail("\(name) \(who) أقل من مال صناديق غير معروفة لا يمكن لمسه \(account.unknownQty)")
        }
        // تصفير الصفوف الأجنبية والزائدة والمكررة: أول صف لكل صندوق فقط يُصرف منه
        for box in account.boxes where box.foreign || box.duplicate {
            for row in box.moneyRows where model.qty[row] != 0 {
                try model.setQty(row: row, newValue: 0)
            }
        }
        for box in account.boxes where box.cap != nil && !box.duplicate {
            for row in box.moneyRows.dropFirst() where model.qty[row] != 0 {
                try model.setQty(row: row, newValue: 0)
            }
        }
        let table = isChecking ? MoneyConst.checkingBoxes : MoneyConst.savingsBoxes
        for entry in table {
            let current = account.boxes.first { $0.boxItem == Int64(entry.box) && !$0.duplicate }
            if isChecking, current == nil { continue } // صناديق checking الموجودة فقط، لا إضافة
            let cap = isChecking ? max(entry.cap, Int(current?.firstQty ?? 0)) : entry.cap
            let amount = min(cap, left)
            left -= amount
            if let box = current, let moneyRow = box.moneyRows.first {
                try model.setQty(row: moneyRow, newValue: Int64(amount))
            } else if amount > 0 {
                let boxGuid: Int64
                if let box = current {
                    boxGuid = model.guid[box.boxRow]
                } else {
                    // صندوق savings ناقص يُضاف تحت الحساب
                    let rootIndex = try model.parentIndex(ofGuid: model.guid[account.rootRow])
                    boxGuid = try model.addRow(parentIndex: rootIndex, item: Int64(entry.box),
                                               slot: MoneyConst.boxSlot, qty: 1)
                }
                let boxIndex = try model.parentIndex(ofGuid: boxGuid)
                try model.addRow(parentIndex: boxIndex, item: MoneyConst.moneyItem,
                                 slot: Int64(entry.slot), qty: Int64(amount))
            }
        }
        guard left == 0 else { throw fail("لم يتسع \(name) \(who) للمبلغ المستهدف") }
    }

    // MARK: مرايا Stats

    /// فهرس قاعدة كل إحصائية مال من جدول الأسماء، أو الفهرس المعتاد إن لم يصل الجدول إليه.
    private static func moneyBases(names: [Int64]) -> [String: Int?] {
        let usual: [(String, String, Int)] = [
            ("cash", "moneyownednowpocket", 265),
            ("checking", "moneyownednowbank", 262),
            ("combined", "moneyownednow", 274),
            ("savings", "moneyownednowsavings", 275),
        ]
        var firstIndex: [UInt32: Int] = [:]
        for (index, name) in names.enumerated() {
            let hash = UInt32(truncatingIfNeeded: name)
            if firstIndex[hash] == nil { firstIndex[hash] = index }
        }
        var result: [String: Int?] = [:]
        for (key, statName, fallback) in usual {
            if let found = firstIndex[joaatName(statName)] {
                result[key] = found
            } else if fallback >= names.count {
                result[key] = fallback
            } else {
                result[key] = nil // الجدول يسمي إحصائية أخرى هناك: لا مرآة
            }
        }
        return result
    }

    private static func updateStatMirrors(file: inout JSAVFile, snaps: [Snapshot],
                                          targets: [(cash: Int, bank: Int, savings: Int)]) throws {
        guard let section = file.sectionIndex(hash: MoneyConst.sectionStats) else { return }
        var parser = JSONSpanParser(bytes: file.sections[section])
        let root = try parser.parse()
        guard let statsRoot = root.member("$0x7a47cb05")?.member("$0x0635cbd9"),
              let group = statsRoot.member("$0x97232209"),
              let baseNodes = group.member("$0x92f37a48")?.dataElements,
              let ownerNodes = group.member("$0x46be9d78")?.dataElements,
              let valueNodes = group.member("$0x450ce2f0")?.dataElements,
              baseNodes.count == ownerNodes.count, baseNodes.count == valueNodes.count else {
            throw fail("بنية قسم Stats غير متوقعة")
        }
        let nameNodes = statsRoot.member("$0x50983a95")?.dataElements ?? []
        let names: [Int64] = nameNodes.allSatisfy { $0.int64Value != nil }
            ? nameNodes.compactMap { $0.int64Value } : []
        let bases = moneyBases(names: names)
        let editor = SectionEditor(file.sections[section])

        // لا تُحدَّث مرآة إلا إن قيمتها الحالية تساوي القديم المتوقع، وتتحرك بالفرق
        func move(base: Int?, owner: Int, expected: [Int], delta: Int) throws {
            guard let base, delta != 0 else { return }
            for row in valueNodes.indices {
                guard baseNodes[row].int64Value == Int64(base),
                      ownerNodes[row].int64Value == Int64(owner),
                      let current = valueNodes[row].int64Value,
                      expected.contains(Int(current)) else { continue }
                try editor.setNumber(valueNodes[row], old: current, new: current + Int64(delta))
            }
        }

        for index in snaps.indices {
            let snap = snaps[index]
            let t = targets[index]
            let owner = index + 1 // 1 Lucia، 2 Jason
            let oldCash = snap.cash
            let oldBank = snap.bank?.total ?? 0
            let oldSpendable = snap.bank?.spendable ?? 0
            let oldSavings = snap.savings?.total ?? 0
            try move(base: bases["cash"] ?? nil, owner: owner,
                     expected: [oldCash], delta: t.cash - oldCash)
            try move(base: bases["checking"] ?? nil, owner: owner,
                     expected: Array(Set([oldSpendable, oldBank])), delta: t.bank - oldBank)
            try move(base: bases["savings"] ?? nil, owner: owner,
                     expected: [oldSavings], delta: t.savings - oldSavings)
            // both (274) يتحرك مع الكاش والبنك معاً
            try move(base: bases["combined"] ?? nil, owner: owner,
                     expected: Array(Set([oldCash + oldSpendable, oldCash + oldBank])),
                     delta: (t.cash - oldCash) + (t.bank - oldBank))
        }
        if editor.isDirty {
            file.sections[section] = try editor.finalize()
        }
    }

    // MARK: مرايا Ledger

    private static func updateLedgers(file: inout JSAVFile, snaps: [Snapshot],
                                      targets: [(cash: Int, bank: Int, savings: Int)]) throws {
        guard let section = file.sectionIndex(hash: MoneyConst.sectionLedger) else { return }
        var parser = JSONSpanParser(bytes: file.sections[section])
        let root = try parser.parse()
        guard let book = root.member("$0x24d043f2")?.member("$0x6296c122")?.member("$0x45a134ec") else {
            return // لا دفتر بهذه البنية: لا مرآة تُحدَّث
        }
        let editor = SectionEditor(file.sections[section])

        // آخر قيد (أكبر entry id) لمالك 0xc0000002/3: delta يتحرك بالفرق وbalance يصبح الجديد
        func update(listKey: String, newBalance: Int) throws {
            guard let entries = book.member(listKey)?.dataElements else { return }
            struct Entry { let id: Int64; let owner: Int64; let deltaNode: JSONNode; let balanceNode: JSONNode }
            let parsed: [Entry] = entries.compactMap { entry in
                guard let id = entry.member("$0x9d8e7980")?.int64Value,
                      let owner = entry.member("$0x6d0bd92f")?.int64Value,
                      let deltaNode = entry.member("$0xa662d8be"), deltaNode.int64Value != nil,
                      let balanceNode = entry.member("$0x818f6f6d"), balanceNode.int64Value != nil
                else { return nil }
                return Entry(id: id, owner: owner, deltaNode: deltaNode, balanceNode: balanceNode)
            }
            let owned = parsed.filter { $0.owner == 0xc0000002 || $0.owner == 0xc0000003 }
            guard let last = (owned.isEmpty ? parsed : owned).max(by: { $0.id < $1.id }),
                  let oldDelta = last.deltaNode.int64Value,
                  let oldBalance = last.balanceNode.int64Value else { return }
            try editor.setNumber(last.deltaNode, old: oldDelta,
                                 new: oldDelta + Int64(newBalance) - oldBalance)
            try editor.setNumber(last.balanceNode, old: oldBalance, new: Int64(newBalance))
        }

        // حساب checking مشترك: دفتر واحد برصيد جارٍ واحد
        let bankChanges = snaps.indices.filter { targets[$0].bank != (snaps[$0].bank?.total ?? 0) }
        if let first = bankChanges.first {
            if bankChanges.count > 1, targets[bankChanges[0]].bank != targets[bankChanges[1]].bank {
                throw fail("حساب البنك مشترك بين الشخصيتين: لا يمكن أن يختلف رصيداهما")
            }
            try update(listKey: "$0x1e1e8a08", newBalance: targets[first].bank)
        }
        let savingsChanges = snaps.indices.filter { targets[$0].savings != (snaps[$0].savings?.total ?? 0) }
        if let first = savingsChanges.first {
            if savingsChanges.count > 1, targets[savingsChanges[0]].savings != targets[savingsChanges[1]].savings {
                throw fail("حساب المدخرات مشترك بين الشخصيتين: لا يمكن أن يختلف رصيداهما")
            }
            try update(listKey: "$0xf4a14422", newBalance: targets[first].savings)
        }
        if editor.isDirty {
            file.sections[section] = try editor.finalize()
        }
    }
}

// MARK: - اختبار ذاتي بمفاتيح مختلقة وJSAV اصطناعي

extension SaveEngine {
    static func selfTest() -> [String] {
        var lines: [String] = []
        func check(_ name: String, _ body: () throws -> Void) {
            do {
                try body()
                lines.append("✓ \(name)")
            } catch {
                lines.append("✗ \(name): \(error.localizedDescription)")
            }
        }
        func expect(_ condition: Bool, _ what: String) throws {
            if !condition { throw fail(what) }
        }

        let fakeKeys = SaveKeys(
            key: Data((0..<32).map { UInt8($0) }),
            counter: Data((0x40..<0x50).map { UInt8($0) }),
            inner: (0..<8).map { 0x01010101 &* UInt32($0 + 1) },
            outer: (0..<8).map { 0x10203040 &+ UInt32($0) })
        let jsav = syntheticJSAV()
        let template = syntheticTemplate()

        check("SHA-256 resume وLZ4 وjoaat") {
            try expect(joaatName("currency_cash") == 2084597891, "joaat currency_cash")
            try expect(joaatName("slotid_currency_cash_20000") == 4163145158, "joaat cash slot")
            let iv: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                                0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
            let block = (0..<64).map { UInt8($0) }
            let tail = Array("tail-after-first-block".utf8)
            let state = sha256Compress(state: iv, blocks: block)
            let resumed = sha256Resume(state: state, message: tail)
            let direct = [UInt8](SHA256.hash(data: Data(block + tail)))
            try expect(resumed == direct, "sha256Resume لا يطابق SHA256 الكامل")
            var pattern: [UInt8] = []
            for i in 0..<5000 { pattern.append(UInt8((i / 7) % 251)) }
            let packed = lz4Compress(pattern)
            let roundTripped = try lz4Decompress(packed, limit: pattern.count)
            try expect(roundTripped == pattern, "LZ4 roundtrip")
            try expect(packed.count < pattern.count, "LZ4 لم يضغط نمطاً متكرراً")
        }

        check("ASAV roundtrip بمفاتيح مختلقة") {
            let asav = try encodeASAV(jsav: jsav, template: template, keys: fakeKeys)
            let raw = [UInt8](asav)
            try expect(readU32LE(raw, 0x004) == 2, "نسخة ASAV ليست 2")
            try expect(Int(readU32LE(raw, 0x168)) == raw.count, "حقل النهاية لا يساوي حجم الملف")
            try expect(try decodeASAV(asav, keys: fakeKeys) == jsav, "الفك لا يعيد نفس JSAV")
        }

        check("رأس Xbox ‏296 بايت") {
            let asav = try encodeASAV(jsav: jsav, template: template, keys: fakeKeys)
            let blob = [UInt8](try buildHeader(asav: asav))
            try expect(blob.count == 296, "حجم الرأس \(blob.count)")
            try expect(readU32LE(blob, 0x00) == 6, "نسخة الرأس")
            try expect(Int(readU32LE(blob, 0x04)) == asav.count, "حجم البيانات في الرأس")
            try expect(readU32LE(blob, 0x08) == joaatSigned([UInt8](asav), seed: 0), "joaat البيانات")
            var chain: UInt32 = 0
            for (lo, hi) in [(0x10, 0x18), (0x24, 0x124), (0x18, 0x1C), (0x1C, 0x20), (0x20, 0x24), (0x08, 0x0C)] {
                chain = joaatSigned(blob[lo..<hi], seed: chain)
            }
            try expect(readU32LE(blob, 0x0C) == chain, "سلسلة joaat الرأس")
            try expect(Array(blob[0x24..<0x2C]) == Array("T\0e\0s\0t\0".utf8), "عنوان الرأس")
        }

        check("تعديل فلوس اصطناعي ومراياه") {
            let before = try MoneyEditor.scan(jsav: jsav)
            try expect(before.luciaCash == 5000 && before.jasonCash == 7000, "كاش أولي \(before.luciaCash)/\(before.jasonCash)")
            try expect(before.luciaBank == 10000 && before.jasonBank == 0, "بنك أولي")
            try expect(before.luciaSavings == 3000 && before.jasonSavings == 0, "مدخرات أولية")
            try expect(before.bankCapacity == 85000, "سعة البنك \(before.bankCapacity)")
            try expect(before.savingsCapacity == 2_000_000, "سعة المدخرات \(before.savingsCapacity)")
            var target = before
            target.luciaCash = 12345
            target.luciaBank = 20000
            target.luciaSavings = 6000 // يتجاوز صندوق 5000: يُضاف صندوق 95000
            let edited = try MoneyEditor.apply(jsav: jsav, target: target)
            let after = try MoneyEditor.scan(jsav: edited)
            try expect(after.luciaCash == 12345 && after.jasonCash == 7000, "كاش بعد التعديل")
            try expect(after.luciaBank == 20000 && after.luciaSavings == 6000, "بنك/مدخرات بعد التعديل")
            let text = String(decoding: edited, as: UTF8.self)
            try expect(text.contains("[20000,12345,32345,6000,7000,7000]"),
                       "مرايا Stats لم تتحرك كما يجب")
            try expect(text.contains("\"$0xa662d8be\":20000,\"$0x818f6f6d\":20000"),
                       "مرآة Ledger البنك")
            try expect(text.contains("\"$0xa662d8be\":6000,\"$0x818f6f6d\":6000"),
                       "مرآة Ledger المدخرات")
        }

        check("حدود الفلوس تُرفض بوضوح") {
            let before = try MoneyEditor.scan(jsav: jsav)
            var tooMuchCash = before
            tooMuchCash.luciaCash = 20001
            try expect((try? MoneyEditor.apply(jsav: jsav, target: tooMuchCash)) == nil,
                       "كاش فوق 20000 قُبل")
            var noAccount = before
            noAccount.jasonBank = 100
            try expect((try? MoneyEditor.apply(jsav: jsav, target: noAccount)) == nil,
                       "بنك Jason بلا حساب قُبل")
        }

        return lines
    }

    // MARK: بناء الاصطناعي

    private static func syntheticJSAV() -> Data {
        func col(_ kind: String, _ values: [Int64]) -> String {
            "{\"$content\":\"\(kind)\",\"$data\":[\(values.map { String($0) }.joined(separator: ","))]}"
        }
        // صف: (Guid, ParentGuidIndex, ItemId, SlotId, Qty)
        func inventory(rows: [(Int64, Int64, Int64, Int64, Int64)], parents: [Int64]) -> String {
            let main = "{\"\(MoneyConst.kGuid)\":\(col("int64_array", rows.map { $0.0 })),"
                + "\"\(MoneyConst.kParent)\":\(col("int_array", rows.map { $0.1 })),"
                + "\"\(MoneyConst.kItem)\":\(col("int_array", rows.map { $0.2 })),"
                + "\"\(MoneyConst.kSlot)\":\(col("int_array", rows.map { $0.3 })),"
                + "\"\(MoneyConst.kQty)\":\(col("int64_array", rows.map { $0.4 })),"
                + "\"\(MoneyConst.kFlag)\":[\(rows.map { _ in "false" }.joined(separator: ","))]}"
            let items = col("int_array", rows.indices.map { Int64(($0 << 4) | 1) })
            return "{\"\(MoneyConst.kMain)\":\(main),\"\(MoneyConst.kItems)\":\(items),"
                + "\"\(MoneyConst.kParents)\":\(col("int64_array", parents))}"
        }
        let player = Int64(joaatName("sp_player"))
        let noSlot = Int64(joaatName("slotid_none"))
        let checkingBox = MoneyConst.checkingBoxes[1] // صندوق 85000
        let savingsBox = MoneyConst.savingsBoxes[0]   // صندوق 5000
        let lucia = inventory(rows: [
            (100, 0, player, noSlot, 1),
            (101, 0, MoneyConst.checkingItem, MoneyConst.banksSlot, 1),
            (102, 1, Int64(checkingBox.box), MoneyConst.boxSlot, 1),
            (200, 2, MoneyConst.moneyItem, Int64(checkingBox.slot), 10000),
            (103, 0, MoneyConst.savingsItem, MoneyConst.banksSlot, 1),
            (104, 3, Int64(savingsBox.box), MoneyConst.boxSlot, 1),
            (300, 4, MoneyConst.moneyItem, Int64(savingsBox.slot), 3000),
            (201, 0, MoneyConst.moneyItem, MoneyConst.cashSlot, 5000),
        ], parents: [100, 101, 102, 103, 104])
        let jason = inventory(rows: [
            (100, 0, player, noSlot, 1),
            (201, 0, MoneyConst.moneyItem, MoneyConst.cashSlot, 7000),
        ], parents: [100])
        let inventorySection = "{\"$0x7a47cb05\":{\"$0xd3f59a5e\":{\"$0x789bdd41\":[\(lucia),\(jason)]}}}"

        // (base, owner, value): checking 262، cash 265، both 274، savings 275
        let stats: [(Int64, Int64, Int64)] = [
            (262, 1, 10000), (265, 1, 5000), (274, 1, 15000),
            (275, 1, 3000), (265, 2, 7000), (274, 2, 7000),
        ]
        let group = "{\"$0x92f37a48\":\(col("int_array", stats.map { $0.0 })),"
            + "\"$0x4d20ff5b\":\(col("int_array", stats.map { _ in 0 })),"
            + "\"$0x46be9d78\":\(col("int_array", stats.map { $0.1 })),"
            + "\"$0x450ce2f0\":\(col("int64_array", stats.map { $0.2 }))}"
        let statsSection = "{\"$0x7a47cb05\":{\"$0x0635cbd9\":{\"$0x97232209\":\(group)}}}"

        func ledgerEntry(delta: Int64, balance: Int64) -> String {
            "{\"$0x9d8e7980\":1,\"$0x6d0bd92f\":3221225474,"
                + "\"$0xa662d8be\":\(delta),\"$0x818f6f6d\":\(balance)}"
        }
        let ledgerSection = "{\"$0x24d043f2\":{\"$0x6296c122\":{\"$0x45a134ec\":{"
            + "\"$0x1e1e8a08\":[\(ledgerEntry(delta: 10000, balance: 10000))],"
            + "\"$0xf4a14422\":[\(ledgerEntry(delta: 3000, balance: 3000))]}}}}"

        let sections: [(UInt32, String)] = [
            (MoneyConst.sectionInventory, inventorySection),
            (MoneyConst.sectionStats, statsSection),
            (MoneyConst.sectionLedger, ledgerSection),
        ]
        var head = [UInt8](repeating: 0, count: 16 + 20 * sections.count)
        head.replaceSubrange(0..<4, with: Array("JSAV".utf8))
        writeU32LE(&head, 4, 3)
        writeU32LE(&head, 8, UInt32(sections.count))
        writeU32LE(&head, 12, 0)
        var out = head
        for (index, section) in sections.enumerated() {
            let text = Array(section.1.utf8)
            writeU32LE(&out, 16 + 20 * index, section.0)
            writeU32LE(&out, 16 + 20 * index + 4, 1)
            writeU32LE(&out, 16 + 20 * index + 8, 0)
            writeU32LE(&out, 16 + 20 * index + 12, UInt32(out.count))
            writeU32LE(&out, 16 + 20 * index + 16, UInt32(text.count))
            out.append(contentsOf: text)
        }
        while out.count % 16 != 0 { out.append(0) }
        return Data(out)
    }

    private static func syntheticTemplate() -> Data {
        var header = [UInt8](repeating: 0, count: headerSize)
        header.replaceSubrange(0..<4, with: Array("ASAV".utf8))
        writeU32LE(&header, 0x004, 2)      // version Xbox
        writeU32LE(&header, 0x008, 1)      // kind: story
        writeU32LE(&header, 0x00C, 3)      // mode
        writeU32LE(&header, 0x010, 0x180)  // flags: encrypted | integrity
        writeU32LE(&header, 0x014, UInt32(headerSize))
        let time: UInt64 = 1_700_000_000
        for i in 0..<8 { header[0x020 + i] = UInt8((time >> UInt64(i * 8)) & 0xff) }
        header.replaceSubrange(0x028..<0x030, with: Array("T\0e\0s\0t\0".utf8))
        header.replaceSubrange(0x128..<0x130, with: Array("SARC0000".utf8))
        writeU32LE(&header, 0x154, 123)    // list_param
        writeU32LE(&header, 0x158, Float(12.5).bitPattern)
        return Data(header)
    }
}
