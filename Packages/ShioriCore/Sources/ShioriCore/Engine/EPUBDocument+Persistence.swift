import Foundation
import os
import UIKit
import ZIPFoundation

extension EPUBDocument {
    // MARK: Persistence

    private func makeMetaRecord() -> EPUBMetaRecord? {
        guard let fingerprint else { return nil }
        let wide = wideState.withLock { $0 }
        let aspects = aspectState.withLock { $0 }
        var ratios = [Double](repeating: 0, count: pages.count)
        for (index, value) in aspects where ratios.indices.contains(index) {
            ratios[index] = Double(value)
        }
        return EPUBMetaRecord(
            version: EPUBMetaRecord.currentVersion,
            fileNumber: fingerprint.fileNumber,
            fileSize: fingerprint.size,
            modifiedAt: fingerprint.modifiedAt,
            title: metadata.title,
            author: metadata.author,
            series: metadata.series,
            volumeNumber: metadata.volumeNumber,
            language: metadata.language,
            direction: metadata.pageProgressionDirection?.rawValue,
            isFixedLayout: metadata.isFixedLayout,
            coverImagePath: metadata.coverImagePath,
            coverPageIndex: coverPageIndex,
            pages: pages.map { page in
                switch page.content {
                    case let .image(path):
                        .init(
                            imagePath: path,
                            textTitle: nil,
                            textBody: nil,
                            isText: false,
                            href: page.sourceHref,
                            hint: page.spreadHint,
                        )
                    case let .text(title, body, rubyAnnotations):
                        .init(
                            imagePath: nil,
                            textTitle: title,
                            textBody: body,
                            rubyAnnotations: rubyAnnotations.isEmpty ? nil : rubyAnnotations,
                            isText: true,
                            href: page.sourceHref,
                            hint: page.spreadHint,
                        )
                }
            },
            toc: toc.map { .init(title: $0.title, pageIndex: $0.pageIndex) },
            widePageIndices: wide.isComplete ? wide.indices.sorted() : nil,
            aspectRatios: ratios,
        )
    }

    func persistMeta() {
        guard let fingerprint, let record = makeMetaRecord() else { return }
        EPUBMetaStore.save(record, fingerprint: fingerprint)
    }

    /// `nil` when the record names an image the archive does not contain, so it cannot describe this file.
    static func restore(
        record: EPUBMetaRecord,
        url: URL,
        archive: Archive,
        entryLookup: [String: Entry],
        fingerprint: EPUBFileFingerprint,
    ) -> EPUBDocument? {
        let imagesExist = record.pages.allSatisfy { page in
            if page.isText {
                return true
            }
            guard let path = page.imagePath.map(EPUBParser.normalizePath) else { return false }
            return entryLookup[path] != nil || entryLookup[path.lowercased()] != nil
        }
        guard imagesExist else { return nil }
        let pages = record.pages.enumerated().map { index, item -> EPUBPage in
            let body = item.textBody ?? ""
            let content: EPUBPageContent = item.isText
                ? .text(
                    title: item.textTitle,
                    body: body,
                    rubyAnnotations: EPUBRubyAnnotation.validated(item.rubyAnnotations ?? [], in: body),
                )
                : .image(archivePath: item.imagePath ?? "")
            return EPUBPage(id: index, content: content, sourceHref: item.href, spreadHint: item.hint)
        }
        let metadata = EPUBMetadata(
            title: record.title,
            author: record.author,
            language: record.language,
            pageProgressionDirection: record.direction.flatMap(ReadingDirection.init(rawValue:)),
            isFixedLayout: record.isFixedLayout,
            coverImagePath: record.coverImagePath,
            series: record.series,
            volumeNumber: record.volumeNumber,
        )
        var aspects: [Int: CGFloat] = [:]
        for (index, value) in (record.aspectRatios ?? []).enumerated() where value > 0 {
            aspects[index] = CGFloat(value)
        }
        return EPUBDocument(
            url: url,
            archive: archive,
            entryLookup: entryLookup,
            metadata: metadata,
            pages: pages,
            toc: record.toc.map { EPUBTOCEntry(title: $0.title, pageIndex: $0.pageIndex) },
            coverPageIndex: record.coverPageIndex,
            fingerprint: fingerprint,
            wideIndices: record.widePageIndices.map(Set.init),
            aspectRatios: aspects,
        )
    }
}
