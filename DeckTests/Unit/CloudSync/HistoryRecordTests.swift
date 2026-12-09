import Testing

@Suite("Which clips of the history other devices get")
struct HistoryRecordTests {
    private func record(type: String, itemType: String, isReceived: Bool = false, tagId: Int = -1) -> HistoryRecord {
        HistoryRecord(
            id: 1, uniqueId: "a", type: type, itemType: itemType, timestamp: 0, appPath: "", appName: "", title: "", text: "", length: 0,
            tagId: tagId, isTemporary: false, hasArchive: false, isReceived: isReceived)
    }

    @Test("Files stay on this Mac, apart from pictures and files from other devices")
    func leaving() {
        #expect(record(type: "public.utf8-plain-text", itemType: "text").canLeave)
        #expect(!record(type: "public.file-url", itemType: "file").canLeave)
        #expect(record(type: "public.file-url", itemType: "image").canLeave)
        #expect(record(type: "public.file-url", itemType: "file", isReceived: true).canLeave)
        #expect(!record(type: "public.file-url", itemType: "file", isReceived: true, tagId: HistoryRecord.sensitiveTagId).canLeave)
        #expect(!record(type: "com.deck.unsupported", itemType: "file", isReceived: true).canLeave)
    }
}
