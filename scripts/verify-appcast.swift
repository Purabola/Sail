// Checks an appcast the way a friend's Sail will, before it is published. Run by scripts/appcast.sh:
//   swift scripts/verify-appcast.swift <appcast.xml> <archive> <Sail.app> <expected download URL>
// The signature is checked with the public key inside the app, not with the private key that made it,
// so an app built with another key is caught here and not on a friend's Mac.
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: appcast check: \(message)\n".utf8))
    exit(1)
}

let args = CommandLine.arguments
guard args.count == 5 else { fail("usage: verify-appcast.swift <appcast.xml> <archive> <Sail.app> <URL>") }
let (feedPath, archivePath, appPath, expectedURL) = (args[1], args[2], args[3], args[4])

guard let info = NSDictionary(contentsOfFile: appPath + "/Contents/Info.plist") else { fail("can't read the app's Info.plist") }
func plist(_ key: String) -> String {
    guard let value = info[key] as? String, !value.isEmpty else { fail("the app's Info.plist has no \(key)") }
    return value
}
guard let feed = try? XMLDocument(contentsOf: URL(fileURLWithPath: feedPath)) else { fail("the appcast is not valid XML") }
guard let archive = try? Data(contentsOf: URL(fileURLWithPath: archivePath)) else { fail("can't read the archive") }

let items = (try? feed.nodes(forXPath: "/rss/channel/item")) ?? []
guard items.count == 1, let item = items[0] as? XMLElement else { fail("expected 1 release in the appcast, found \(items.count)") }
func expect(_ name: String, _ found: String?, _ wanted: String) {
    guard found == wanted else { fail("\(name) is \(found ?? "missing"), expected \(wanted)") }
}
func child(_ name: String) -> String? { item.elements(forName: name).first?.stringValue }

expect("sparkle:version", child("sparkle:version"), plist("CFBundleVersion"))
expect("sparkle:shortVersionString", child("sparkle:shortVersionString"), plist("CFBundleShortVersionString"))
expect("sparkle:minimumSystemVersion", child("sparkle:minimumSystemVersion"), plist("LSMinimumSystemVersion"))
guard let notes = child("description"), !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { fail("no release notes") }

guard let enclosure = item.elements(forName: "enclosure").first else { fail("no enclosure") }
expect("the download URL", enclosure.attribute(forName: "url")?.stringValue, expectedURL)
expect("the length", enclosure.attribute(forName: "length")?.stringValue, String(archive.count))

guard let keyData = Data(base64Encoded: plist("SUPublicEDKey")),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else { fail("SUPublicEDKey in the app is not an Ed25519 key") }
guard let text = enclosure.attribute(forName: "sparkle:edSignature")?.stringValue, let signature = Data(base64Encoded: text) else {
    fail("the archive is not signed (the signing key probably doesn't match the public key in the app)")
}
guard key.isValidSignature(signature, for: archive) else {
    fail("the signature does not match the public key in the app: wrong signing key, or the archive was changed after signing")
}
print("Appcast OK: \(plist("CFBundleShortVersionString")) (\(plist("CFBundleVersion"))), \(archive.count) bytes, signature matches the key in the app.")
