import Foundation

/// Reads and cleans JPEG files before they are sent.
public enum JPEG {
    /// What a JPEG can carry about where, when and with what it was taken, or who took it.
    public enum Metadata: String, Hashable, Sendable, CaseIterable {
        case exif, xmp, iptc, comment
        case multiPicture = "multi_picture"
        /// Bytes after the picture ends, often a second picture with its own Exif.
        case afterEnd = "after_end"
        /// Any other application segment a decoder does not need, such as a maker's notes, C2PA content credentials or a thumbnail.
        case other
        /// The file stops being JPEG segments that can be read. Decode and encode it again before sending it.
        case unreadable
    }

    static func isJPEG(_ data: Data) -> Bool { data.count > 3 && data.starts(with: [0xff, 0xd8, 0xff]) }

    /// The pixel size from the file's first frame header, or nil when there is none before the image data.
    public static func size(_ data: Data) -> (width: Int, height: Int)? {
        let bytes = [UInt8](data)
        guard bytes.count >= 4, bytes[0] == 0xff, bytes[1] == 0xd8, bytes[2] == 0xff else { return nil }
        var at = 2
        while at + 4 <= bytes.count {
            guard bytes[at] == 0xff else { return nil }
            let marker = bytes[at + 1]
            if marker == 0xff {
                at += 1
                continue
            }
            if hasNoLength(marker) {
                at += 2
                continue
            }
            // The end, or the start of image data, before any frame header.
            if marker == 0xd9 || marker == 0xda { return nil }
            let length = Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
            if length < 2 { return nil }
            // SOF0 to SOF15, without DHT, JPG and DAC.
            if (0xc0...0xcf).contains(marker), ![0xc4, 0xc8, 0xcc].contains(marker) {
                guard at + 9 <= bytes.count else { return nil }
                let height = Int(bytes[at + 5]) << 8 | Int(bytes[at + 6])
                let width = Int(bytes[at + 7]) << 8 | Int(bytes[at + 8])
                return width > 0 && height > 0 ? (width, height) : nil
            }
            at += 2 + length
        }
        return nil
    }

    /// The metadata a JPEG still carries, each kind once, in file order. Empty for a clean file.
    public static func metadata(_ data: Data) -> [Metadata] {
        let bytes = [UInt8](data)
        guard bytes.count >= 4, bytes[0] == 0xff, bytes[1] == 0xd8 else { return [.unreadable] }
        let walk = Walk(bytes)
        var kinds = walk.metadata.map(\.kind)
        if walk.isUnreadable { kinds.append(.unreadable) } else if bytes[walk.end...].contains(where: { $0 != 0 }) { kinds.append(.afterEnd) }
        var seen: Set<Metadata> = []
        return kinds.filter { seen.insert($0).inserted }
    }

    /// The JPEG without its metadata: Exif and XMP (camera, time and often GPS position), IPTC, comments,
    /// the multi-picture index, every other application segment a decoder does not need and everything after the
    /// picture's end. A damaged file, whose metadata stays `unreadable`, is cleaned only up to the damage. The colour profile and the picture stay as they are.
    ///
    /// `PhotoClient` does this to every photo it sends. Exif also holds which way up the photo is, so turn the pixels upright before.
    public static func withoutMetadata(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 4, bytes[0] == 0xff, bytes[1] == 0xd8 else { return data }
        let walk = Walk(bytes)
        if walk.metadata.isEmpty, walk.end == bytes.count { return data }
        var out = Data(capacity: walk.end)
        var from = 0
        for found in walk.metadata {
            out.append(contentsOf: bytes[from..<found.range.lowerBound])
            from = found.range.upperBound
        }
        out.append(contentsOf: bytes[from..<walk.end])
        return out
    }

    /// Markers without a length: TEM and the restart markers.
    private static func hasNoLength(_ marker: UInt8) -> Bool { marker == 0x01 || (0xd0...0xd7).contains(marker) }

    /// Every segment of a JPEG, through each scan's image data, to the end of the picture.
    private struct Walk {
        var metadata: [(kind: Metadata, range: Range<Int>)] = []
        /// Just after the end of image marker, or the file's length when there is none.
        var end: Int
        var isUnreadable = false

        init(_ bytes: [UInt8]) {
            end = bytes.count
            var at = 2
            while at < bytes.count {
                guard bytes[at] == 0xff, at + 1 < bytes.count else {
                    isUnreadable = true
                    return
                }
                let marker = bytes[at + 1]
                if marker == 0xff {
                    at += 1
                    continue
                }
                if JPEG.hasNoLength(marker) {
                    at += 2
                    continue
                }
                if marker == 0xd9 {
                    end = at + 2
                    return
                }
                // A second picture before the first one's end.
                if marker == 0xd8 {
                    isUnreadable = true
                    return
                }
                let length = at + 4 <= bytes.count ? Int(bytes[at + 2]) << 8 | Int(bytes[at + 3]) : 0
                guard length >= 2, at + 2 + length <= bytes.count else {
                    isUnreadable = true
                    return
                }
                if let kind = Self.kind(bytes, marker, at + 4..<at + 2 + length) { metadata.append((kind, at..<at + 2 + length)) }
                at += 2 + length
                guard marker == 0xda else { continue }
                // Image data runs to the next marker that is not part of it.
                while at + 1 < bytes.count {
                    if bytes[at] != 0xff {
                        at += 1
                    } else if bytes[at + 1] == 0 || (0xd0...0xd7).contains(bytes[at + 1]) {
                        at += 2
                    } else if bytes[at + 1] == 0xff {
                        at += 1
                    } else {
                        break
                    }
                }
                // Some encoders write no end of image marker. Nothing can hide after image data that runs to the end.
                if at + 1 >= bytes.count { return }
            }
        }

        /// Nil for what a decoder needs: the frame, its tables and scans, a plain JFIF header, the colour profile and
        /// Adobe's colour transform.
        private static func kind(_ bytes: [UInt8], _ marker: UInt8, _ payload: Range<Int>) -> Metadata? {
            func holds(_ text: String) -> Bool { bytes[payload].starts(with: text.utf8) }
            switch marker {
            case 0xfe: return .comment
            case 0xe1: return holds("Exif\0") ? .exif : .xmp
            case 0xed: return .iptc
            case 0xe2 where holds("MPF\0"): return .multiPicture
            // 14 bytes is a JFIF header without a thumbnail, which may show what a crop took away.
            case 0xe0 where holds("JFIF\0") && payload.count == 14: return nil
            case 0xe2 where holds("ICC_PROFILE\0"): return nil
            case 0xee where holds("Adobe") && payload.count <= 12: return nil
            // Decoders read no JPG segment.
            case 0xc8: return .other
            // The number of lines and the restart interval, each of one length.
            case 0xdc, 0xdd: return payload.count == 2 ? nil : .other
            case 0xc0...0xcf, 0xda, 0xdb: return nil
            default: return .other
            }
        }
    }
}
