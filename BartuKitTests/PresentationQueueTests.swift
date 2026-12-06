import Testing
@testable import BartuKit

@Suite("Notification queue")
struct PresentationQueueTests {
    @Test func isFIFO() {
        let queue = QueueBox(capacity: 10)
        queue.push(makeNotification(app: "A", bundle: "a", title: "1"))
        queue.push(makeNotification(app: "B", bundle: "b", title: "2"))
        #expect(queue.popFirst()?.title == "1")
        #expect(queue.popFirst()?.title == "2")
        #expect(queue.popFirst() == nil)
    }

    @Test func coalescesSameSenderInPlace() {
        let queue = QueueBox(capacity: 10)
        #expect(queue.push(makeNotification(title: "Ayşe", body: "Neredesin?")) == .appended)
        #expect(queue.push(makeNotification(app: "Mail", bundle: "com.apple.mail", title: "Apple", body: "Receipt")) == .appended)
        #expect(queue.push(makeNotification(title: "Ayşe", body: "Geliyor musun?")) == .coalesced)

        #expect(queue.count == 2)
        let first = queue.popFirst()
        #expect(first?.body == "Geliyor musun?")
        #expect(first?.coalescedCount == 2)
        #expect(queue.popFirst()?.appName == "Mail")
    }

    @Test func differentSendersSameAppAreNotCoalesced() {
        let queue = QueueBox(capacity: 10)
        queue.push(makeNotification(title: "Ayşe"))
        queue.push(makeNotification(title: "Berk"))
        #expect(queue.count == 2)
    }

    @Test func dropsOldestWhenFull() {
        let queue = QueueBox(capacity: 3)
        for index in 1...3 {
            #expect(queue.push(makeNotification(bundle: "app\(index)", title: "\(index)")) == .appended)
        }
        #expect(queue.push(makeNotification(bundle: "app4", title: "4")) == .appendedDroppingOldest)
        #expect(queue.items.map(\.title) == ["2", "3", "4"])
    }

    @Test func mergingKeepsIdentityAndSumsCounts() {
        let first = makeNotification(body: "one")
        var second = makeNotification(body: "two")
        second.coalescedCount = 2
        let merged = first.merging(second)
        #expect(merged.id == first.id)
        #expect(merged.body == "two")
        #expect(merged.coalescedCount == 3)
    }

    @Test func applicationKeyFallsBackToName() {
        #expect(makeNotification(app: "Instagram", bundle: nil).applicationKey == "name:instagram")
        #expect(makeNotification(bundle: "net.whatsapp.WhatsApp").applicationKey == "net.whatsapp.WhatsApp")
    }
}
