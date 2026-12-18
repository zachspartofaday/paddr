import Foundation
import PaddrCore

/// Pure helpers for building conflict-recovery exports and classifying storage errors.
enum ProfileConflictRecovery {
    static func menuFailure(
        for error: Error,
        fallback: (_ diagnostic: String) -> MenuFailure
    ) -> MenuFailure {
        if case let PaddrError.configurationConflict(message) = error {
            return .configurationConflict(diagnostic: message)
        }
        return fallback(String(describing: error))
    }

    /// Produces a standalone canonical profile document capturing the user's current draft
    /// without mutating or overwriting the shared profile store.
    static func draftExportDocument(
        from baseDocument: ConfigurationProfileDocument,
        activeProfileID: ConfigurationProfileID,
        draft: PaddrConfiguration
    ) throws -> ConfigurationProfileDocument {
        let validated = try draft.validated()
        var document = baseDocument
        if activeProfileID == .default {
            if validated != .default {
                var candidate = "Draft export"
                var suffix = 2
                while document.profile(matching: candidate) != nil {
                    candidate = "Draft export \(suffix)"
                    suffix += 1
                }
                let exported = try document.createProfile(named: candidate, configuration: validated)
                document.activeProfileID = exported.id
            }
        } else {
            try document.replaceConfiguration(for: activeProfileID, with: validated)
        }
        return try document.validated()
    }
}
