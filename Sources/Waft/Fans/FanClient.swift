import Foundation
import WaftCore

/// Talks to the root helper. launchd starts the helper on the first message.
actor FanClient {
    private var connection: NSXPCConnection?

    /// Nil means the helper couldn't be reached.
    func setSpeeds(_ rpm: [Double]) async -> FanControlState? {
        if let state = await send({ $0.setSpeeds(rpm, reply: $1) }) { return state }
        // The helper may have been on its way out. launchd starts a new one for the second try.
        return await send { $0.setSpeeds(rpm, reply: $1) }
    }

    func release() async {
        guard connection != nil else { return }
        _ = await send { $0.returnToSystem(reply: $1) }
    }

    /// Starts the helper ahead of the first click, which would otherwise wait for it to launch.
    func wake() async { _ = await send { $0.status(reply: $1) } }

    /// With no connection and no fans to hold, the helper exits by itself.
    func disconnect() {
        connection?.invalidate()
        connection = nil
    }

    private func send(_ message: (FanHelperProtocol, @escaping @Sendable (Data) -> Void) -> Void) async -> FanControlState? {
        let connection = connection ?? makeConnection()
        self.connection = connection
        let state: FanControlState? = await withCheckedContinuation { continuation in
            // XPC calls exactly one of these two.
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in continuation.resume(returning: nil) }
            guard let helper = proxy as? FanHelperProtocol else { return continuation.resume(returning: nil) }
            message(helper) { continuation.resume(returning: HelperReply(data: $0)?.state) }
        }
        if state == nil {
            connection.invalidate()
            self.connection = nil
        }
        return state
    }

    private func makeConnection() -> NSXPCConnection {
        let connection = NSXPCConnection(machServiceName: HelperInfo.label, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: FanHelperProtocol.self)
        connection.activate()
        return connection
    }
}
