//
//  ZipInflate.swift
//  读 xlsx 用的：最小 ZIP 解析 + 最小 inflate（RFC 1951）
//
//  工程里原来只有「打 zip」的代码（WaiwangSimpleZip，store 模式），
//  读 Excel 存出来的 xlsx 必须能解 deflate，而 iOS 没有现成的解压 API，
//  这里自己实现，保持零第三方依赖。
//

import Foundation

enum ZipError: Error {
    case notZip
    case truncated
    case badBlock
    case badStored
    case badHuffman
    case badCodeLength
    case badCode
    case badDistance
    case unsupportedMethod(Int)
}

// MARK: - 位读取

private final class BitReader {
    private let bytes: [UInt8]
    private var pos = 0
    private var bitBuf: UInt32 = 0
    private var bitCnt = 0

    init(_ data: [UInt8]) { bytes = data }

    /// 取 need 位（need <= 16）
    func bits(_ need: Int) throws -> Int {
        while bitCnt < need {
            guard pos < bytes.count else { throw ZipError.truncated }
            bitBuf |= UInt32(bytes[pos]) << UInt32(bitCnt)
            pos += 1
            bitCnt += 8
        }
        let mask: UInt32 = (1 << UInt32(need)) - 1
        let val = Int(bitBuf & mask)
        bitBuf >>= UInt32(need)
        bitCnt -= need
        return val
    }

    /// 丢弃剩余不足一字节的位（stored 块前要对齐）
    func align() {
        bitBuf = 0
        bitCnt = 0
    }
}

// MARK: - Huffman 解码表

private struct Huffman {
    private var count: [Int]      // 各码长的码数量
    private var symbol: [Int]

    init(lengths: [Int]) throws {
        var count = [Int](repeating: 0, count: 16)
        for l in lengths {
            guard l >= 0 && l < 16 else { throw ZipError.badHuffman }
            count[l] += 1
        }
        count[0] = 0

        // 检查码表是否过度订阅
        var left = 1
        for len in 1...15 {
            left <<= 1
            left -= count[len]
            if left < 0 { throw ZipError.badHuffman }
        }

        var offs = [Int](repeating: 0, count: 16)
        for len in 1..<15 {
            offs[len + 1] = offs[len] + count[len]
        }

        var symbol = [Int](repeating: 0, count: lengths.count)
        for (sym, len) in lengths.enumerated() where len != 0 {
            symbol[offs[len]] = sym
            offs[len] += 1
        }

        self.count = count
        self.symbol = symbol
    }

    func decode(_ br: BitReader) throws -> Int {
        var code = 0
        var first = 0
        var index = 0
        for len in 1...15 {
            code |= try br.bits(1)
            let c = count[len]
            if code - c < first {
                let at = index + (code - first)
                guard at >= 0 && at < symbol.count else { throw ZipError.badHuffman }
                return symbol[at]
            }
            index += c
            first += c
            first <<= 1
            code <<= 1
        }
        throw ZipError.badHuffman
    }
}

// MARK: - inflate

enum Inflate {

    static let lenBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
                          35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    static let lenExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
                           3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    static let distBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
                           257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
                           8193, 12289, 16385, 24577]
    static let distExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
                            7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    static let clOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    /// 解一段 raw deflate 数据
    static func raw(_ input: [UInt8]) throws -> [UInt8] {
        let br = BitReader(input)
        var out = [UInt8]()
        out.reserveCapacity(input.count * 3)

        var last = 0
        repeat {
            last = try br.bits(1)
            let type = try br.bits(2)
            switch type {
            case 0: try stored(br, &out)
            case 1: try fixed(br, &out)
            case 2: try dynamic(br, &out)
            default: throw ZipError.badBlock
            }
        } while last == 0

        return out
    }

    private static func stored(_ br: BitReader, _ out: inout [UInt8]) throws {
        br.align()
        let len = try br.bits(16)
        let nlen = try br.bits(16)
        guard len == ((~nlen) & 0xFFFF) else { throw ZipError.badStored }
        for _ in 0..<len {
            out.append(UInt8(try br.bits(8)))
        }
    }

    private static func fixed(_ br: BitReader, _ out: inout [UInt8]) throws {
        var litLens = [Int](repeating: 0, count: 288)
        for i in 0...143 { litLens[i] = 8 }
        for i in 144...255 { litLens[i] = 9 }
        for i in 256...279 { litLens[i] = 7 }
        for i in 280...287 { litLens[i] = 8 }
        let distLens = [Int](repeating: 5, count: 30)

        let lit = try Huffman(lengths: litLens)
        let dist = try Huffman(lengths: distLens)
        try codes(br, &out, lit, dist)
    }

    private static func dynamic(_ br: BitReader, _ out: inout [UInt8]) throws {
        let hlit = try br.bits(5) + 257
        let hdist = try br.bits(5) + 1
        let hclen = try br.bits(4) + 4

        var clLens = [Int](repeating: 0, count: 19)
        for i in 0..<hclen {
            clLens[clOrder[i]] = try br.bits(3)
        }
        let clh = try Huffman(lengths: clLens)

        var lens = [Int](repeating: 0, count: hlit + hdist)
        var i = 0
        while i < hlit + hdist {
            let sym = try clh.decode(br)
            switch sym {
            case 0...15:
                lens[i] = sym
                i += 1
            case 16:
                guard i > 0 else { throw ZipError.badCodeLength }
                let prev = lens[i - 1]
                let rep = try br.bits(2) + 3
                guard i + rep <= lens.count else { throw ZipError.badCodeLength }
                for _ in 0..<rep { lens[i] = prev; i += 1 }
            case 17:
                let rep = try br.bits(3) + 3
                i += rep
            case 18:
                let rep = try br.bits(7) + 11
                i += rep
            default:
                throw ZipError.badCodeLength
            }
            if i > hlit + hdist { throw ZipError.badCodeLength }
        }

        let litLens = Array(lens[0..<hlit])
        let distLens = Array(lens[hlit..<(hlit + hdist)])
        let lit = try Huffman(lengths: litLens)
        let dist = try Huffman(lengths: distLens)
        try codes(br, &out, lit, dist)
    }

    private static func codes(_ br: BitReader, _ out: inout [UInt8],
                              _ lit: Huffman, _ dist: Huffman) throws {
        while true {
            let sym = try lit.decode(br)
            if sym < 256 {
                out.append(UInt8(sym))
                continue
            }
            if sym == 256 { return }

            let li = sym - 257
            guard li >= 0 && li < lenBase.count else { throw ZipError.badCode }
            let len = lenBase[li] + (try br.bits(lenExtra[li]))

            let ds = try dist.decode(br)
            guard ds < distBase.count else { throw ZipError.badCode }
            let d = distBase[ds] + (try br.bits(distExtra[ds]))
            guard d > 0 && d <= out.count else { throw ZipError.badDistance }

            let start = out.count - d
            for k in 0..<len {
                out.append(out[start + k])
            }
        }
    }
}

// MARK: - ZIP 读取

enum ZipReader {

    /// 读出 zip 里所有条目（文件名 → 原始字节）
    static func unzip(_ data: Data) throws -> [String: [UInt8]] {
        let bytes = [UInt8](data)
        guard bytes.count > 22 else { throw ZipError.notZip }

        // 从尾部往前找 EOCD（0x06054b50），最多退 65557 字节（注释最长 64KB）
        var eocd = -1
        let lower = max(0, bytes.count - 65557)
        var i = bytes.count - 22
        while i >= lower {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4B, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06 {
                eocd = i
                break
            }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notZip }

        let total = u16(bytes, eocd + 10)
        let cdOffset = Int(u32(bytes, eocd + 16))

        var result = [String: [UInt8]]()
        var p = cdOffset
        for _ in 0..<total {
            guard p + 46 <= bytes.count else { throw ZipError.truncated }
            guard bytes[p] == 0x50, bytes[p + 1] == 0x4B,
                  bytes[p + 2] == 0x01, bytes[p + 3] == 0x02 else { throw ZipError.notZip }

            let method = u16(bytes, p + 10)
            let compSize = Int(u32(bytes, p + 20))
            let nameLen = Int(u16(bytes, p + 28))
            let extraLen = Int(u16(bytes, p + 30))
            let commentLen = Int(u16(bytes, p + 32))
            let localOff = Int(u32(bytes, p + 42))

            guard p + 46 + nameLen <= bytes.count else { throw ZipError.truncated }
            let name = String(bytes: bytes[(p + 46)..<(p + 46 + nameLen)], encoding: .utf8) ?? ""

            p += 46 + nameLen + extraLen + commentLen

            // 只关心 xlsx 里用得上的 XML，其余跳过
            guard name.hasSuffix(".xml") || name.hasSuffix(".rels") else { continue }
            guard localOff + 30 <= bytes.count else { throw ZipError.truncated }

            let lNameLen = Int(u16(bytes, localOff + 26))
            let lExtraLen = Int(u16(bytes, localOff + 28))
            let dataStart = localOff + 30 + lNameLen + lExtraLen

            guard dataStart + compSize <= bytes.count else { throw ZipError.truncated }
            let raw = Array(bytes[dataStart..<(dataStart + compSize)])

            let plain: [UInt8]
            switch method {
            case 0:
                plain = raw
            case 8:
                let plainTry = try Inflate.raw(raw)
                plain = plainTry
            default:
                throw ZipError.unsupportedMethod(method)
            }
            result[name] = plain
        }
        return result
    }

    private static func u16(_ b: [UInt8], _ at: Int) -> Int {
        return Int(b[at]) | (Int(b[at + 1]) << 8)
    }

    private static func u32(_ b: [UInt8], _ at: Int) -> UInt32 {
        return UInt32(b[at]) | (UInt32(b[at + 1]) << 8) |
               (UInt32(b[at + 2]) << 16) | (UInt32(b[at + 3]) << 24)
    }
}
