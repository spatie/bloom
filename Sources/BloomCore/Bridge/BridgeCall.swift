import Foundation

/// Whether anybody is still waiting for the tool call being answered.
///
/// A tool that does one thing has no use for it: by the time it could ask, the thing is done. A
/// `browser_batch` can spend most of a minute acting in a page, and a person who presses Stop has
/// to be able to stop it. Stop ends the agent's process, which closes its connection, and an agent
/// interrupted without ending withdraws the call with `notifications/cancelled`. Both arrive at
/// the socket while the call is still running, which is why this is asked of the connection.
///
/// Task-local rather than an argument of `BridgeToolHandling`, which fifty handlers implement and
/// one needs. Not task cancellation either: that would reach into every handler that sleeps, and
/// several of them must finish what they have started.
public enum BridgeCall {
    @TaskLocal public static var isWanted: @Sendable () -> Bool = { true }

    /// The request a line withdraws, or nil when it is any other line.
    static func withdrawn(by line: String) -> JSONValue? {
        // Looked for before anything is parsed, because every line of the bridge passes here.
        guard line.contains(cancellation), let notice = MCPRequest.decode(line),
              notice.method == cancellation else { return nil }
        return notice.param("requestId")
    }

    private static let cancellation = "notifications/cancelled"
}
