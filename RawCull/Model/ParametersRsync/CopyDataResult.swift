//
//  CopyDataResult.swift
//  RawCull
//

import Foundation

struct CopyDataResult {
    let output: [String]?
    let viewOutput: [RsyncOutputData]?
    let outcome: CopyOutcome
    let operation: CopyOperation
    /// Why the run failed, kept apart from what rsync wrote to standard output.
    var diagnostics: [String] {
        guard case let .failed(message) = outcome else { return [] }
        return message.split(whereSeparator: \.isNewline).map(String.init)
    }
}

/// The copy list split by what is in the source folder. openrsync copies nothing
/// listed after a missing name, so missing files must not reach it.
struct CopySourceCheck {
    let present: [String]
    let missing: [String]

    init(_ names: [String], in source: URL, fileManager: FileManager) {
        var present: [String] = []
        var missing: [String] = []
        for name in names {
            if fileManager.fileExists(atPath: source.appendingPathComponent(name).path) {
                present.append(name)
            } else {
                missing.append(name)
            }
        }
        self.present = present
        self.missing = missing
    }

    /// The names to hand to rsync. Throws when none of them are left.
    func namesToCopy() throws -> [String] {
        guard !present.isEmpty else { throw CopyStartupFailure.sourceFilesMissing }
        return present
    }

    /// A run that left files out is never a success. The names come first, so
    /// they are read before anything rsync reported.
    func outcome(after rsync: CopyOutcome) -> CopyOutcome {
        guard !missing.isEmpty, rsync != .cancelled else { return rsync }
        var lines = ["Missing from the source folder and not copied (\(missing.count)):"] + missing
        if case let .failed(message) = rsync {
            lines.append(message)
        }
        return .failed(message: lines.joined(separator: "\n"))
    }
}

struct RsyncOutputData: Identifiable, Equatable, Hashable {
    let id = UUID()
    var record: String
}
