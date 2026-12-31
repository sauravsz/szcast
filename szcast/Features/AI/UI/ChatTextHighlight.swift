import SwiftUI

extension EnvironmentValues {
    /// A reply's source numbers by URL key; empty everywhere but a finished reply with sources.
    @Entry var chatCitations: [String: Int] = [:]
    @Entry var chatExpandsReasoning = false
    @Entry var chatTypography = ChatTypography()
}
