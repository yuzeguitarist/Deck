// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Darwin
import Foundation

/// The process that recognizes text for Deck: the app's own executable, started with `argument`. It reads
/// requests (OCRWorkerMessage) from its input and answers on its output, one at a time, and ends when its
/// input closes.
nonisolated enum OCRWorker {
    static let argument = "--recognize-text"

    static func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        var buffer = OCRWorkerMessage.Frames()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { read(STDIN_FILENO, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            buffer.append(Data(chunk[0..<count]))
            while let frame = buffer.next() {
                guard let request = OCRWorkerMessage.decodeRequest(frame) else { continue }
                let outcome = autoreleasepool { OCRRecognizer.recognize(request.source, settings: request.settings) }
                guard write(OCRWorkerMessage.encode(OCRWorkerMessage.Response(id: request.id, outcome: outcome))) else { exit(0) }
            }
        }
        exit(0)
    }

    private static func write(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(STDOUT_FILENO, bytes.baseAddress! + offset, bytes.count - offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { return false }
                offset += written
            }
            return true
        }
    }
}
