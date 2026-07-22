import Foundation
import MongoCore

#if canImport(Darwin)
import Darwin
#endif

/// A DNS + TCP probe that runs *before* MongoKitten sees the URI.
///
/// CONN-5 needs four distinct failure messages, but MongoKitten collapses every connect failure
/// into `MongoError(.cannotConnect, reason: .noAvailableHosts)` and ignores `connectTimeoutMS`
/// entirely — a black-holed address hangs for the OS default (about 75 s on macOS). This probe
/// answers "DNS, refused, or timed out?" itself, with a deadline Kalaki controls.
enum MongoReachabilityProbe {

    /// Outcome for a single host.
    enum Outcome: Equatable {
        case reachable(milliseconds: Double)
        case failed(KalakiError)
    }

    /// Resolves and TCP-connects to `host:port`, giving up after `timeoutMS`.
    ///
    /// Runs the blocking POSIX calls on a background queue so the calling actor stays free.
    static func probe(host: String, port: Int, timeoutMS: Int) async -> Outcome {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: blockingProbe(host: host, port: port, timeoutMS: timeoutMS))
            }
        }
    }

    /// Probes every host in `settings`, succeeding as soon as one answers (CONN-5 reports the
    /// first reachable member; a replica set only needs one seed).
    static func probe(settings: ConnectionSettings, timeoutMS: Int) async -> Outcome {
        guard !settings.hosts.isEmpty else {
            return .failed(.network("The connection string lists no hosts."))
        }
        // An SRV URI resolves to different hostnames entirely; leave that to the driver.
        guard !settings.isSRV else { return .reachable(milliseconds: 0) }

        var lastFailure: KalakiError = .network("No host could be reached.")
        for host in settings.hosts {
            switch await probe(host: host.hostname, port: host.port, timeoutMS: timeoutMS) {
            case .reachable(let milliseconds):
                return .reachable(milliseconds: milliseconds)
            case .failed(let error):
                lastFailure = error
            }
        }
        return .failed(lastFailure)
    }

    // MARK: - Blocking implementation

    private static func blockingProbe(host: String, port: Int, timeoutMS: Int) -> Outcome {
        let start = DispatchTime.now().uptimeNanoseconds

        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP

        var resolved: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &resolved)
        guard status == 0, let list = resolved else {
            let reason = String(cString: gai_strerror(status))
            return .failed(.network("Cannot resolve '\(host)': \(reason)."))
        }
        defer { freeaddrinfo(list) }

        var lastError: KalakiError = .network("No address for '\(host)' accepted a connection.")
        var candidate: UnsafeMutablePointer<addrinfo>? = list
        while let address = candidate {
            switch connectOnce(address.pointee, timeoutMS: timeoutMS) {
            case nil:
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                return .reachable(milliseconds: elapsed)
            case .some(let error):
                lastError = error
            }
            candidate = address.pointee.ai_next
        }
        return .failed(lastError)
    }

    /// Returns `nil` on success, or the classified failure.
    private static func connectOnce(_ address: addrinfo, timeoutMS: Int) -> KalakiError? {
        let descriptor = socket(address.ai_family, address.ai_socktype, address.ai_protocol)
        guard descriptor >= 0 else {
            return MongoErrorClassifier.fromPOSIX(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(descriptor) }

        let flags = fcntl(descriptor, F_GETFL, 0)
        _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)

        let result = connect(descriptor, address.ai_addr, address.ai_addrlen)
        if result == 0 { return nil }
        guard errno == EINPROGRESS else {
            return MongoErrorClassifier.fromPOSIX(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var descriptors = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        let ready = withUnsafeMutablePointer(to: &descriptors) { pointer in
            poll(pointer, 1, Int32(timeoutMS))
        }
        if ready == 0 { return .timeout }
        if ready < 0 { return MongoErrorClassifier.fromPOSIX(POSIXErrorCode(rawValue: errno) ?? .EIO) }

        var socketError: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &socketError, &length) == 0 else {
            return MongoErrorClassifier.fromPOSIX(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if socketError != 0 {
            return MongoErrorClassifier.fromPOSIX(POSIXErrorCode(rawValue: socketError) ?? .EIO)
        }
        return nil
    }
}
