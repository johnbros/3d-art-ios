import Foundation

/// Zip files with nothing squeezed. Each file inside starts at a multiple of 64 bytes, which
/// is what a USDZ needs so it can be read in place.
public enum Archive {
    public static func pack(_ files: [(name: String, data: Data)]) -> Data {
        var out = Data(), directory = Data()
        func put(_ v: UInt16, _ d: inout Data) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func put(_ v: UInt32, _ d: inout Data) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        for (name, data) in files {
            let start = out.count, sum = Checksum.crc32(data), title = Data(name.utf8)
            // An extra field takes up the slack. It needs four bytes for its own header.
            var slack = (64 - (start + 30 + title.count) % 64) % 64
            if slack > 0, slack < 4 { slack += 64 }
            func common(_ d: inout Data) {
                put(UInt16(20), &d); put(UInt16(0), &d); put(UInt16(0), &d)
                // The first day a zip can say, so the same art always makes the same file.
                put(UInt16(0), &d); put(UInt16(0x21), &d)
                put(sum, &d); put(UInt32(data.count), &d); put(UInt32(data.count), &d)
                put(UInt16(title.count), &d)
            }
            put(UInt32(0x0403_4b50), &out); common(&out); put(UInt16(slack), &out)
            out.append(title)
            if slack > 0 {
                put(UInt16(0x1986), &out); put(UInt16(slack - 4), &out)
                out.append(Data(count: slack - 4))
            }
            out.append(data)
            put(UInt32(0x0201_4b50), &directory); put(UInt16(20), &directory); common(&directory)
            put(UInt16(0), &directory); put(UInt16(0), &directory); put(UInt16(0), &directory)
            put(UInt16(0), &directory); put(UInt32(0), &directory); put(UInt32(start), &directory)
            directory.append(title)
        }
        let start = out.count
        out.append(directory)
        put(UInt32(0x0605_4b50), &out); put(UInt16(0), &out); put(UInt16(0), &out)
        put(UInt16(files.count), &out); put(UInt16(files.count), &out)
        put(UInt32(directory.count), &out); put(UInt32(start), &out); put(UInt16(0), &out)
        return out
    }

    /// The files inside. Only ones stored as they are can be read, which is all this app and
    /// its Blender add-on ever write.
    public static func unpack(_ data: Data) throws -> [String: Data] {
        let bytes = [UInt8](data)
        func number(_ at: Int, _ size: Int) throws -> Int {
            guard at >= 0, at + size <= bytes.count else { throw ArtStore.Failure.damaged("archive") }
            return (0..<size).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
        }
        // The end record is last, after which there may be a comment.
        var end = bytes.count - 22
        while end >= 0, try number(end, 4) != 0x0605_4b50 {
            end -= 1
            guard bytes.count - end < 70_000 else { throw ArtStore.Failure.notThisFormat }
        }
        guard end >= 0 else { throw ArtStore.Failure.notThisFormat }
        var files: [String: Data] = [:]
        var at = try number(end + 16, 4)
        // Files that share bytes could unpack to far more than was there.
        var total = 0
        for _ in 0..<(try number(end + 10, 2)) {
            guard try number(at, 4) == 0x0201_4b50 else { throw ArtStore.Failure.damaged("archive") }
            let method = try number(at + 10, 2), sum = try number(at + 16, 4), size = try number(at + 24, 4)
            let title = try number(at + 28, 2), extra = try number(at + 30, 2), comment = try number(at + 32, 2)
            let start = try number(at + 42, 4)
            guard at + 46 + title <= bytes.count else { throw ArtStore.Failure.damaged("archive") }
            let name = String(decoding: bytes[at + 46..<at + 46 + title], as: UTF8.self)
            guard method == 0 else { throw ArtStore.Failure.damaged("\(name) is squeezed") }
            let body = start + 30 + (try number(start + 26, 2)) + (try number(start + 28, 2))
            guard body + size <= bytes.count else { throw ArtStore.Failure.damaged(name) }
            total += size
            guard total <= bytes.count else { throw ArtStore.Failure.damaged("archive") }
            let file = Data(bytes[body..<body + size])
            guard Int(Checksum.crc32(file)) == sum else { throw ArtStore.Failure.damaged(name) }
            files[name] = file
            at += 46 + title + extra + comment
        }
        return files
    }
}
