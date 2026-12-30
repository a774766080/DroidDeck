import Foundation

extension HPACK {
    /// One table per connection, including header blocks for cancelled streams.
    struct Decoder {
        private var table: [(String, String)] = []
        private var capacity = 4096
        private var used = 0

        private func lookup(_ index: Int) throws -> (String, String) {
            guard index > 0, index <= fields.count + table.count else { throw TransportError.malformed }
            return index <= fields.count ? fields[index - 1] : table[index - fields.count - 1]
        }

        private mutating func evict() {
            while used > capacity {
                let (key, value) = table.removeLast()
                used -= key.utf8.count + value.utf8.count + 32
            }
        }

        mutating func decode(_ block: Data) throws -> [String: String] {
            var reader = Reader(bytes: block)
            var headers = [String: String]()
            var length = 0
            while let first = reader.bytes.first {
                let pair: (String, String)
                if first >= 128 {
                    pair = try lookup(reader.integer(7))
                } else if first & 0xe0 == 0x20 {
                    let size = try reader.integer(5)
                    guard length == 0, size <= 4096 else { throw TransportError.malformed }
                    capacity = size
                    evict()
                    continue
                } else {
                    let indexed = first & 64 != 0
                    let nameID = try reader.integer(indexed ? 6 : 4)
                    let name = try nameID == 0 ? reader.string() : lookup(nameID).0
                    pair = (name, try reader.string())
                    if indexed {
                        table.insert(pair, at: 0)
                        used += pair.0.utf8.count + pair.1.utf8.count + 32
                        evict()
                    }
                }
                length += pair.0.utf8.count + pair.1.utf8.count + 32
                guard length <= 65536 else { throw TransportError.malformed }
                headers[pair.0] = pair.1
            }
            return headers
        }
    }

    private struct Reader {
        var bytes: Data

        mutating func integer(_ bits: Int) throws -> Int {
            guard let byte = bytes.popFirst() else { throw TransportError.malformed }
            let mask = (1 << bits) - 1
            var value = Int(byte) & mask
            if value < mask { return value }
            for shift in stride(from: 0, through: 28, by: 7) {
                guard let next = bytes.popFirst() else { throw TransportError.malformed }
                value += Int(next & 127) << shift
                if next < 128 { return value }
            }
            throw TransportError.malformed
        }

        mutating func string() throws -> String {
            guard let first = bytes.first else { throw TransportError.malformed }
            let count = try integer(7)
            guard count <= bytes.count else { throw TransportError.malformed }
            let input = bytes.prefix(count)
            bytes.removeFirst(count)
            if first < 128 { return String(decoding: input, as: UTF8.self) }
            var decoded = [UInt8]()
            var code: UInt32 = 1
            for byte in input {
                for shift in (0...7).reversed() {
                    code = code << 1 | UInt32((byte >> shift) & 1)
                    if let symbol = symbols[code] {
                        guard symbol < 256 else { throw TransportError.malformed }
                        decoded.append(UInt8(symbol))
                        code = 1
                    } else if code >= 1 << 30 {
                        throw TransportError.malformed
                    }
                }
            }
            guard code <= 255, code & (code + 1) == 0 else { throw TransportError.malformed }
            return String(decoding: decoded, as: UTF8.self)
        }
    }
}
