// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

@MainActor
final class DiagnosticsUploadService {
    static let shared = DiagnosticsUploadService()

    private static let file = URL.applicationSupportDirectory.appending(path: "Deck/Diagnostics/analytics.json")
    private static let transport = DiagnosticsTransport(endpoint: URL(string: "https://deck-diagnostics-ingest.deckclip.app/v2/report")!)
    private static let token = [
        ProcessInfo.processInfo.environment["DECK_DIAGNOSTICS_UPLOAD_TOKEN"],
        Bundle.main.object(forInfoDictionaryKey: "DeckDiagnosticsUploadToken") as? String
    ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }

    static var isConfigured: Bool { token != nil }

    private var dailyTimer: Timer?
    private var pressure: DispatchSourceMemoryPressure?
    private var observers: [NSObjectProtocol] = []
    private var upload: Task<Void, Never>?

    private init() {}

    func setEnabled(_ enabled: Bool) {
        DeckUserDefaults.diagnosticsUploadEnabled = enabled
        if enabled {
            start()
        } else {
            stop(discard: true)
        }
    }

    static var environment: DiagnosticsReport.Environment? {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return nil }

        #if arch(arm64)
        let architecture = DiagnosticsReport.Environment.Architecture.arm64
        #elseif arch(x86_64)
        let architecture = DiagnosticsReport.Environment.Architecture.x86_64
        #endif
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return DiagnosticsReport.Environment(
            appVersion: version, appBuild: build, osVersion: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            architecture: architecture,
            access: .init(
                accessibility: PastePermission.current,
                inputMonitoring: CGPreflightListenEventAccess(),
                historyEncryption: DeckUserDefaults.securityModeEnabled
            )
        )
    }

    func prepareRecorder() {
        guard Diagnostics.current == nil, Self.isConfigured, let clientId = DeckUserDefaults.diagnosticsClientId,
              let environment = Self.environment else { return }
        Diagnostics.current = Diagnostics(file: Self.file, clientId: clientId, environment: environment)
    }

    func start() {
        prepareRecorder()
        guard upload == nil, let recorder = Diagnostics.current, let token = Self.token else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                if let pressure = self?.pressure { recorder.observe(pressure: pressure.data) }
            }
        }
        pressure = source
        source.resume()
        observers = [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     .deckSecurityModeDidChange].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { recorder.observe(environment: Self.environment) }
            }
        }
        // Each trigger reads all due periods. Keep one wakeup if the previous upload is still in flight.
        let (requests, trigger) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        schedule(trigger)
        trigger.yield()
        upload = Task {
            for await _ in requests {
                guard !Task.isCancelled, Diagnostics.current === recorder else { return }
                await sendCompletedPeriods(recorder, token: token)
            }
        }
    }

    func stop(discard: Bool) {
        let recorder = Diagnostics.current
        Diagnostics.current = nil
        dailyTimer?.invalidate()
        dailyTimer = nil
        upload?.cancel()
        upload = nil
        pressure?.cancel()
        pressure = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        if let recorder {
            recorder.close(discard: discard)
        } else if discard {
            try? FileManager.default.removeItem(at: Self.file)
        }
    }

    private func schedule(_ trigger: AsyncStream<Void>.Continuation) {
        let next = DiagnosticsArchive.nextUpload(after: Date())
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.schedule(trigger)
                Diagnostics.current?.observe(environment: Self.environment)
                trigger.yield()
            }
        }
        dailyTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func sendCompletedPeriods(_ recorder: Diagnostics, token: String) async {
        for report in await recorder.ready() {
            guard !Task.isCancelled, DeckUserDefaults.diagnosticsClientId == report.clientId else { return }
            do {
                let result = try await Self.transport.send(report, token: token)
                guard !Task.isCancelled, Diagnostics.current === recorder else { return }
                switch result {
                case .accepted:
                    recorder.acknowledge(report.reportId)
                case .rejected(let status):
                    await log.warn("Analytics report rejected", code: status)
                }
            } catch {
                if !Task.isCancelled { await log.warn("Analytics upload failed", code: (error as NSError).code) }
                return
            }
        }
    }
}
