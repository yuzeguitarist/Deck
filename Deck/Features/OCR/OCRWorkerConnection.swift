// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Starts the text recognition worker when a picture comes, hands it the pictures one by one, and lets it
/// end half a minute after the last answer, so that its memory goes back to the system.
nonisolated final class OCRWorkerConnection: @unchecked Sendable {
    static let shared = OCRWorkerConnection()

    /// What became of a picture sent to the worker.
    enum Answer: Sendable {
        case recognized(OCRRecognizer.Outcome)
        /// The worker could not take the picture; the caller recognizes it itself.
        case unavailable
        /// The worker crashed on the picture or did not answer in time. Recognizing it in Deck could do
        /// the same to Deck, so the picture goes without text.
        case failed
    }

    private final class WorkerSession {
        let id: ObjectIdentifier
        let process: Process
        var input: FileHandle?
        /// Kept alive until `readSource`'s cancel handler closes it, so `readSource` never observes a reused fd.
        let output: FileHandle
        var readSource: DispatchSourceRead?
        var frames = OCRWorkerMessage.Frames()
        var deadlineWork: DispatchWorkItem?
        var ending: DispatchWorkItem?

        init(process: Process, input: FileHandle, output: FileHandle) {
            self.id = ObjectIdentifier(process)
            self.process = process
            self.input = input
            self.output = output
        }

        func cancelTimers() {
            deadlineWork?.cancel()
            deadlineWork = nil
            ending?.cancel()
            ending = nil
        }

        func closeInput() {
            if let input { try? input.close() }
            input = nil
        }

        func cancelReadSource() {
            readSource?.cancel()
            readSource = nil
        }
    }

    private static let lifetime: TimeInterval = 30
    /// A picture the worker has not answered by then fails, and the worker is ended.
    private static let deadline: TimeInterval = 120
    /// Signals that end a process because of something it did, not because it was asked to.
    private static let crashSignals: Set<Int32> = [SIGSEGV, SIGBUS, SIGILL, SIGABRT, SIGTRAP, SIGFPE, SIGSYS]
    /// State and stdout reads are serialized on `queue`; writes go through `writing`, so that a large picture never holds up answers.
    private let queue = DispatchQueue(label: "deck.ocr.worker", qos: .utility)
    private let writing = DispatchQueue(label: "deck.ocr.worker.write", qos: .utility)
    /// Currently accepting new requests.
    private var activeSession: WorkerSession?
    /// All live or draining worker sessions keyed by `ObjectIdentifier(process)` so stdout chunks never mix across workers.
    private var sessions: [ObjectIdentifier: WorkerSession] = [:]
    /// What each worker still has to answer, by request id.
    private var waiting: [UInt32: (worker: ObjectIdentifier, completion: @Sendable (Answer) -> Void)] = [:]
    private var nextID: UInt32 = 0

    func recognize(
        _ source: OCRRecognizer.Source, settings: OCRRecognizer.Settings,
        completion: @escaping @Sendable (Answer) -> Void
    ) {
        queue.async { [self] in
            guard let session = startIfNeeded(), let input = session.input else {
                completion(.unavailable)
                return
            }
            session.ending?.cancel()
            session.ending = nil
            nextID &+= 1
            let id = nextID
            let workerID = session.id
            waiting[id] = (workerID, completion)
            let frame = OCRWorkerMessage.encode(OCRWorkerMessage.Request(id: id, settings: settings, source: source))
            writing.async { [weak self] in
                do {
                    try input.write(contentsOf: frame)
                } catch {
                    guard let self else { return }
                    self.queue.async { self.finish(input, on: workerID) }
                }
            }
            if session.deadlineWork == nil {
                armDeadlineIfNeeded(for: session)
            }
        }
    }

    private func startIfNeeded() -> WorkerSession? {
        if let activeSession, activeSession.input != nil, activeSession.process.isRunning {
            return activeSession
        }
        // An update put in place while Deck runs would not understand this version, or not be a worker.
        guard LaunchedExecutable.isUnchanged, let executable = Bundle.main.executableURL else { return nil }
        let process = Process()
        process.executableURL = executable
        process.arguments = [OCRWorker.argument]
        process.qualityOfService = .utility
        let toWorker = Pipe()
        let fromWorker = Pipe()
        // A write after the worker has gone fails instead of raising SIGPIPE in Deck.
        _ = fcntl(toWorker.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let output = fromWorker.fileHandleForReading
        let outputFD = output.fileDescriptor
        let flags = fcntl(outputFD, F_GETFL)
        if flags >= 0 { _ = fcntl(outputFD, F_SETFL, flags | O_NONBLOCK) }
        process.standardInput = toWorker
        process.standardOutput = fromWorker
        process.standardError = FileHandle.nullDevice
        let workerID = ObjectIdentifier(process)
        process.terminationHandler = { [weak self] ended in
            guard let self else { return }
            self.queue.async { self.ended(ended) }
        }
        do {
            try process.run()
        } catch {
            try? output.close()
            return nil
        }
        let session = WorkerSession(process: process, input: toWorker.fileHandleForWriting, output: output)
        // Serialize stdout reads directly on `queue` so termination cleanup can never race with an in-flight read callback.
        let readSource = DispatchSource.makeReadSource(fileDescriptor: outputFD, queue: queue)
        readSource.setEventHandler { [weak self] in
            self?.drainOutput(of: workerID)
        }
        readSource.setCancelHandler {
            try? output.close()
        }
        session.readSource = readSource
        sessions[workerID] = session
        activeSession = session
        readSource.resume()
        return session
    }

    /// Reads all currently available bytes from `workerID`'s non-blocking stdout pipe on `queue`.
    private func drainOutput(of workerID: ObjectIdentifier) {
        guard let session = sessions[workerID] else { return }
        let fd = session.output.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                received(Data(buffer[..<count]), from: workerID)
            } else if count == 0 {
                session.cancelReadSource()
                return
            } else if errno == EINTR {
                continue
            } else {
                // EAGAIN / EWOULDBLOCK: pipe drained for now; any other error stops reading.
                if errno != EAGAIN && errno != EWOULDBLOCK {
                    session.cancelReadSource()
                }
                return
            }
        }
    }

    private func received(_ data: Data, from workerID: ObjectIdentifier) {
        guard !data.isEmpty, let session = sessions[workerID] else { return }
        session.frames.append(data)
        while let frame = session.frames.next() {
            guard let response = OCRWorkerMessage.decodeResponse(frame),
                  let entry = waiting[response.id], entry.worker == workerID else { continue }
            waiting.removeValue(forKey: response.id)
            entry.completion(.recognized(response.outcome))
        }
        // Reset the head-of-line deadline after each response so queued pictures do not eat into the next one's budget.
        armDeadlineIfNeeded(for: session)
        scheduleIdleShutdownIfNeeded(for: session)
    }

    private func scheduleIdleShutdownIfNeeded(for session: WorkerSession) {
        let workerID = session.id
        guard activeSession === session, !hasWaitingRequests(for: workerID), session.input != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, let current = self.sessions[workerID],
                  !self.hasWaitingRequests(for: workerID), let input = current.input else { return }
            self.finish(input, on: workerID)
        }
        session.ending?.cancel()
        session.ending = work
        queue.asyncAfter(deadline: .now() + Self.lifetime, execute: work)
    }

    private func hasWaitingRequests(for workerID: ObjectIdentifier) -> Bool {
        waiting.values.contains { $0.worker == workerID }
    }

    /// Arms a deadline for the oldest unanswered request on `session`.
    private func armDeadlineIfNeeded(for session: WorkerSession) {
        session.deadlineWork?.cancel()
        session.deadlineWork = nil
        let workerID = session.id
        guard let oldest = waiting.filter({ $0.value.worker == workerID }).min(by: { $0.key < $1.key }) else { return }
        // Capture only identifiers so cancelled timers never retain image Data or WorkerSession.
        let oldestID = oldest.key
        let work = DispatchWorkItem { [weak self] in
            self?.expire(oldestID, of: workerID)
        }
        session.deadlineWork = work
        queue.asyncAfter(deadline: .now() + Self.deadline, execute: work)
    }

    /// Settles the timed-out request immediately, detaches the worker, lets queued requests fall back, and terminates the worker.
    private func expire(_ id: UInt32, of workerID: ObjectIdentifier) {
        guard let entry = waiting[id], entry.worker == workerID, let session = sessions[workerID] else { return }
        waiting.removeValue(forKey: id)
        session.cancelTimers()
        if activeSession === session { activeSession = nil }
        session.closeInput()
        session.cancelReadSource()

        let remaining = waiting.filter { $0.value.worker == workerID }.sorted { $0.key < $1.key }
        for (otherID, _) in remaining { waiting.removeValue(forKey: otherID) }

        let process = session.process
        let pid = process.processIdentifier
        process.terminate()
        if pid > 0 {
            queue.asyncAfter(deadline: .now() + 1) {
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }

        entry.completion(.failed)
        for (_, other) in remaining {
            other.completion(.unavailable)
        }
    }

    /// Closing the worker's input ends it once it has answered everything.
    private func finish(_ handle: FileHandle, on workerID: ObjectIdentifier) {
        guard let session = sessions[workerID], session.input === handle else { return }
        session.closeInput()
        if activeSession === session { activeSession = nil }
    }

    private func ended(_ ended: Process) {
        let workerID = ObjectIdentifier(ended)
        if let session = sessions[workerID] {
            // Since stdout reads are serialized on `queue`, draining here sees every complete response written before exit.
            if session.readSource != nil {
                drainOutput(of: workerID)
            }
            session.cancelTimers()
            session.closeInput()
            session.cancelReadSource()
            if activeSession === session { activeSession = nil }
            sessions.removeValue(forKey: workerID)
        }
        let crashed = ended.terminationReason == .uncaughtSignal && Self.crashSignals.contains(ended.terminationStatus)
        // The worker reads one picture after another, so the oldest remaining unanswered one is the one it crashed on.
        let unanswered = waiting.filter { $0.value.worker == workerID }.sorted { $0.key < $1.key }
        for (id, _) in unanswered { waiting.removeValue(forKey: id) }
        for (index, entry) in unanswered.enumerated() {
            entry.value.completion(crashed && index == 0 ? .failed : .unavailable)
        }
    }
}
