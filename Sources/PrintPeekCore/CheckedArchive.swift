import Foundation
import ZIPFoundation

enum CheckedArchive {
    static func entries(_ archive: Archive) throws -> [Entry] {
        try ResourceBudget.check()
        let declared = archive.declaredEntryCount
        guard declared <= 4096 else { throw PreviewError.limit }
        do {
            try archive.validateMemoryDirectory(maximumEntries: 4096, checkpoint: ResourceBudget.check)
        } catch is Archive.ArchiveError { throw PreviewError.invalidArchive }
        var entries: [Entry] = []
        entries.reserveCapacity(Int(declared))
        for entry in archive {
            try ResourceBudget.check()
            guard entries.count < Int(declared) else { throw PreviewError.invalidArchive }
            entries.append(entry)
        }
        guard entries.count == Int(declared) else { throw PreviewError.invalidArchive }
        return entries
    }
}
