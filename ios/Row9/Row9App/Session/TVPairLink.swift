import Foundation
import Network

/// A short, foreground-only Bonjour rendezvous. The only request is a sealed offer;
/// the reply proves that the display which created the code decrypted it.
enum TVPairLink {
    static let service = "_row9-tv._tcp"

    private static var parameters: NWParameters {
        let parameters = NWParameters.tcp
        parameters.prohibitedInterfaceTypes = [.cellular]
        return parameters
    }

    static func send(_ offer: TVLoginOffer, to code: TVPairCode) async throws {
        try offer.validate()
        let (packet, receipt) = try code.seal(offer)
        guard packet.count <= 4096 else { throw TVPairError.invalid }
        let endpoint = NWEndpoint.service(name: code.serviceName, type: service, domain: "local.", interface: nil)
        let link = NWConnection(to: endpoint, using: parameters)
        let data = Data([UInt8(packet.count >> 8), UInt8(packet.count & 255)]) + packet
        try await connected(link, seconds: 10) {
            try await write(data, to: link)
            guard try await read(16, from: link) == receipt else { throw TVPairError.invalid }
        }
    }

    static func receive(_ invitation: TVPairInvitation,
                        ready: @escaping @MainActor @Sendable () -> Void) async throws -> TVLoginOffer {
        guard !invitation.code.isExpired else { throw TVPairError.expired }
        let listener = try NWListener(using: parameters)
        var advertisement = NWListener.Service(name: invitation.code.serviceName, type: service)
        advertisement.noAutoRename = true
        listener.service = advertisement
        let (incoming, stream) = AsyncThrowingStream<NWConnection, Error>.makeStream(bufferingPolicy: .bufferingOldest(3))
        listener.stateUpdateHandler = { state in
            switch state {
            case .waiting(.dns(-65570)), .failed(.dns(-65570)): stream.finish(throwing: TVPairError.permission)
            case .waiting, .failed: stream.finish(throwing: TVPairError.connection)
            case .cancelled: stream.finish()
            default: break
            }
        }
        listener.serviceRegistrationUpdateHandler = { change in
            if case .add = change { Task { @MainActor in ready() } }
        }
        listener.newConnectionHandler = { connection in
            guard case .enqueued = stream.yield(connection) else { connection.cancel(); return }
        }
        listener.start(queue: .main)
        let timer = Task {
            try await Task.sleep(for: .seconds(max(0, invitation.code.expiresAt.timeIntervalSinceNow)))
            stream.finish(throwing: TVPairError.expired)
        }
        defer {
            timer.cancel()
            stream.finish()
            listener.cancel()
        }
        for try await link in incoming {
            try Task.checkCancellation()
            guard !invitation.code.isExpired else { throw TVPairError.expired }
            do {
                return try await connected(link, seconds: 4) {
                    let size = try await read(2, from: link).reduce(0) { ($0 << 8) | Int($1) }
                    guard (49...4096).contains(size) else { throw TVPairError.invalid }
                    let (offer, receipt) = try invitation.open(try await read(size, from: link))
                    try await write(receipt, to: link)
                    return offer
                }
            } catch {
                // An unrelated local client must not invalidate the invitation.
                try Task.checkCancellation()
                if invitation.code.isExpired { throw TVPairError.expired }
            }
        }
        throw CancellationError()
    }

    private static func connected<T: Sendable>(_ link: NWConnection, seconds: Int,
                                               operation: () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        link.start(queue: .main)
        let timeout = Task {
            try await Task.sleep(for: .seconds(seconds))
            link.cancel()
        }
        defer { timeout.cancel(); link.cancel() }
        return try await withTaskCancellationHandler {
            do { return try await operation() }
            catch let error as TVPairError { throw error }
            catch { throw TVPairError.connection }
        } onCancel: { link.cancel() }
    }

    private static func read(_ size: Int, from link: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { resume in
            link.receive(minimumIncompleteLength: size, maximumLength: size) { data, _, _, _ in
                if let data, data.count == size { resume.resume(returning: data) }
                else { resume.resume(throwing: TVPairError.connection) }
            }
        }
    }

    private static func write(_ data: Data, to link: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (resume: CheckedContinuation<Void, Error>) in
            link.send(content: data, completion: .contentProcessed { error in
                if let error { resume.resume(throwing: error) }
                else { resume.resume() }
            })
        }
    }
}
