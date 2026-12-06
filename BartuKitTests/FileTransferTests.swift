import Foundation
import Testing
@testable import BartuKit

@Suite("File transfers")
struct FileTransferTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 1_000)

    func transfer(_ name: String, _ op: FileTransfer.Operation = .downloading, at start: Date? = nil) -> FileTransfer {
        FileTransfer(id: UUID(), name: name, url: URL(fileURLWithPath: "/tmp/\(name)"), operation: op,
                     fraction: 0, startedAt: start ?? t0)
    }

    @Test func freshTransferStaysHiddenToAvoidFlicker() {
        var board = FileTransferBoard()
        board.began(transfer("a.zip"))
        #expect(board.snapshot(at: t0.addingTimeInterval(0.3)) == .none)
    }

    @Test func showsPercentAndRingOnceItLasts() {
        var board = FileTransferBoard()
        let file = transfer("a.zip")
        board.began(file)
        board.update(file.id, fraction: 0.42)
        guard case .progress(let content) = board.snapshot(at: t0.addingTimeInterval(1)) else {
            Issue.record("expected progress"); return
        }
        #expect(content.kind == .fileTransfer)
        #expect(content.value == "42%")
        #expect(content.progress == 0.42)
        #expect(!content.usesStrip)
    }

    @Test func severalFilesAverage() {
        var board = FileTransferBoard()
        let a = transfer("a.zip"), b = transfer("b.zip")
        board.began(a); board.began(b)
        board.update(a.id, fraction: 1); board.update(b.id, fraction: 0)
        guard case .progress(let content) = board.snapshot(at: t0.addingTimeInterval(2)) else {
            Issue.record("expected progress"); return
        }
        #expect(content.value == "50%")
        #expect(content.accessibilityLabel.contains("2 files"))
    }

    @Test func finishedDownloadOffersOpen() {
        var board = FileTransferBoard()
        let file = transfer("report.pdf")
        board.began(file)
        board.update(file.id, fraction: 1)
        guard case .finished(let content) = board.ended(file.id, at: t0.addingTimeInterval(3)) else {
            Issue.record("expected finished"); return
        }
        #expect(content.title == "report.pdf")
        #expect(content.subtitle == "Downloaded")
        #expect(content.action?.title == "Open")
        #expect(content.usesStrip)
    }

    @Test func cancelledTransferClearsQuietly() {
        var board = FileTransferBoard()
        let file = transfer("big.iso")
        board.began(file)
        board.update(file.id, fraction: 0.3)
        #expect(board.ended(file.id, at: t0.addingTimeInterval(5)) == .clear)
    }

    @Test func instantCopyNeverShows() {
        var board = FileTransferBoard()
        let file = transfer("note.txt", .copying)
        board.began(file)
        board.update(file.id, fraction: 1)
        #expect(board.ended(file.id, at: t0.addingTimeInterval(0.1)) == .clear)
    }

    @Test func oneOfTwoEndingKeepsTheOtherLive() {
        var board = FileTransferBoard()
        let a = transfer("a.zip"), b = transfer("b.zip")
        board.began(a); board.began(b)
        board.update(a.id, fraction: 1); board.update(b.id, fraction: 0.5)
        guard case .progress(let content) = board.ended(a.id, at: t0.addingTimeInterval(2)) else {
            Issue.record("expected progress"); return
        }
        #expect(content.value == "50%")
    }

    @Test func operationLabels() {
        #expect(FileTransfer.Operation(.copying) == .copying)
        #expect(FileTransfer.Operation(.downloading) == .downloading)
        #expect(FileTransfer.Operation(nil) == .other)
        #expect(FileTransfer.Operation.copying.doneLabel == "Copied")
    }
}
