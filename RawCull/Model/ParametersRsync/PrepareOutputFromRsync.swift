//
//  PrepareOutputFromRsync.swift
//  RsyncVerify
//
//  Created by Thomas Evensen on 17/02/2025.
//

struct PrepareOutputFromRsync {
    /// The lines without the `--stats` summary that ends an rsync run. openrsync
    /// and GNU rsync print summaries of different length, both starting with
    /// "Number of files:". Output without a summary is returned unchanged.
    func removingStatistics(_ lines: [String]) -> [String] {
        guard let start = lines.lastIndex(where: { $0.hasPrefix("Number of files:") }) else {
            return lines
        }
        var records = lines[..<start]
        // GNU rsync puts an empty line before the summary.
        while records.last?.isEmpty == true {
            records.removeLast()
        }
        return Array(records)
    }

    func prepareOutputFromRsync(_ stringoutputfromrsync: [String]?) -> [String] {
        let numberoflines = 20
        // Trim output, remove all catalogs - keep files only in output
        // And then only keep the lst 20 lines, it is there the accumulated numbers are
        let trimmeddata = stringoutputfromrsync?.compactMap { line in
            (line.last != "/") ? line : nil
        }
        var resultarrayrsyncoutput: [String]?
        let count = trimmeddata?.count
        // Delete most of lines and keep only the last 20 lines of array, that is where the summarized data stay.
        if (count ?? 0) >= numberoflines {
            let firstindex = (count ?? 0) - numberoflines
            let lastindex = (count ?? 0)
            resultarrayrsyncoutput = Array(trimmeddata?[firstindex ..< lastindex] ?? [])
        } else {
            resultarrayrsyncoutput = trimmeddata
        }
        return resultarrayrsyncoutput ?? []
    }
}
