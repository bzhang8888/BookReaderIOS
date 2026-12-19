#if canImport(CommonCrypto)
import Foundation
import CommonCrypto

/// The hashing / HMAC / symmetric-cipher helpers behind `java.md5Encode`, `java.HMacHex`,
/// `java.createSymmetricCrypto`, `java.aesBase64DecodeToString`, ... (Legado's JsEncodeUtils,
/// which wraps Hutool). Transformations are Java-style: `AES/CBC/PKCS5Padding`,
/// `DESede/ECB/NoPadding`, ...
enum JSCrypto {
    static func digest(_ data: Data, algorithm: String) -> Data? {
        let name = algorithm.uppercased().replacingOccurrences(of: "-", with: "")
        var output: [UInt8]
        switch name {
        case "MD5":
            output = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_MD5($0.baseAddress, CC_LONG(data.count), &output) }
        case "SHA1":
            output = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_SHA1($0.baseAddress, CC_LONG(data.count), &output) }
        case "SHA224":
            output = [UInt8](repeating: 0, count: Int(CC_SHA224_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_SHA224($0.baseAddress, CC_LONG(data.count), &output) }
        case "SHA256":
            output = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(data.count), &output) }
        case "SHA384":
            output = [UInt8](repeating: 0, count: Int(CC_SHA384_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_SHA384($0.baseAddress, CC_LONG(data.count), &output) }
        case "SHA512":
            output = [UInt8](repeating: 0, count: Int(CC_SHA512_DIGEST_LENGTH))
            data.withUnsafeBytes { _ = CC_SHA512($0.baseAddress, CC_LONG(data.count), &output) }
        default:
            return nil
        }
        return Data(output)
    }

    static func hmac(_ data: Data, algorithm: String, key: Data) -> Data? {
        let name = algorithm.uppercased().replacingOccurrences(of: "HMAC", with: "").replacingOccurrences(of: "-", with: "")
        let spec: (CCHmacAlgorithm, Int32)?
        switch name {
        case "MD5": spec = (CCHmacAlgorithm(kCCHmacAlgMD5), CC_MD5_DIGEST_LENGTH)
        case "SHA1": spec = (CCHmacAlgorithm(kCCHmacAlgSHA1), CC_SHA1_DIGEST_LENGTH)
        case "SHA224": spec = (CCHmacAlgorithm(kCCHmacAlgSHA224), CC_SHA224_DIGEST_LENGTH)
        case "SHA256": spec = (CCHmacAlgorithm(kCCHmacAlgSHA256), CC_SHA256_DIGEST_LENGTH)
        case "SHA384": spec = (CCHmacAlgorithm(kCCHmacAlgSHA384), CC_SHA384_DIGEST_LENGTH)
        case "SHA512": spec = (CCHmacAlgorithm(kCCHmacAlgSHA512), CC_SHA512_DIGEST_LENGTH)
        default: spec = nil
        }
        guard let (alg, length) = spec else { return nil }
        var output = [UInt8](repeating: 0, count: Int(length))
        key.withUnsafeBytes { keyBytes in
            data.withUnsafeBytes { dataBytes in
                CCHmac(alg, keyBytes.baseAddress, key.count, dataBytes.baseAddress, data.count, &output)
            }
        }
        return Data(output)
    }

    /// `encrypt == false` decrypts. `nil` on any failure (bad key size, bad padding, ...).
    static func crypt(_ data: Data, transformation: String, key: Data, iv: Data?, encrypt: Bool) -> Data? {
        let parts = transformation.uppercased().split(separator: "/").map(String.init)
        let algorithmName = parts.first ?? "AES"
        let mode = parts.count > 1 ? parts[1] : "ECB"
        let padding = parts.count > 2 ? parts[2] : "PKCS5PADDING"

        let spec: (CCAlgorithm, Int)?
        switch algorithmName {
        case "AES": spec = (CCAlgorithm(kCCAlgorithmAES), kCCBlockSizeAES128)
        case "DES": spec = (CCAlgorithm(kCCAlgorithmDES), kCCBlockSizeDES)
        case "DESEDE", "3DES", "TRIPLEDES": spec = (CCAlgorithm(kCCAlgorithm3DES), kCCBlockSize3DES)
        default: spec = nil
        }
        guard let (algorithm, blockSize) = spec else { return nil }

        var options = CCOptions(0)
        if mode == "ECB" { options |= CCOptions(kCCOptionECBMode) }
        let usesPadding = padding.contains("PKCS")
        if usesPadding { options |= CCOptions(kCCOptionPKCS7Padding) }

        var input = data
        if !usesPadding, encrypt, input.count % blockSize != 0 {
            // Java's NoPadding would throw; zero-pad like most sources' server side expects.
            input.append(Data(repeating: 0, count: blockSize - input.count % blockSize))
        }
        let ivData: Data? = mode == "ECB" ? nil : (iv ?? Data(repeating: 0, count: blockSize))

        var output = Data(count: input.count + blockSize)
        var moved = 0
        let outputCount = output.count
        let status = output.withUnsafeMutableBytes { outBytes in
            input.withUnsafeBytes { inBytes in
                key.withUnsafeBytes { keyBytes in
                    (ivData ?? Data()).withUnsafeBytes { ivBytes in
                        CCCrypt(
                            CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), algorithm, options,
                            keyBytes.baseAddress, key.count,
                            ivData == nil ? nil : ivBytes.baseAddress,
                            inBytes.baseAddress, input.count,
                            outBytes.baseAddress, outputCount, &moved
                        )
                    }
                }
            }
        }
        guard status == CCCryptorStatus(kCCSuccess) else { return nil }
        output.count = moved
        return output
    }
}
#endif
