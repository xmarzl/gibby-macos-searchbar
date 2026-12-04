import Foundation
import os

/// Ergebnis eines Skriptlaufs.
public struct WorkflowRun: Sendable {
    public enum Status: Sendable, Equatable { case ok, failed, timedOut, tooLarge, cancelled }

    public let status: Status
    /// stdout ohne abschließende Zeilenumbrüche.
    public let output: String
    /// stderr, gekürzt, ohne Rand-Leerraum.
    public let error: String
    public let exitCode: Int32

    public init(status: Status, output: String, error: String, exitCode: Int32) {
        self.status = status
        self.output = output
        self.error = error
        self.exitCode = exitCode
    }

    /// Text für die Statuszeile, nil bei Erfolg.
    public func failureText(_ w: Workflow) -> String? {
        switch status {
        case .ok, .cancelled: return nil
        case .timedOut: return L10n.t("item.workflow.timeout", ["name": w.name, "seconds": String(w.timeout)])
        case .tooLarge: return L10n.t("item.workflow.tooLarge", ["name": w.name])
        case .failed:
            let detail = error.isEmpty ? L10n.t("item.workflow.exit", ["code": String(exitCode)]) : error
            return w.name + ": " + detail
        }
    }
}

/// Führt ein Workflow-Skript aus. Blockiert, also nie auf dem Hauptthread aufrufen.
/// Argument nur als argv (`$1`, `argv`, `sys.argv[1]`) und in `GIBBY_QUERY`, nie im Skripttext.
public enum WorkflowRunner {
    public static let maxOutput = 1 << 20
    static let maxError = 64 * 1024

    /// Interpreter mit Skriptdatei `<folder>/script`, Arbeitsordner `folder`, stdin leer.
    /// Zeitlimit, Abbruch oder mehr als `maxOutput` Bytes stdout (Standard 1 MB) beenden die ganze Prozessgruppe.
    /// `argument`: aufgelöste Eingabe (Text nach dem Keyword, Zwischenablage oder Markierung, siehe `Workflow.input`).
    public static func run(_ w: Workflow, argument: String?, in folder: URL, maxOutput: Int = maxOutput,
                           isCancelled: @escaping @Sendable () -> Bool = { false }) -> WorkflowRun {
        let (exe, pre) = w.language.command
        let arg = w.scriptArgument(argument)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = pre + [folder.appendingPathComponent("script").path] + (arg.map { [$0] } ?? [])
        var env = ProcessInfo.processInfo.environment
        env["GIBBY_QUERY"] = arg ?? ""
        p.environment = env
        p.currentDirectoryURL = folder
        p.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let outBuf = Buffer(limit: maxOutput), errBuf = Buffer(limit: maxError)
        let pipes = [(out, outBuf), (err, errBuf)]
        for (pipe, buf) in pipes {
            pipe.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil; buf.finish() } else { buf.append(d) }
            }
        }
        /// Lesen beenden und Pipes schließen (auch wenn ein Hintergrundprozess sie noch offen hält).
        func closePipes() {
            for (pipe, _) in pipes {
                pipe.fileHandleForReading.readabilityHandler = nil
                try? pipe.fileHandleForReading.close()
            }
        }
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        do {
            try p.run()
        } catch {
            closePipes()
            return WorkflowRun(status: .failed, output: "", error: error.localizedDescription, exitCode: -1)
        }
        let deadline = Date().addingTimeInterval(TimeInterval(w.timeout))
        var status = WorkflowRun.Status.ok
        while exited.wait(timeout: .now() + 0.05) == .timedOut {
            if isCancelled() { status = .cancelled } else if outBuf.overflow { status = .tooLarge }
            else if Date() >= deadline { status = .timedOut }
            guard status == .ok else { break }
        }
        // Process legt eine eigene Prozessgruppe an: Kindprozesse (z. B. `sleep 3 &`) enden mit, auch nach normalem Ende.
        let pid = p.processIdentifier
        if status != .ok {
            if kill(-pid, SIGKILL) != 0 { kill(pid, SIGKILL) }
            exited.wait()
        } else {
            kill(-pid, SIGKILL)
        }
        // Ein Prozess außerhalb der Gruppe könnte die Pipe offen halten: höchstens 1 s auf das Ende warten, dann schließen.
        let eofDeadline = Date().addingTimeInterval(1)
        while !(outBuf.finished && errBuf.finished), Date() < eofDeadline { usleep(10_000) }
        closePipes()
        if status == .ok, outBuf.overflow { status = .tooLarge }
        if status == .ok, p.terminationReason != .exit || p.terminationStatus != 0 { status = .failed }
        var output = String(decoding: outBuf.data, as: UTF8.self)
        while output.hasSuffix("\n") || output.hasSuffix("\r") { output.removeLast() }
        let error = String(String(decoding: errBuf.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        return WorkflowRun(status: status, output: status == .ok ? output : "", error: error, exitCode: p.terminationStatus)
    }

    /// Gesammelte Bytes bis `limit`; danach nur noch `overflow`. `finished`: Pipe am Ende.
    final class Buffer: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock(initialState: (data: Data(), overflow: false, finished: false))
        private let limit: Int

        init(limit: Int) { self.limit = limit }

        func append(_ d: Data) {
            lock.withLock { s in
                guard !s.overflow else { return }
                if s.data.count + d.count > limit { s.overflow = true } else { s.data.append(d) }
            }
        }

        func finish() { lock.withLock { $0.finished = true } }

        var finished: Bool { lock.withLock { $0.finished } }
        var data: Data { lock.withLock { $0.data } }
        var overflow: Bool { lock.withLock { $0.overflow } }
    }
}
