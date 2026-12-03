// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

//  Lightweight runtime loader for libzstd (for development use).

import Foundation
import Darwin

final class ZstdDynamic {
    static let shared = ZstdDynamic()

    private typealias ZstdDecompressFn = @convention(c) (UnsafeMutableRawPointer?, Int, UnsafeRawPointer?, Int) -> Int
    private typealias ZstdGetFrameContentSizeFn = @convention(c) (UnsafeRawPointer?, Int) -> UInt64
    private typealias ZstdIsErrorFn = @convention(c) (Int) -> UInt32
    private typealias ZstdGetErrorNameFn = @convention(c) (Int) -> UnsafePointer<CChar>?

    private static let contentSizeUnknown: UInt64 = 0xFFFF_FFFF_FFFF_FFFE
    private static let contentSizeError: UInt64 = 0xFFFF_FFFF_FFFF_FFFF

    private nonisolated(unsafe) let handle: UnsafeMutableRawPointer?
    private let decompressFn: ZstdDecompressFn?
    private let getFrameContentSizeFn: ZstdGetFrameContentSizeFn?
    private let isErrorFn: ZstdIsErrorFn?
    private let getErrorNameFn: ZstdGetErrorNameFn?

    private init() {
        let candidates = [
            "/opt/homebrew/lib/libzstd.dylib",
            "/usr/local/lib/libzstd.dylib",
            "libzstd.dylib"
        ]

        var loaded: UnsafeMutableRawPointer?
        for path in candidates {
            if let handle = dlopen(path, RTLD_NOW) {
                loaded = handle
                break
            }
        }
        handle = loaded

        if let handle = loaded {
            if let sym = dlsym(handle, "ZSTD_decompress") {
                decompressFn = unsafeBitCast(sym, to: ZstdDecompressFn.self)
            } else {
                decompressFn = nil
            }
            if let sym = dlsym(handle, "ZSTD_getFrameContentSize") {
                getFrameContentSizeFn = unsafeBitCast(sym, to: ZstdGetFrameContentSizeFn.self)
            } else {
                getFrameContentSizeFn = nil
            }
            if let sym = dlsym(handle, "ZSTD_isError") {
                isErrorFn = unsafeBitCast(sym, to: ZstdIsErrorFn.self)
            } else {
                isErrorFn = nil
            }
            if let sym = dlsym(handle, "ZSTD_getErrorName") {
                getErrorNameFn = unsafeBitCast(sym, to: ZstdGetErrorNameFn.self)
            } else {
                getErrorNameFn = nil
            }
        } else {
            decompressFn = nil
            getFrameContentSizeFn = nil
            isErrorFn = nil
            getErrorNameFn = nil
        }
    }

    deinit {
        if let handle {
            dlclose(handle)
        }
    }

    var isAvailable: Bool {
        handle != nil && decompressFn != nil && getFrameContentSizeFn != nil && isErrorFn != nil
    }

    func decompress(_ data: Data, maxOutputBytes: Int = 128 * 1024 * 1024) -> Result<Data, Failure> {
        guard isAvailable,
              let decompressFn,
              let getFrameContentSizeFn,
              let isErrorFn else {
            return .failure(.notLoaded)
        }

        let sizeResult: UInt64 = data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return Self.contentSizeError }
            return getFrameContentSizeFn(base, raw.count)
        }

        if sizeResult == Self.contentSizeError {
            return .failure(.frameError)
        }
        if sizeResult == Self.contentSizeUnknown {
            return .failure(.frameSizeUnknown)
        }
        if sizeResult > UInt64(maxOutputBytes) {
            return .failure(.outputTooLarge(Int(sizeResult)))
        }

        var output = Data(count: Int(sizeResult))
        let written: Int = output.withUnsafeMutableBytes { outRaw in
            guard let outBase = outRaw.baseAddress else { return -1 }
            return data.withUnsafeBytes { inRaw in
                guard let inBase = inRaw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                return decompressFn(outBase, outRaw.count, inBase, inRaw.count)
            }
        }

        if written < 0 {
            return .failure(.decompressionFailed)
        }

        if isErrorFn(written) != 0 {
            if let nameFn = getErrorNameFn, let cstr = nameFn(written) {
                return .failure(.zstdError(String(cString: cstr)))
            }
            return .failure(.decompressionFailed)
        }

        if written != output.count, written > 0 {
            output.count = written
        }

        return .success(output)
    }

    enum Failure: Error, CustomStringConvertible {
        case notLoaded
        case frameError
        case frameSizeUnknown
        case outputTooLarge(Int)
        case decompressionFailed
        case zstdError(String)

        var description: String {
            switch self {
            case .notLoaded:
                return NSLocalizedString("libzstd 未加载", comment: "zstd error: library not loaded")
            case .frameError:
                return NSLocalizedString("zstd frame 错误", comment: "zstd error: frame error")
            case .frameSizeUnknown:
                return NSLocalizedString("zstd frame size 未知", comment: "zstd error: frame size unknown")
            case .outputTooLarge(let size):
                return String(
                    format: NSLocalizedString("zstd 输出过大 (%d bytes)", comment: "zstd error: output too large"),
                    size
                )
            case .decompressionFailed:
                return NSLocalizedString("zstd 解压失败", comment: "zstd error: decompression failed")
            case .zstdError(let message):
                return message
            }
        }
    }
}
