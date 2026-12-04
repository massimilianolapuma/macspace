#!/usr/bin/env swift
// The project's update key (#104): the Ed25519 key that signs a release's archive, so an
// installed MacSpace installs only what the project released.
//
//   swift scripts/update-key.swift generate          create the key in the login Keychain, print its public half
//   swift scripts/update-key.swift public            print the public half (base64), as the app holds it
//   swift scripts/update-key.swift sign <file>       print the file's signature (base64)
//   swift scripts/update-key.swift verify <file> <signature-file> <public-key>
//   swift scripts/update-key.swift export            print the PRIVATE key (base64), to keep a copy somewhere safe
//   swift scripts/update-key.swift import            read a private key (base64) from standard input into the Keychain
//
// The private key lives in the login Keychain and nowhere in the repository. Losing it means the
// installed copies can no longer be updated in place (a new key needs a release installed by
// hand); anyone who has it can sign an update every installed copy would accept. Keep one copy
// outside this Mac.
//
// MACSPACE_UPDATE_KEY, when set (base64), is used in place of the Keychain: for tests.
import CryptoKit
import Foundation
import Security

let service = "com.massilp.macspace.update-key"
let account = "ed25519"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func query() -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
}

func storedKey() -> Curve25519.Signing.PrivateKey? {
    if let text = ProcessInfo.processInfo.environment["MACSPACE_UPDATE_KEY"] {
        guard let data = Data(base64Encoded: text), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data)
        else { fail("MACSPACE_UPDATE_KEY is not a key") }
        return key
    }
    var find = query()
    find[kSecReturnData as String] = true
    var item: CFTypeRef?
    let status = SecItemCopyMatching(find as CFDictionary, &item)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = item as? Data, let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data)
    else { fail("the Keychain did not give the update key (status \(status))") }
    return key
}

func requireKey() -> Curve25519.Signing.PrivateKey {
    guard let key = storedKey() else { fail("no update key in the Keychain: run `generate`, or `import` your copy") }
    return key
}

func store(_ key: Curve25519.Signing.PrivateKey) {
    guard storedKey() == nil else { fail("an update key already exists; it is not replaced") }
    var add = query()
    add[kSecValueData as String] = key.rawRepresentation
    add[kSecAttrLabel as String] = "MacSpace update signing key"
    add[kSecAttrDescription as String] = "Signs MacSpace releases for the in-app update. Keep a copy elsewhere."
    let status = SecItemAdd(add as CFDictionary, nil)
    guard status == errSecSuccess else { fail("the Keychain did not take the key (status \(status))") }
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "generate":
    let key = Curve25519.Signing.PrivateKey()
    store(key)
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "public":
    print(requireKey().publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard arguments.count == 2, let data = FileManager.default.contents(atPath: arguments[1]) else { fail("usage: sign <file>") }
    guard let signature = try? requireKey().signature(for: data) else { fail("could not sign") }
    print(signature.base64EncodedString())
case "verify":
    guard arguments.count == 4, let data = FileManager.default.contents(atPath: arguments[1]),
          let text = try? String(contentsOfFile: arguments[2], encoding: .utf8),
          let signature = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let keyData = Data(base64Encoded: arguments[3]),
          let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)
    else { fail("usage: verify <file> <signature-file> <public-key>") }
    guard key.isValidSignature(signature, for: data) else { fail("the signature does not match") }
    print("ok")
case "export":
    print(requireKey().rawRepresentation.base64EncodedString())
case "import":
    guard let line = readLine(strippingNewline: true), let data = Data(base64Encoded: line),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) else { fail("standard input is not a key") }
    store(key)
    print(key.publicKey.rawRepresentation.base64EncodedString())
default:
    fail("usage: update-key.swift generate | public | sign <file> | verify <file> <signature-file> <public-key> | export | import")
}
