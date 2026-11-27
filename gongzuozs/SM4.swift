import Foundation

/// 国密 SM4（GB/T 32907-2016）
/// 只实现邮政电商标快 AMP 接口需要的 ECB 加密
enum SM4 {

    /// 标准 S-box（与 GB/T 32907 一致，逐字节比对过）
    private static let sbox: [UInt8] = [
        0xd6, 0x90, 0xe9, 0xfe, 0xcc, 0xe1, 0x3d, 0xb7, 0x16, 0xb6, 0x14, 0xc2, 0x28, 0xfb, 0x2c, 0x05,
        0x2b, 0x67, 0x9a, 0x76, 0x2a, 0xbe, 0x04, 0xc3, 0xaa, 0x44, 0x13, 0x26, 0x49, 0x86, 0x06, 0x99,
        0x9c, 0x42, 0x50, 0xf4, 0x91, 0xef, 0x98, 0x7a, 0x33, 0x54, 0x0b, 0x43, 0xed, 0xcf, 0xac, 0x62,
        0xe4, 0xb3, 0x1c, 0xa9, 0xc9, 0x08, 0xe8, 0x95, 0x80, 0xdf, 0x94, 0xfa, 0x75, 0x8f, 0x3f, 0xa6,
        0x47, 0x07, 0xa7, 0xfc, 0xf3, 0x73, 0x17, 0xba, 0x83, 0x59, 0x3c, 0x19, 0xe6, 0x85, 0x4f, 0xa8,
        0x68, 0x6b, 0x81, 0xb2, 0x71, 0x64, 0xda, 0x8b, 0xf8, 0xeb, 0x0f, 0x4b, 0x70, 0x56, 0x9d, 0x35,
        0x1e, 0x24, 0x0e, 0x5e, 0x63, 0x58, 0xd1, 0xa2, 0x25, 0x22, 0x7c, 0x3b, 0x01, 0x21, 0x78, 0x87,
        0xd4, 0x00, 0x46, 0x57, 0x9f, 0xd3, 0x27, 0x52, 0x4c, 0x36, 0x02, 0xe7, 0xa0, 0xc4, 0xc8, 0x9e,
        0xea, 0xbf, 0x8a, 0xd2, 0x40, 0xc7, 0x38, 0xb5, 0xa3, 0xf7, 0xf2, 0xce, 0xf9, 0x61, 0x15, 0xa1,
        0xe0, 0xae, 0x5d, 0xa4, 0x9b, 0x34, 0x1a, 0x55, 0xad, 0x93, 0x32, 0x30, 0xf5, 0x8c, 0xb1, 0xe3,
        0x1d, 0xf6, 0xe2, 0x2e, 0x82, 0x66, 0xca, 0x60, 0xc0, 0x29, 0x23, 0xab, 0x0d, 0x53, 0x4e, 0x6f,
        0xd5, 0xdb, 0x37, 0x45, 0xde, 0xfd, 0x8e, 0x2f, 0x03, 0xff, 0x6a, 0x72, 0x6d, 0x6c, 0x5b, 0x51,
        0x8d, 0x1b, 0xaf, 0x92, 0xbb, 0xdd, 0xbc, 0x7f, 0x11, 0xd9, 0x5c, 0x41, 0x1f, 0x10, 0x5a, 0xd8,
        0x0a, 0xc1, 0x31, 0x88, 0xa5, 0xcd, 0x7b, 0xbd, 0x2d, 0x74, 0xd0, 0x12, 0xb8, 0xe5, 0xb4, 0xb0,
        0x89, 0x69, 0x97, 0x4a, 0x0c, 0x96, 0x77, 0x7e, 0x65, 0xb9, 0xf1, 0x09, 0xc5, 0x6e, 0xc6, 0x84,
        0x18, 0xf0, 0x7d, 0xec, 0x3a, 0xdc, 0x4d, 0x20, 0x79, 0xee, 0x5f, 0x3e, 0xd7, 0xcb, 0x39, 0x48
    ]

    private static let fk: [UInt32] = [0xa3b1_bac6, 0x56aa_3350, 0x677d_9197, 0xb270_22dc]

    // MARK: - 基础运算

    @inline(__always)
    private static func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x << n) | (x >> (32 - n))
    }

    @inline(__always)
    private static func tau(_ a: UInt32) -> UInt32 {
        (UInt32(sbox[Int((a >> 24) & 0xff)]) << 24)
            | (UInt32(sbox[Int((a >> 16) & 0xff)]) << 16)
            | (UInt32(sbox[Int((a >> 8) & 0xff)]) << 8)
            | UInt32(sbox[Int(a & 0xff)])
    }

    /// 轮函数线性变换 T
    @inline(__always)
    private static func t(_ a: UInt32) -> UInt32 {
        a ^ rotl(a, 2) ^ rotl(a, 10) ^ rotl(a, 18) ^ rotl(a, 24)
    }

    /// 密钥扩展用的 T'
    @inline(__always)
    private static func tKey(_ a: UInt32) -> UInt32 {
        a ^ rotl(a, 13) ^ rotl(a, 23)
    }

    @inline(__always)
    private static func be32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
    }

    /// CK[i] 的第 j 字节 = (4i+j)*7 mod 256
    @inline(__always)
    private static func ck(_ i: Int) -> UInt32 {
        var v: UInt32 = 0
        for j in 0..<4 {
            v |= UInt32(UInt8(((4 * i + j) * 7) & 0xff)) << (24 - 8 * j)
        }
        return v
    }

    // MARK: - 密钥扩展

    private static func roundKeys(_ key: [UInt8]) -> [UInt32] {
        var k = [UInt32](repeating: 0, count: 4)
        for i in 0..<4 { k[i] = be32(key, i * 4) ^ fk[i] }
        var rk = [UInt32]()
        rk.reserveCapacity(32)
        var expanded = k
        for i in 0..<32 {
            let next = expanded[i] ^ tKey(tau(expanded[i + 1] ^ expanded[i + 2] ^ expanded[i + 3] ^ ck(i)))
            rk.append(next)
            expanded.append(next)
        }
        return rk
    }

    // MARK: - 单块

    private static func encryptBlock(_ block: [UInt8], _ rk: [UInt32]) -> [UInt8] {
        var x = [UInt32](repeating: 0, count: 36)
        for i in 0..<4 { x[i] = be32(block, i * 4) }
        for i in 0..<32 {
            x[i + 4] = x[i] ^ t(tau(x[i + 1] ^ x[i + 2] ^ x[i + 3] ^ rk[i]))
        }
        var out = [UInt8]()
        out.reserveCapacity(16)
        for i in (0..<4).reversed() {
            let v = x[32 + i]
            out.append(UInt8((v >> 24) & 0xff))
            out.append(UInt8((v >> 16) & 0xff))
            out.append(UInt8((v >> 8) & 0xff))
            out.append(UInt8(v & 0xff))
        }
        return out
    }

    // MARK: - 对外

    /// ECB 加密，要求 data 长度为 16 的倍数、key 为 16 字节
    static func encryptECB(_ data: Data, key: Data) -> Data {
        let keyBytes = [UInt8](key)
        precondition(keyBytes.count == 16, "SM4 密钥必须是 16 字节")
        let bytes = [UInt8](data)
        precondition(bytes.count % 16 == 0, "SM4 数据长度必须是 16 的倍数")
        let rk = roundKeys(keyBytes)
        var out = [UInt8]()
        out.reserveCapacity(bytes.count)
        var offset = 0
        while offset < bytes.count {
            out.append(contentsOf: encryptBlock(Array(bytes[offset..<(offset + 16)]), rk))
            offset += 16
        }
        return Data(out)
    }

    /// PKCS7 填充（长度正好整除时补满一整块）
    static func pkcs7Pad(_ data: Data) -> Data {
        let pad = 16 - (data.count % 16)
        var out = data
        out.append(contentsOf: [UInt8](repeating: UInt8(pad), count: pad))
        return out
    }

    /// 国标测试向量自检：key=plain=0123456789abcdeffedcba9876543210 → 681edf34d206965e86b3e94f536e4246
    /// 一旦 S-box / 轮函数写错，取号前就能拦下来，而不是发出去一个解不开的包
    static let selfTestPassed: Bool = {
        let hexKey = "0123456789abcdeffedcba9876543210"
        let bytes = stride(from: 0, to: hexKey.count, by: 2).compactMap { i -> UInt8? in
            let start = hexKey.index(hexKey.startIndex, offsetBy: i)
            let end = hexKey.index(start, offsetBy: 2)
            return UInt8(hexKey[start..<end], radix: 16)
        }
        guard bytes.count == 16 else { return false }
        let data = Data(bytes)
        let cipher = encryptECB(data, key: data)
        let got = cipher.map { String(format: "%02x", $0) }.joined()
        return got == "681edf34d206965e86b3e94f536e4246"
    }()
}
