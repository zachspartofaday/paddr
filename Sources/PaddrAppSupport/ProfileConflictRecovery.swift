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

    /// Rejects export destinations that resolve to the shared profile store (including
    /// symlinks, relative path aliases, case-insensitive filesystem aliases, and hard links)
    /// so conflict recovery never overwrites an externally modified store.
    static func validateExportDestination(
        _ destination: URL,
        sharedStoreURL: URL
    ) throws {
        let canonicalDestination = canonicalFileURL(destination)
        let canonicalShared = canonicalFileURL(sharedStoreURL)

        let samePath: Bool
        if canonicalDestination.path == canonicalShared.path {
            samePath = true
        } else if !isCaseSensitiveVolume(at: canonicalShared.deletingLastPathComponent()),
                  canonicalDestination.path.caseInsensitiveCompare(canonicalShared.path) == .orderedSame {
            samePath = true
        } else {
            samePath = false
        }

        let sameFileResource: Bool
        if let destinationID = fileResourceIdentifier(for: canonicalDestination),
           let sharedID = fileResourceIdentifier(for: canonicalShared) {
            sameFileResource = destinationID.isEqual(sharedID)
        } else {
            sameFileResource = false
        }

        if samePath || sameFileResource {
            throw PaddrError.configurationConflict(
                "Choose a different file than the shared profiles store so external changes are not overwritten."
            )
        }
    }

    private static func canonicalFileURL(_ url: URL) -> URL {
        let standardized = url.standardizedFileURL
        let fileManager = FileManager.default
        if let target = try? fileManager.destinationOfSymbolicLink(atPath: standardized.path) {
            let resolvedParent = standardized.deletingLastPathComponent()
                .resolvingSymlinksInPath()
                .standardizedFileURL
            let targetURL = URL(fileURLWithPath: target, relativeTo: resolvedParent).standardizedFileURL
            return targetURL.resolvingSymlinksInPath().standardizedFileURL
        }
        let resolvedFull = standardized.resolvingSymlinksInPath().standardizedFileURL
        if resolvedFull.path != standardized.path {
            return resolvedFull
        }
        let resolvedParent = standardized.deletingLastPathComponent()
            .resolvingSymlinksInPath()
            .standardizedFileURL
        return resolvedParent.appendingPathComponent(standardized.lastPathComponent)
    }

    private static func isCaseSensitiveVolume(at directoryURL: URL) -> Bool {
        var current = directoryURL.standardizedFileURL
        while current.path != "/" && !FileManager.default.fileExists(atPath: current.path) {
            current = current.deletingLastPathComponent()
        }
        let values = try? current.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        return values?.volumeSupportsCaseSensitiveNames ?? false
    }

    private static func fileResourceIdentifier(for url: URL) -> NSObject? {
        let values = try? url.resourceValues(forKeys: [.fileResourceIdentifierKey])
        return values?.fileResourceIdentifier as? NSObject
    }
}
