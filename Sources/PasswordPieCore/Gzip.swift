import Foundation
import zlib

enum GzipError: Error {
    case failed(Int32)
}

func gzipCompress(_ source: Data) throws -> Data {
    var stream = z_stream()
    let status = deflateInit2_(
        &stream,
        Z_DEFAULT_COMPRESSION,
        Z_DEFLATED,
        MAX_WBITS + 16,
        8,
        Z_DEFAULT_STRATEGY,
        ZLIB_VERSION,
        Int32(MemoryLayout<z_stream>.size)
    )
    guard status == Z_OK else { throw GzipError.failed(status) }
    defer { deflateEnd(&stream) }
    return try transform(source, stream: &stream, finish: true, inflate: false)
}

/// `limit`: the most bytes it may produce. An archive can claim to be small and unpack to gigabytes.
func rawInflate(_ source: Data, limit: Int = .max) throws -> Data {
    var stream = z_stream()
    let status = inflateInit2_(
        &stream,
        -MAX_WBITS,
        ZLIB_VERSION,
        Int32(MemoryLayout<z_stream>.size)
    )
    guard status == Z_OK else { throw GzipError.failed(status) }
    defer { inflateEnd(&stream) }
    return try transform(source, stream: &stream, finish: true, inflate: true, limit: limit)
}

let kdbxMaxInnerPayloadSize = 256 * 1024 * 1024

func gzipDecompress(_ source: Data, limit: Int = kdbxMaxInnerPayloadSize) throws -> Data {
    var stream = z_stream()
    let status = inflateInit2_(
        &stream,
        MAX_WBITS + 16,
        ZLIB_VERSION,
        Int32(MemoryLayout<z_stream>.size)
    )
    guard status == Z_OK else { throw GzipError.failed(status) }
    defer { inflateEnd(&stream) }
    return try transform(source, stream: &stream, finish: true, inflate: true, limit: limit, multiMember: true)
}

private func transform(
    _ source: Data,
    stream: inout z_stream,
    finish: Bool,
    inflate: Bool,
    limit: Int = .max,
    multiMember: Bool = false
) throws -> Data {
    var output = Data()
    let chunk = 65536
    if source.isEmpty {
        if multiMember {
            throw GzipError.failed(Z_DATA_ERROR)
        }
        return output
    }
    guard source.count <= Int(uInt.max) else {
        throw VaultOpenError.unsupported("This file is too large to read.")
    }
    try source.withUnsafeBytes { raw in
        guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return }
        stream.next_in = UnsafeMutablePointer(mutating: base)
        stream.avail_in = uInt(source.count)
        while true {
            var buffer = [UInt8](repeating: 0, count: chunk)
            let availBefore = stream.avail_in
            let code: Int32 = buffer.withUnsafeMutableBytes { outRaw in
                stream.next_out = outRaw.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(chunk)
                let flush: Int32 = (finish && !multiMember) ? Z_FINISH : Z_NO_FLUSH
                if inflate {
                    return zlib.inflate(&stream, flush)
                }
                return deflate(&stream, flush)
            }
            let produced = chunk - Int(stream.avail_out)
            if produced > 0 {
                guard produced <= limit - output.count else {
                    throw VaultOpenError.unsupported("This file is too large to read.")
                }
                output.append(buffer, count: produced)
            }
            if code == Z_STREAM_END {
                if multiMember, stream.avail_in > 0 {
                    let reset = inflateReset(&stream)
                    guard reset == Z_OK else { throw GzipError.failed(reset) }
                    continue
                }
                break
            }
            if multiMember {
                if code == Z_OK && (produced > 0 || stream.avail_in < availBefore) {
                    continue
                }
                if code == Z_BUF_ERROR && produced > 0 {
                    continue
                }
                throw GzipError.failed(code)
            }
            // A full output buffer is not fatal. Z_FINISH reports it as Z_BUF_ERROR.
            if code == Z_OK || (code == Z_BUF_ERROR && produced > 0) {
                continue
            }
            throw GzipError.failed(code)
        }
    }
    return output
}
