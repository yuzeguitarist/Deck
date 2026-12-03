import AppKit
import Combine
import Foundation
import SwiftUI

private enum UnregisteredDiagnosticToken: Int { case inactive, active }
private struct UnregisteredSnapshot: Sendable { var unregisteredPayload: Int }

struct ProtectedSnapshot: Codable, Equatable {
    var privateCounter: Int
    var privatePayload: String
}

final class ProtectedPublisher: ObservableObject {
    @Published var privateCounter = 1
}

@objc(DeckMetadataProbePeer)
final class ProtectedPeer: NSObject {
    @objc dynamic var visibleProperty = "selector-still-works"
}

actor ProtectedWorker {
    var privateCounter = 9
    func read() -> Int { privateCounter }
}

struct ProtectedContainer<Element> {
    var privateElements: [Element]
    struct NestedValue { var nestedCounter: Int }
}

struct ProtectedView: View {
    @ObservedObject var privateModel: ProtectedPublisher
    @State var privateSelection = 0
    var body: some View { Text("\(privateModel.privateCounter):\(privateSelection)") }
}

@main
struct MetadataProbe {
    @MainActor static func main() async throws {
        precondition(_typeByName("4Deck18RuntimeBoundIntentV") == RuntimeBoundIntent.self)
        let intent = RuntimeBoundIntent()
        precondition(intent.retainedParameter == 11)
        precondition(Mirror(reflecting: intent).children.contains { $0.label == "_retainedParameter" })
        let original = ProtectedSnapshot(privateCounter: 42, privatePayload: "payload")
        let encoded = try JSONEncoder().encode(original)
        let object = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        precondition(object["privateCounter"] as? Int == 42)
        precondition(object["privatePayload"] as? String == "payload")
        let decoded = try JSONDecoder().decode(ProtectedSnapshot.self, from: encoded)
        precondition(decoded == original)
        precondition(original[keyPath: \ProtectedSnapshot.privateCounter] == 42)
        precondition(Mirror(reflecting: original).children.allSatisfy { !($0.label ?? "").isEmpty })
        let publisher = ProtectedPublisher()
        var changes = 0
        let subscription = publisher.objectWillChange.sink { changes += 1 }
        publisher.privateCounter += 1
        precondition(changes == 1 && publisher.privateCounter == 2)
        withExtendedLifetime(subscription) {}
        let peer = ProtectedPeer()
        precondition(NSClassFromString("DeckMetadataProbePeer") == ProtectedPeer.self)
        precondition(peer.responds(to: #selector(getter: ProtectedPeer.visibleProperty)))
        precondition(peer.value(forKey: "visibleProperty") as? String == "selector-still-works")
        let generic = ProtectedContainer(privateElements: [original])
        precondition(generic.privateElements[0] == original)
        let nested = ProtectedContainer<Int>.NestedValue(nestedCounter: 7)
        precondition(nested.nestedCounter == 7)
        let workerValue = await ProtectedWorker().read()
        precondition(workerValue == 9)
        let host = NSHostingView(rootView: ProtectedView(privateModel: publisher))
        host.frame = NSRect(x: 0, y: 0, width: 200, height: 60)
        host.layoutSubtreeIfNeeded()
        print("Swift metadata runtime probe passed")
    }
}
