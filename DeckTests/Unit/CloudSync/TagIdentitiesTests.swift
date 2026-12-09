import Foundation
import Testing

@Suite("Tags that several devices share")
struct TagIdentitiesTests {
    /// This Mac with a replica that takes what it is given, as another device would see it.
    private struct Mac {
        var identities = TagIdentities()
        var tags: [LocalTag] = []

        @discardableResult
        mutating func reconcile(with cloud: inout Cloud) -> TagIdentities.Outcome {
            let outcome = identities.reconcile(local: tags, remote: cloud.tags, deleted: cloud.deleted)
            for tag in outcome.write {
                cloud.tags.removeAll { $0.id == tag.id }
                cloud.tags.append(tag)
            }
            cloud.tags.removeAll { outcome.delete.contains($0.id) }
            cloud.deleted.formUnion(outcome.delete)
            identities.forgetRemoved(identities.removed)
            tags = outcome.local
            return outcome
        }

        mutating func create(_ name: String, color: Int = 1) {
            tags.append(LocalTag(id: (tags.map(\.id).max() ?? 4) + 1, name: name, color: color))
            identities.follow(tags.map(\.id))
        }

        mutating func delete(_ name: String) {
            tags.removeAll { $0.name == name }
            identities.follow(tags.map(\.id))
        }

        var names: [String] { tags.map(\.name) }
        func global(_ name: String) -> String? { tags.first { $0.name == name }.flatMap { identities.global(for: $0.id) } }
    }

    private struct Cloud {
        var tags: [SyncedTag] = []
        var deleted: Set<String> = []
    }

    @Test("Tags have the same id on two Macs that number them differently")
    func identities() {
        var cloud = Cloud(), first = Mac(), second = Mac()
        first.create("Work")
        second.create("Recipes")
        first.reconcile(with: &cloud)
        second.reconcile(with: &cloud)
        first.reconcile(with: &cloud)

        #expect(first.names == ["Work", "Recipes"])
        #expect(Set(second.names) == ["Work", "Recipes"])
        #expect(first.global("Work") == second.global("Work"))
        #expect(first.tags.first { $0.name == "Work" }?.id != second.tags.first { $0.name == "Work" }?.id)
        #expect(first.identities.local(for: "important") == -2)
        #expect(first.identities.global(for: -2) == "important")
        #expect(first.identities.global(for: -1) == nil)
    }

    @Test("Two tags of one name become one when the devices meet")
    func sameName() {
        var cloud = Cloud(), first = Mac(), second = Mac()
        first.create("Work", color: 3)
        first.reconcile(with: &cloud)
        second.create(" work ", color: 7)
        let outcome = second.reconcile(with: &cloud)

        #expect(cloud.tags.count == 1)
        #expect(outcome.write.isEmpty)
        #expect(second.tags == [LocalTag(id: 5, name: "Work", color: 3)])
    }

    @Test("A name that another device gave does not join tags that are already known")
    func renamedIntoSameName() {
        var cloud = Cloud(), mac = Mac()
        mac.create("Work")
        mac.reconcile(with: &cloud)
        let work = mac.global("Work")
        cloud.tags[0].name = "Office"
        cloud.tags.append(SyncedTag(id: "other", name: "Work", color: 2, position: 9))
        mac.identities.forgetAgreements()
        mac.reconcile(with: &cloud)

        #expect(mac.names == ["Office", "Work"])
        #expect(mac.global("Office") == work)
    }

    @Test("A name changed here and a colour changed elsewhere both stay")
    func mergesFields() {
        var cloud = Cloud(), mac = Mac()
        mac.create("Work", color: 1)
        mac.reconcile(with: &cloud)
        mac.tags[0].name = "Office"
        cloud.tags[0].color = 8
        mac.reconcile(with: &cloud)

        #expect(mac.tags == [LocalTag(id: 5, name: "Office", color: 8)])
        #expect(cloud.tags.map(\.name) == ["Office"])
        #expect(cloud.tags.map(\.color) == [8])
        #expect(mac.reconcile(with: &cloud) == TagIdentities.Outcome(local: mac.tags))
    }

    @Test("Deleting reaches both directions, and a number that is used again is a new tag")
    func deletes() {
        var cloud = Cloud(), mac = Mac()
        mac.create("Work")
        mac.reconcile(with: &cloud)
        let work = mac.global("Work")
        mac.delete("Work")
        mac.create("Home")
        #expect(mac.tags.map(\.id) == [5])
        let outcome = mac.reconcile(with: &cloud)
        #expect(outcome.delete == [work])
        #expect(outcome.cleared.isEmpty)
        #expect(cloud.tags.map(\.name) == ["Home"])
        #expect(mac.global("Home") != work)

        cloud.deleted.formUnion(cloud.tags.map(\.id))
        cloud.tags = []
        let second = mac.reconcile(with: &cloud)
        #expect(second.cleared == [5])
        #expect(second.write.isEmpty)
        #expect(mac.tags.isEmpty)
    }

    @Test("An empty replica gets all tags and takes none away")
    func emptyReplica() {
        var cloud = Cloud(), mac = Mac()
        mac.create("Work")
        mac.create("Home")
        mac.reconcile(with: &cloud)
        var other = Cloud()
        mac.identities.forgetAgreements()
        mac.reconcile(with: &other)
        #expect(mac.names == ["Work", "Home"])
        #expect(other.tags.map(\.id) == cloud.tags.map(\.id))
    }

    @Test("An order changed here moves one tag, an order changed elsewhere arrives")
    func order() {
        var cloud = Cloud(), mac = Mac()
        for name in ["a", "b", "c", "d"] { mac.create(name) }
        mac.reconcile(with: &cloud)

        mac.tags.insert(mac.tags.remove(at: 3), at: 0)
        let outcome = mac.reconcile(with: &cloud)
        #expect(outcome.write.map(\.name) == ["d"])
        #expect(cloud.tags.sorted { $0.position < $1.position }.map(\.name) == ["d", "a", "b", "c"])

        let first = cloud.tags.firstIndex { $0.name == "a" }!
        cloud.tags[first].position = 100
        #expect(mac.reconcile(with: &cloud).write.isEmpty)
        #expect(mac.names == ["d", "b", "c", "a"])

        mac.create("e")
        cloud.tags.append(SyncedTag(id: "f", name: "f", color: 0, position: -50))
        mac.reconcile(with: &cloud)
        #expect(mac.names == ["f", "d", "b", "c", "a", "e"])
    }

    @Test("Positions rise and keep what they can")
    func positions() {
        #expect(TagIdentities.positions(for: ["a", "b"], known: [:]) == ["a": 1, "b": 2])
        #expect(TagIdentities.positions(for: ["x", "a", "y", "b", "z"], known: ["a": 1, "b": 2]) == ["x": 0, "a": 1, "y": 1.5, "b": 2, "z": 3])

        for seed in 0..<200 {
            var dice = SystemRandomNumberGenerator()
            let order = (0..<(seed % 9)).map(String.init).shuffled(using: &dice)
            let known = Dictionary(uniqueKeysWithValues: order.filter { _ in Bool.random() }.map { ($0, Double(Int.random(in: 0..<6))) })
            let result = TagIdentities.positions(for: order, known: known)
            let values = order.compactMap { result[$0] }
            #expect(values.count == order.count)
            #expect(zip(values, values.dropFirst()).allSatisfy(<))
        }
    }

    @Test("The person's tags keep their places between the fixed ones")
    func arranging() {
        #expect(TagIdentities.arranging([7, 6], in: [1, 6, 2, 7, 3], fixed: [1, 2, 3]) == [1, 7, 2, 6, 3])
        #expect(TagIdentities.arranging([7, 6, 8], in: [1, 6], fixed: [1]) == [1, 7, 6, 8])
        #expect(TagIdentities.arranging([], in: [1, 6, 2], fixed: [1, 2]) == [1, 2])
    }

    @Test("The number of sensitive clips is never given to a tag")
    func sensitiveNumber() {
        var identities = TagIdentities()
        let outcome = identities.reconcile(
            local: [LocalTag(id: 998, name: "a", color: 0)], remote: [SyncedTag(id: "b", name: "b", color: 0, position: 1)], deleted: [])
        #expect(Set(outcome.local.map(\.id)) == [998, 1000])
    }
}
