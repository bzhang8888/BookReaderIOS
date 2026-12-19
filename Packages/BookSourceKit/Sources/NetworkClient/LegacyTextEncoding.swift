import Foundation
#if os(Windows)
import WinSDK
#endif

/// GB18030 (a superset of GBK/GB2312) and Big5 conversion -- the non-UTF-8 charsets Chinese novel
/// sites actually use, both for decoding their pages and for encoding a search keyword the way
/// the site expects (`"charset": "gbk"` in a source's search options).
///
/// Apple platforms use CoreFoundation's encodings; Windows (the offline source checker in
/// `Tools/SourceSurvey`) uses the system code pages, so a check run there sees exactly what the
/// iOS app sees. Elsewhere conversion returns `nil` and callers fall back to UTF-8.
public enum LegacyTextEncoding {
    public enum Kind: Equatable, Sendable {
        case gb18030, big5
    }

    /// `gbk`/`gb2312`/`gb18030`/`big5` (any case, surrounding whitespace ignored), else `nil`.
    public static func kind(forCharset charset: String?) -> Kind? {
        switch charset?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "gbk", "gb2312", "gb18030", "gb-2312", "gb_2312", "x-gbk", "cp936": return .gb18030
        case "big5", "big-5": return .big5
        default: return nil
        }
    }

    /// Strict decode: `nil` if `data` isn't valid in this encoding.
    public static func decode(_ data: Data, as kind: Kind) -> String? {
        #if os(Windows)
        return windowsDecode(data, codePage: codePage(kind))
        #elseif canImport(Darwin)
        return String(data: data, encoding: appleEncoding(kind))
        #else
        return nil
        #endif
    }

    public static func encode(_ string: String, as kind: Kind) -> Data? {
        #if os(Windows)
        return windowsEncode(string, codePage: codePage(kind))
        #elseif canImport(Darwin)
        return string.data(using: appleEncoding(kind))
        #else
        return nil
        #endif
    }

    /// Percent-encodes `string` the way Legado's `URLEncoder.encode(value, charset)` does for a
    /// search keyword: the bytes of the charset's encoding (UTF-8 when `charset` is blank or not a
    /// legacy Chinese one, or when conversion isn't available), every byte except RFC 3986's
    /// unreserved characters escaped as `%XX`.
    public static func percentEncode(_ string: String, charset: String?) -> String {
        let bytes: Data
        if let kind = kind(forCharset: charset), let encoded = encode(string, as: kind) {
            bytes = encoded
        } else {
            bytes = Data(string.utf8)
        }
        var result = ""
        result.reserveCapacity(bytes.count * 3)
        for byte in bytes {
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."),
                 UInt8(ascii: "_"), UInt8(ascii: "~"):
                result.unicodeScalars.append(Unicode.Scalar(byte))
            default:
                result += String(format: "%%%02X", byte)
            }
        }
        return result
    }

    #if canImport(Darwin)
    private static func appleEncoding(_ kind: Kind) -> String.Encoding {
        let cf: CFStringEncodings = kind == .gb18030 ? .GB_18030_2000 : .big5
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cf.rawValue)))
    }
    #endif

    #if os(Windows)
    private static func codePage(_ kind: Kind) -> UINT {
        kind == .gb18030 ? 54936 : 950
    }

    private static func windowsDecode(_ data: Data, codePage: UINT) -> String? {
        if data.isEmpty { return "" }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> String? in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: CHAR.self) else { return nil }
            let flags = DWORD(MB_ERR_INVALID_CHARS)
            let length = MultiByteToWideChar(codePage, flags, base, Int32(raw.count), nil, 0)
            guard length > 0 else { return nil }
            var wide = [WCHAR](repeating: 0, count: Int(length))
            let written = MultiByteToWideChar(codePage, flags, base, Int32(raw.count), &wide, length)
            guard written == length else { return nil }
            return String(decoding: wide, as: UTF16.self)
        }
    }

    private static func windowsEncode(_ string: String, codePage: UINT) -> Data? {
        if string.isEmpty { return Data() }
        let wide = Array(string.utf16)
        return wide.withUnsafeBufferPointer { buffer -> Data? in
            guard let base = buffer.baseAddress else { return nil }
            let length = WideCharToMultiByte(codePage, 0, base, Int32(buffer.count), nil, 0, nil, nil)
            guard length > 0 else { return nil }
            var bytes = [CHAR](repeating: 0, count: Int(length))
            let written = WideCharToMultiByte(codePage, 0, base, Int32(buffer.count), &bytes, length, nil, nil)
            guard written == length else { return nil }
            return Data(bytes.map { UInt8(bitPattern: $0) })
        }
    }
    #endif
}
