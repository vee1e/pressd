import Darwin
import Foundation

enum LogLevel: String {
    case info = "INFO"
    case warn = "WARN"
    case error = "ERROR"
    case debug = "DEBUG"
}

final class Logger {
    static let shared = Logger()

    let logFileURL: URL
    private let lock = NSLock()
    private var fileDescriptor: Int32 = -1
    private var stdoutMatchesLogFile: Bool = false
    private var stdoutIsTTY: Bool = false
    private var debugEnabledStorage: Bool = false

    var debugEnabled: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return debugEnabledStorage
        }
        set {
            lock.lock()
            debugEnabledStorage = newValue
            lock.unlock()
        }
    }

    init(logFileURL: URL? = nil) {
        if let custom = logFileURL {
            self.logFileURL = custom
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            self.logFileURL = home
                .appendingPathComponent("Library/Logs", isDirectory: true)
                .appendingPathComponent("pressd.log", isDirectory: false)
        }

        setvbuf(stdout, nil, _IOLBF, 0)
        setvbuf(stderr, nil, _IOLBF, 0)
        self.stdoutIsTTY = (isatty(STDOUT_FILENO) != 0)
        openLogFileIfNeeded()
    }

    deinit {
        if fileDescriptor >= 0 {
            Darwin.close(fileDescriptor)
        }
    }

    private func openLogFileIfNeeded() {
        let dirURL = logFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let fd = Darwin.open(
            logFileURL.path,
            O_WRONLY | O_CREAT | O_APPEND,
            S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH
        )

        var stdoutStat = Darwin.stat()
        var fileStat = Darwin.stat()
        if fd >= 0,
           Darwin.fstat(STDOUT_FILENO, &stdoutStat) == 0,
           Darwin.fstat(fd, &fileStat) == 0,
           stdoutStat.st_dev == fileStat.st_dev,
           stdoutStat.st_ino == fileStat.st_ino {
            // LaunchAgent already redirected StandardOutPath to ~/Library/Logs/pressd.log.
            // Ensure O_APPEND on STDOUT_FILENO and close our duplicate fd so lines never double-print.
            let currentFlags = Darwin.fcntl(STDOUT_FILENO, F_GETFL)
            if currentFlags >= 0 {
                _ = Darwin.fcntl(STDOUT_FILENO, F_SETFL, currentFlags | O_APPEND)
            }
            stdoutMatchesLogFile = true
            Darwin.close(fd)
            fileDescriptor = -1
        } else {
            fileDescriptor = fd
        }
    }

    func info(_ message: @autoclosure () -> String) {
        log(.info, message())
    }

    func warn(_ message: @autoclosure () -> String) {
        log(.warn, message())
    }

    func error(_ message: @autoclosure () -> String) {
        log(.error, message())
    }

    func debug(_ message: @autoclosure () -> String) {
        guard debugEnabled else { return }
        log(.debug, message())
    }

    func log(_ level: LogLevel, _ message: String) {
        var line = "\(Self.timestampString()) [\(level.rawValue)] \(message)\n"
        lock.lock()
        defer { lock.unlock() }

        line.withUTF8 { buffer in
            guard let base = buffer.baseAddress, buffer.count > 0 else { return }
            if stdoutMatchesLogFile {
                Self.writeAll(fd: STDOUT_FILENO, base: base, count: buffer.count)
            } else {
                if fileDescriptor < 0 {
                    openLogFileIfNeeded()
                }
                if fileDescriptor >= 0 {
                    Self.writeAll(fd: fileDescriptor, base: base, count: buffer.count)
                }
                if stdoutIsTTY {
                    Self.writeAll(fd: STDOUT_FILENO, base: base, count: buffer.count)
                }
            }
        }
    }

    private static func writeAll(fd: Int32, base: UnsafePointer<UInt8>, count: Int) {
        var offset = 0
        while offset < count {
            let written = Darwin.write(fd, base.advanced(by: offset), count - offset)
            if written > 0 {
                offset += written
            } else if written < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
    }

    private static func timestampString() -> String {
        var tv = timeval()
        gettimeofday(&tv, nil)
        var sec = tv.tv_sec
        var tmVal = tm()
        localtime_r(&sec, &tmVal)
        let millis = Int(tv.tv_usec / 1000)
        return String(
            format: "%04d-%02d-%02d %02d:%02d:%02d.%03d",
            Int(tmVal.tm_year) + 1900,
            Int(tmVal.tm_mon) + 1,
            Int(tmVal.tm_mday),
            Int(tmVal.tm_hour),
            Int(tmVal.tm_min),
            Int(tmVal.tm_sec),
            millis
        )
    }
}
