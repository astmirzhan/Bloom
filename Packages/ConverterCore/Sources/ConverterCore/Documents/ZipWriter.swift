import Compression
import Foundation
import zlib

/// Writes a small ZIP in memory, which is what a .docx is. `ditto` and `zip`
/// would need the parts as files first and add entries Word doesn't expect.
struct ZipWriter {
    private var body = Data()
    private var directory = Data()
    private var count = 0

    mutating func add(_ name: String, _ data: Data) {
        let crc = data.withUnsafeBytes { UInt32(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(data.count))) }
        let packed = Self.deflate(data)
        let stored = packed ?? data
        let path = Data(name.utf8)
        var shared = Data()
        shared.append16(20) // version needed
        shared.append16(0x0800) // UTF-8 names
        shared.append16(packed == nil ? 0 : 8)
        shared.append16(0) // time
        shared.append16(0x21) // 1 January 1980: the same input makes the same file
        shared.append32(crc)
        shared.append32(UInt32(stored.count))
        shared.append32(UInt32(data.count))
        shared.append16(UInt16(path.count))
        shared.append16(0)

        directory.append32(0x0201_4B50)
        directory.append16(20)
        directory.append(shared)
        directory.append16(0) // comment
        directory.append16(0) // disk
        directory.append16(0)
        directory.append32(0)
        directory.append32(UInt32(body.count))
        directory.append(path)

        body.append32(0x0403_4B50)
        body.append(shared)
        body.append(path)
        body.append(stored)
        count += 1
    }

    func finished() -> Data {
        var data = body
        let start = UInt32(body.count)
        data.append(directory)
        data.append32(0x0605_4B50)
        data.append16(0)
        data.append16(0)
        data.append16(UInt16(count))
        data.append16(UInt16(count))
        data.append32(UInt32(directory.count))
        data.append32(start)
        data.append16(0)
        return data
    }

    /// Raw DEFLATE, or nil when that isn't smaller (JPEG, PNG).
    private static func deflate(_ data: Data) -> Data? {
        guard data.count > 64 else { return nil }
        var output = Data(count: data.count)
        let written = output.withUnsafeMutableBytes { out in
            data.withUnsafeBytes { source in
                compression_encode_buffer(out.bindMemory(to: UInt8.self).baseAddress!, data.count,
                                          source.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0, written < data.count else { return nil }
        return output.prefix(written)
    }
}

private extension Data {
    mutating func append16(_ value: UInt16) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
    mutating func append32(_ value: UInt32) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
}
