import SwiftUI
import BloomCore

/// Under a turn that hit the allowance: carry the chat on with another login that has room.
/// See `AccountSwitch`.
struct AccountSwitchMenu: View {
    var transcript: TranscriptModel
    /// The window the failed turn named, which may only apply to some models.
    var hitWindow: String?

    var body: some View {
        Menu("Continue on another account") {
            if let candidates = transcript.accountSwitchCandidates(hitWindow: hitWindow) {
                if candidates.isEmpty {
                    Text("No other account is signed in. Add one in Settings > Agents.")
                } else {
                    Section(AccountSwitch.note(stoppingCommands: transcript.commandsStoppedByAccountSwitch)) {
                        ForEach(candidates) { candidate in
                            Button(candidate.summary) {
                                Task { await transcript.switchAccount(to: candidate) }
                            }
                            .disabled(candidate.isSpent)
                        }
                    }
                }
            } else {
                Text("Reading the accounts…")
            }
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .disabled(transcript.isSwitchingAccount)
        .help(AccountSwitch.cacheNote)
        .font(Typo.caption)
        .task { await transcript.prepareAccountSwitch() }
    }
}
