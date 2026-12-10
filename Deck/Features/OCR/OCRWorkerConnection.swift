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

    private static let lifetime: TimeInterval = 30
    /// A picture the worker has not answered by then fails, and the worker is ended.
    private static let deadline: TimeInterval = 120
    /// Signals that end a process because of something it did, not because it was asked to.
    private static let crashSignals: Set<Int32> = [SIGSEGV, SIGBUS, SIGILL, SIGABRT, SIGTRAP, SIGFPE, SIGSYS]
    /// State lives on `queue`; writes go through `writing`, so that a large picture never holds up answers.
    private let queue = DispatchQueue(label: "deck.ocr.worker", qos: .utility)
    private let writing = DispatchQueue(label: "deck.ocr.worker.write", qos: .utility)
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var frames = OCRWorkerMessage.Frames()
    /// What each worker still has to answer, by the worker that was asked.
    private var waiting: [UInt32: (worker: ObjectIdentifier, completion: @Sendable (Answer) -> Void)] = [:]
    /// Workers that were ended because they did not answer in time.
    private var abandoned: Set<ObjectIdentifier> = []
    private var nextID: UInt32 = 0
    private var ending: DispatchWorkItem?
    private var deadlineWork: DispatchWorkItem?

    func recognize(
        _ source: OCRRecognizer.Source, settings: OCRRecognizer.Settings,
        completion: @escaping @Sendable (Answer) -> Void
    ) {
        queue.async { [self] in
            ending?.cancel()
            ending = nil
            guard let input = startIfNeeded(), let worker = process else {
                completion(.unavailable)
                return
            }
            nextID &+= 1
            let id = nextID
            let workerID = ObjectIdentifier(worker)
            waiting[id] = (workerID, completion)
            let frame = OCRWorkerMessage.encode(OCRWorkerMessage.Request(id: id, settings: settings, source: source))
            writing.async { [weak self] in
                do {
                    try input.write(contentsOf: frame)
                } catch {
                    guard let self else { return }
                    self.queue.async { self.finish(input) }
                }
            }
            if deadlineWork == nil {
                armDeadlineIfNeeded()
            }
        }
    }

    private func startIfNeeded() -> FileHandle? {
        if let input, process?.isRunning == true { return input }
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
        process.standardInput = toWorker
        process.standardOutput = fromWorker
        process.standardError = FileHandle.nullDevice
        let output = fromWorker.fileHandleForReading
        output.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            guard let self else { return }
            self.queue.async { self.received(data) }
        }
        process.terminationHandler = { [weak self] ended in
            guard let self else { return }
            self.queue.async { self.ended(ended) }
        }
        do {
            try process.run()
        } catch {
            output.readabilityHandler = nil
            return nil
        }
        self.process = process
        self.input = toWorker.fileHandleForWriting
        self.output = output
        frames = OCRWorkerMessage.Frames()
        return self.input
    }

    private func received(_ data: Data) {
        guard !data.isEmpty else { return }
        frames.append(data)
        while let frame = frames.next() {
            guard let response = OCRWorkerMessage.decodeResponse(frame),
                  let entry = waiting.removeValue(forKey: response.id) else { continue }
            entry.completion(.recognized(response.outcome))
        }
        // Reset the head-of-line deadline after each response so queued pictures do not eat into the next one's budget.
        armDeadlineIfNeeded()
        if waiting.isEmpty, process != nil {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.waiting.isEmpty, let input = self.input else { return }
                self.finish(input)
            }
            ending?.cancel()
            ending = work
            queue.asyncAfter(deadline: .now() + Self.lifetime, execute: work)
        }
    }

    /// Arms a deadline for the oldest unanswered request on the active worker.
    private func armDeadlineIfNeeded() {
        deadlineWork?.cancel()
        deadlineWork = nil
        guard let process else { return }
        let workerID = ObjectIdentifier(process)
        guard let oldest = waiting.filter({ $0.value.worker == workerID }).min(by: { $0.key < $1.key }) else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.expire(oldest.key, of: workerID)
        }
        deadlineWork = work
        queue.asyncAfter(deadline: .now() + Self.deadline, execute: work)
    }

    /// Ends a worker that has not answered `id` in time.
    private func expire(_ id: UInt32, of worker: ObjectIdentifier) {
        guard waiting[id]?.worker == worker, let process, ObjectIdentifier(process) == worker else { return }
        abandoned.insert(worker)
        process.terminate()
    }

    /// Closing the worker's input ends it once it has answered everything.
    private func finish(_ handle: FileHandle) {
        guard handle === input else { return }
        try? handle.close()
        input = nil
    }

    private func ended(_ ended: Process) {
        let worker = ObjectIdentifier(ended)
        let failing = abandoned.remove(worker) != nil
            || (ended.terminationReason == .uncaughtSignal && Self.crashSignals.contains(ended.terminationStatus))
        // The worker reads one picture after another, so the oldest unanswered one is the one it was on.
        let unanswered = waiting.filter { $0.value.worker == worker }.sorted { $0.key < $1.key }
        for (id, _) in unanswered { waiting.removeValue(forKey: id) }
        if ended === process {
            process = nil
            if let input { try? input.close() }
            input = nil
            output?.readabilityHandler = nil
            output = nil
            ending?.cancel()
            ending = nil
            deadlineWork?.cancel()
            deadlineWork = nil
        }
        for (index, entry) in unanswered.enumerated() {
            entry.value.completion(failing && index == 0 ? .failed : .unavailable)
        }
    }
}
