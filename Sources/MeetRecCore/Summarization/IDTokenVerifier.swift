import Foundation
import Security

/// Checks an OpenID Connect ID token signed with RS256.
enum IDTokenVerifier {
    struct Claims: Equatable {
        let subject: String
        let email: String?
    }

    enum Failure: Error, Equatable {
        case malformed
        case unknownKey
        case badSignature
        case wrongIssuer
        case wrongAudience
        case expired
        case wrongNonce
    }

    private struct Header: Decodable {
        let alg: String
        let kid: String?
    }

    private struct KeySet: Decodable {
        struct Key: Decodable {
            let kty: String
            let kid: String?
            let n: String?
            let e: String?
        }
        let keys: [Key]
    }

    static func verify(
        _ token: String,
        keySet: Data,
        issuer: String,
        audience: String,
        nonce: String,
        now: Date
    ) throws -> Claims {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3,
            let headerData = Data(base64URLEncoded: parts[0]),
            let header = try? JSONDecoder().decode(Header.self, from: headerData),
            header.alg == "RS256",
            let payload = Data(base64URLEncoded: parts[1]),
            let claims = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
            let signature = Data(base64URLEncoded: parts[2])
        else { throw Failure.malformed }

        guard let keys = try? JSONDecoder().decode(KeySet.self, from: keySet).keys,
            let key = keys.first(where: { $0.kty == "RSA" && $0.kid == header.kid }),
            let modulus = key.n.flatMap(Data.init(base64URLEncoded:)),
            let exponent = key.e.flatMap(Data.init(base64URLEncoded:)),
            let publicKey = rsaPublicKey(modulus: modulus, exponent: exponent)
        else { throw Failure.unknownKey }

        let signed = Data("\(parts[0]).\(parts[1])".utf8)
        guard
            SecKeyVerifySignature(
                publicKey, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData, signature as CFData, nil)
        else { throw Failure.badSignature }

        guard claims["iss"] as? String == issuer else { throw Failure.wrongIssuer }
        let audiences = claims["aud"] as? [String] ?? [claims["aud"] as? String].compactMap(\.self)
        guard audiences.contains(audience), audiences.count == 1 || claims["azp"] as? String == audience else {
            throw Failure.wrongAudience
        }
        guard let expiry = (claims["exp"] as? NSNumber)?.doubleValue, expiry > now.timeIntervalSince1970 - 60 else {
            throw Failure.expired
        }
        guard claims["nonce"] as? String == nonce else { throw Failure.wrongNonce }
        guard let subject = claims["sub"] as? String, !subject.isEmpty else { throw Failure.malformed }
        return Claims(subject: subject, email: claims["email"] as? String)
    }

    private static func rsaPublicKey(modulus: Data, exponent: Data) -> SecKey? {
        let body = derInteger(modulus) + derInteger(exponent)
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
        ]
        return SecKeyCreateWithData((der(tag: 0x30, body)) as CFData, attributes as CFDictionary, nil)
    }

    private static func derInteger(_ value: Data) -> Data {
        let trimmed = Data(value.drop { $0 == 0 })
        // A leading bit of 1 would make the number negative.
        return der(tag: 0x02, (trimmed.first ?? 0) >= 0x80 ? Data([0]) + trimmed : trimmed)
    }

    private static func der(tag: UInt8, _ content: Data) -> Data {
        var length: [UInt8] = []
        var rest = content.count
        while rest > 0 {
            length.insert(UInt8(rest & 0xff), at: 0)
            rest >>= 8
        }
        if content.count >= 0x80 {
            length.insert(0x80 | UInt8(length.count), at: 0)
        } else if length.isEmpty {
            length = [0]
        }
        return Data([tag]) + Data(length) + content
    }
}

extension Data {
    init?(base64URLEncoded string: String) {
        var base64 = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }

    var base64URLEncoded: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
