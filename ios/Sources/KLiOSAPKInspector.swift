import Foundation
import ZIPFoundation

struct KLiOSAPKInspection {
    let packageIdentifier: String?
    let splitName: String?
    let abis: [String]
    let nativeLibraries: [String]
    let dexCount: Int
    let assetCount: Int

    var summary: String {
        let package = packageIdentifier ?? "package ID unavailable"
        let abiText = abis.isEmpty ? "no native ABI" : abis.joined(separator: ", ")
        return "\(package) · ABI: \(abiText) · \(nativeLibraries.count) native libs · \(dexCount) DEX"
    }
}

enum KLiOSAPKInspector {
    static func inspect(_ url: URL, temporaryDirectory: URL) throws -> KLiOSAPKInspection {
        guard let archive = Archive(url: url, accessMode: .read) else {
            throw NSError(domain: "KLiOSAPKInspector", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "The APK is not a readable ZIP archive."])
        }

        var abis = Set<String>()
        var libraries: [String] = []
        var dex = Set<String>()
        var assets = 0
        var manifestData: Data?

        for entry in archive {
            let path = entry.path
            if path.hasPrefix("lib/") {
                let parts = path.split(separator: "/")
                if parts.count == 3, parts[0] == "lib", parts[2].hasSuffix(".so") {
                    abis.insert(String(parts[1]))
                    libraries.append(String(parts[2]))
                }
            }
            if path.range(of: #"(^|/)classes([0-9]*)?\\.dex$"#, options: .regularExpression) != nil {
                dex.insert(path)
            }
            if path.hasPrefix("assets/"), entry.type == .file { assets += 1 }
            if path == "AndroidManifest.xml" {
                try FileManager.default.createDirectory(at: temporaryDirectory,
                                                        withIntermediateDirectories: true)
                let manifestURL = temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xml")
                try archive.extract(entry, to: manifestURL, skipCRC32: false)
                manifestData = try Data(contentsOf: manifestURL)
                try? FileManager.default.removeItem(at: manifestURL)
            }
        }

        let manifest = manifestData.flatMap(parseBinaryXML)
        return KLiOSAPKInspection(
            packageIdentifier: manifest?.packageName,
            splitName: manifest?.splitName,
            abis: abis.sorted(),
            nativeLibraries: libraries.sorted(),
            dexCount: dex.count,
            assetCount: assets
        )
    }

    private struct ManifestStrings {
        let packageName: String?
        let splitName: String?
    }

    private static func parseBinaryXML(_ data: Data) -> ManifestStrings? {
        guard data.count >= 8, u16(data, 0) == 0x0003 else { return nil }
        var strings: [String] = []
        var offset = 8

        while offset + 8 <= data.count {
            let type = u16(data, offset)
            let headerSize = Int(u16(data, offset + 2))
            let chunkSize = Int(u32(data, offset + 4))
            guard chunkSize >= 8, offset + chunkSize <= data.count else { break }

            if type == 0x0001, headerSize >= 28, offset + 28 <= data.count {
                let count = Int(u32(data, offset + 8))
                let flags = u32(data, offset + 16)
                let stringsStart = Int(u32(data, offset + 20))
                let utf8 = (flags & 0x00000100) != 0
                let offsetsStart = offset + headerSize
                if count > 0, count < 100_000, offsetsStart + count * 4 <= offset + chunkSize {
                    strings.reserveCapacity(count)
                    for index in 0..<count {
                        let relative = Int(u32(data, offsetsStart + index * 4))
                        let start = offset + stringsStart + relative
                        guard start < offset + chunkSize else { strings.append(""); continue }
                        if utf8 {
                            let (_, lengthBytes) = readLength8(data, start)
                            let (length, textStart) = readLength8(data, start + lengthBytes)
                            let end = min(textStart + length, offset + chunkSize)
                            strings.append(String(data: data[textStart..<end], encoding: .utf8) ?? "")
                        } else {
                            let (length, lengthBytes) = readLength16(data, start)
                            let textStart = start + lengthBytes
                            let end = min(textStart + length * 2, offset + chunkSize)
                            strings.append(String(data: data[textStart..<end], encoding: .utf16LittleEndian) ?? "")
                        }
                    }
                }
            } else if type == 0x0102, offset + 36 <= data.count {
                let elementNameIndex = Int(u32(data, offset + 20))
                let attributeStart = Int(u16(data, offset + 24))
                let attributeSize = Int(u16(data, offset + 26))
                let attributeCount = Int(u16(data, offset + 28))
                let attributes = offset + 16 + attributeStart
                var package: String?
                var split: String?
                if attributeSize >= 20, attributeCount < 4096 {
                    for index in 0..<attributeCount {
                        let a = attributes + index * attributeSize
                        guard a + 20 <= offset + chunkSize else { break }
                        let nameIndex = Int(u32(data, a + 4))
                        let rawIndex = Int(u32(data, a + 8))
                        let valueType = data[a + 15]
                        let typedIndex = Int(u32(data, a + 16))
                        guard strings.indices.contains(nameIndex) else { continue }
                        let name = strings[nameIndex]
                        let value: String?
                        if rawIndex != 0xffff_ffff, strings.indices.contains(rawIndex) {
                            value = strings[rawIndex]
                        } else if valueType == 0x03, strings.indices.contains(typedIndex) {
                            value = strings[typedIndex]
                        } else { value = nil }
                        if name == "package" { package = value }
                        if name == "split" { split = value }
                    }
                }
                if strings.indices.contains(elementNameIndex), strings[elementNameIndex] == "manifest" {
                    return ManifestStrings(packageName: package, splitName: split)
                }
            }
            offset += chunkSize
        }
        return nil
    }

    private static func u16(_ data: Data, _ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= data.count else { return 0 }
        return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { return 0 }
        return UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8) |
               (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
    }

    private static func readLength8(_ data: Data, _ offset: Int) -> (Int, Int) {
        guard offset < data.count else { return (0, 0) }
        let first = Int(data[offset])
        if first & 0x80 == 0 { return (first, 1) }
        guard offset + 1 < data.count else { return (0, 1) }
        return (((first & 0x7f) << 8) | Int(data[offset + 1]), 2)
    }

    private static func readLength16(_ data: Data, _ offset: Int) -> (Int, Int) {
        let first = Int(u16(data, offset))
        if first & 0x8000 == 0 { return (first, 2) }
        return (((first & 0x7fff) << 16) | Int(u16(data, offset + 2)), 4)
    }
}
