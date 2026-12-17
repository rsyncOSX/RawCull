//
//  ArgumentsSynchronize.swift
//  RawCull
//
//  Created by Thomas Evensen on 10/06/2025.
//

import Foundation
import RsyncArguments

@MainActor
final class ArgumentsSynchronize {
    var config: SynchronizeConfiguration?

    func argumentsSynchronize(dryRun: Bool) -> [String]? {
        if let config {
            let params = Params().params(config: config)
            let rsyncparameterssynchronize = RsyncParametersSynchronize(parameters: params)

            do {
                try rsyncparameterssynchronize.argumentsForSynchronize(forDisplay: false,
                                                                       verify: false,
                                                                       dryrun: dryRun)
                var arguments = rsyncparameterssynchronize.computedArguments
                // The last two arguments are the empty source and destination of
                // `config`; the security-scoped ones are added later. Anything else
                // would send rsync paths RawCull did not choose, so do not copy.
                guard arguments.count > 2, arguments.suffix(2).allSatisfy(\.isEmpty) else { return nil }
                arguments.removeLast(2)
                return arguments
            } catch {
                return nil
            }
        }
        return nil
    }

    init(config: SynchronizeConfiguration?) {
        self.config = config
    }
}
