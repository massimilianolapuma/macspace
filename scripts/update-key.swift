#!/usr/bin/env swift
// The project's update key (#104): the Ed25519 key that signs a release's archive, so an
// installed MacSpace installs only what the project released.
//
//   swift scripts/update-key.swift generate <private-key-file>   make a key: the private half to the file, the public half printed
//   swift scripts/update-key.swift public                        print the public half (base64), as the app holds it
//   swift scripts/update-key.swift sign <file>                   print the file's signature (base64)
//   swift scripts/update-key.swift verify <file> <signature-file> <public-key>
//
// `public` and `sign` read the private key (base64) from the environment variable
// MACSPACE_UPDATE_KEY: in the release workflow it comes from the repository secret of that name.
// The key is nowhere in the repository. A GitHub secret cannot be read back: keep a copy of the
// private key somewhere safe off GitHub. Losing it means the installed copies can no longer be
// updated in place (a new key needs a release installed by hand); anyone who has it can sign an
// update every installed copy would accept.
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func key() -> Curve25519.Signing.PrivateKey {
    guard let text = ProcessInfo.processInfo.environment["MACSPACE_UPDATE_KEY"], !text.isEmpty
    else { fail("MACSPACE_UPDATE_KEY is not set") }
    guard let data = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) else { fail("MACSPACE_UPDATE_KEY is not a key") }
    return key
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "generate":
    guard arguments.count == 2 else { fail("usage: generate <private-key-file>") }
    let key = Curve25519.Signing.PrivateKey()
    // Never over a file that exists, and readable by its owner alone from the start.
    let descriptor = open(arguments[1], O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard descriptor >= 0 else { fail("could not create \(arguments[1]) (it must not exist yet)") }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    handle.write(Data((key.rawRepresentation.base64EncodedString() + "\n").utf8))
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "public":
    print(key().publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard arguments.count == 2, let data = FileManager.default.contents(atPath: arguments[1]) else { fail("usage: sign <file>") }
    guard let signature = try? key().signature(for: data) else { fail("could not sign") }
    print(signature.base64EncodedString())
case "verify":
    guard arguments.count == 4, let data = FileManager.default.contents(atPath: arguments[1]),
          let text = try? String(contentsOfFile: arguments[2], encoding: .utf8),
          let signature = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let keyData = Data(base64Encoded: arguments[3]),
          let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)
    else { fail("usage: verify <file> <signature-file> <public-key>") }
    guard publicKey.isValidSignature(signature, for: data) else { fail("the signature does not match") }
    print("ok")
default:
    fail("usage: update-key.swift generate <private-key-file> | public | sign <file> | verify <file> <signature-file> <public-key>")
}
