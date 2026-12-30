import Foundation
import Compression

/// 极简 zip 解压：支持 store(0) 与 deflate(8)，够字体包用
enum Unzip {
    enum ZipError: LocalizedError {
        case badZip
        var errorDescription: String? { "zip 文件损坏或格式不支持" }
    }

    static func extract(zip: URL, to dir: URL) throws -> [URL] {
        let data = try Data(contentsOf: zip)
        var offset = 0
        var out: [URL] = []
        func u16(_ o: Int) -> Int { Int(data[o]) | Int(data[o + 1]) << 8 }
        func u32(_ o: Int) -> Int {
            Int(data[o]) | Int(data[o + 1]) << 8 | Int(data[o + 2]) << 16 | Int(data[o + 3]) << 24
        }
        while offset + 30 <= data.count, u32(offset) == 0x04034b50 { // local file header
            let method = u16(offset + 8)
            let compSize = u32(offset + 18)
            let nameLen = u16(offset + 26)
            let extraLen = u16(offset + 28)
            let nameStart = offset + 30
            let name = String(bytes: data[nameStart..<nameStart + nameLen],
                              encoding: .utf8) ?? ""
            let dataStart = nameStart + nameLen + extraLen
            let comp = data[dataStart..<dataStart + compSize]
            offset = dataStart + compSize
            if name.hasSuffix("/") || name.contains("__MACOSX") { continue }
            let dst = dir.appendingPathComponent(name)
            try FileManager.default.createDirectory(
                at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            let raw: Data
            switch method {
            case 0: raw = Data(comp)
            case 8:
                guard let inflated = inflate(Data(comp)) else { throw ZipError.badZip }
                raw = inflated
            default: continue
            }
            try raw.write(to: dst)
            out.append(dst)
        }
        if out.isEmpty { throw ZipError.badZip }
        return out
    }

    private static func inflate(_ data: Data) -> Data? {
        // zip deflate 是 raw deflate，Compression 框架 COMPRESSION_ZLIB 需跳过 zlib 头时
        // 这里用流式解码，容量按 10 倍预估动态扩
        var dst = Data(count: max(data.count * 10, 1 << 20))
        let dstCapacity = dst.count
        let written = dst.withUnsafeMutableBytes { dstPtr -> Int in
            data.withUnsafeBytes { srcPtr -> Int in
                compression_decode_buffer(
                    dstPtr.baseAddress!.assumingMemoryBound(to: UInt8.self), dstCapacity,
                    srcPtr.baseAddress!.assumingMemoryBound(to: UInt8.self), data.count,
                    nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        return dst.prefix(written)
    }
}
