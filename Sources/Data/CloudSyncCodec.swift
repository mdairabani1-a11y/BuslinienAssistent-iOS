import Foundation
import zlib

/// 1:1 compatible with Android's `CloudSyncCodec` (GZIP RFC 1952 + Base64).
/// Allows routes and Dienstplans to sync seamlessly between Android and iPhone.
enum CloudSyncCodec {
    static let maxFirestorePayloadBytes = 850_000

    static func encode<T: Encodable>(_ value: T) -> String? {
        guard let raw = try? JSONEncoder().encode(value) else { return nil }
        guard let gz = gzipCompress(raw) else { return nil }
        return gz.base64EncodedString()
    }

    static func encodeRouteCompacted(_ route: BusRoute) -> String? {
        if let encoded = encode(route), encoded.utf8.count <= maxFirestorePayloadBytes {
            return encoded
        }
        // Preserve all stops, turns, and roundabouts while thinning straight intermediate points
        var thinned = route
        let pts = route.points
        if pts.count > 2 {
            var kept: [RoutePoint] = [pts[0]]
            for i in 1..<(pts.count - 1) {
                let p = pts[i]
                let important = p.isBusStop ||
                    !(p.turnManeuver ?? "").isEmpty ||
                    !(p.junctionType ?? "").isEmpty ||
                    (p.roundaboutExitNumber ?? 0) > 0
                if important || i % 2 == 0 {
                    kept.append(p)
                }
            }
            kept.append(pts[pts.count - 1])
            thinned.points = kept
        }
        return encode(thinned)
    }

    static func decode<T: Decodable>(_ type: T.Type, jsonGzip: String?, legacyJson: String?) -> T? {
        if let gzStr = jsonGzip, !gzStr.isEmpty,
           let compressed = Data(base64Encoded: gzStr, options: .ignoreUnknownCharacters),
           let raw = gzipDecompress(compressed),
           let decoded = try? JSONDecoder().decode(T.self, from: raw) {
            return decoded
        }
        if let plain = legacyJson, !plain.isEmpty,
           let raw = plain.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(T.self, from: raw) {
            return decoded
        }
        return nil
    }

    static func gzipCompress(_ data: Data) -> Data? {
        guard !data.isEmpty else { return Data() }
        var stream = z_stream()
        var status = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            MAX_WBITS + 16, // GZIP header + trailer (RFC 1952)
            MAX_MEM_LEVEL,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard status == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        var output = Data()
        let chunkSize = 16_384
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        return data.withUnsafeBytes { (rawPtr: UnsafeRawBufferPointer) -> Data? in
            guard let base = rawPtr.bindMemory(to: Bytef.self).baseAddress else { return nil }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(data.count)

            repeat {
                buffer.withUnsafeMutableBufferPointer { bufPtr in
                    stream.next_out = bufPtr.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    status = deflate(&stream, Z_FINISH)
                    let produced = chunkSize - Int(stream.avail_out)
                    if produced > 0, let addr = bufPtr.baseAddress {
                        output.append(addr, count: produced)
                    }
                }
            } while status == Z_OK

            return status == Z_STREAM_END ? output : nil
        }
    }

    static func gzipDecompress(_ data: Data) -> Data? {
        guard !data.isEmpty else { return Data() }
        var stream = z_stream()
        var status = inflateInit2_(
            &stream,
            MAX_WBITS + 32, // Auto-detect GZIP or ZLIB
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard status == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunkSize = 32_768
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        return data.withUnsafeBytes { (rawPtr: UnsafeRawBufferPointer) -> Data? in
            guard let base = rawPtr.bindMemory(to: Bytef.self).baseAddress else { return nil }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(data.count)

            repeat {
                buffer.withUnsafeMutableBufferPointer { bufPtr in
                    stream.next_out = bufPtr.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    status = inflate(&stream, Z_NO_FLUSH)
                    let produced = chunkSize - Int(stream.avail_out)
                    if produced > 0, let addr = bufPtr.baseAddress {
                        output.append(addr, count: produced)
                    }
                }
            } while status == Z_OK

            return status == Z_STREAM_END ? output : nil
        }
    }
}
