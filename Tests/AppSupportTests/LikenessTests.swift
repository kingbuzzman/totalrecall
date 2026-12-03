import Testing

@testable import AppSupport

/// Others to merge into, or move a clip to: those who sound alike, nearest first, then the rest, by number.
struct LikenessTests {
    private struct Person: Identifiable, Equatable {
        let id: Int
    }

    @Test func listsThoseAlikeNearestFirstThenTheRestByNumber() {
        let people = [5, 3, 8, 1, 4].map(Person.init)
        let distances: [Int: Float] = [5: 0.2, 3: 0.9, 8: 0.1, 1: 0.5]

        let likeness = Likeness(people, alikeUnder: 0.5) { distances[$0.id] }

        #expect(likeness.alike.map(\.id) == [8, 5])
        #expect(likeness.rest.map(\.id) == [1, 3, 4])
        #expect(likeness.all.map(\.id) == [8, 5, 1, 3, 4])
    }
}
