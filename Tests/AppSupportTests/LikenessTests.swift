import Testing

@testable import AppSupport

/// Others to merge into, or move a clip to: those who sound alike, then the rest, each the most alike first.
struct LikenessTests {
    private struct Person: Identifiable, Equatable {
        let id: Int
    }

    @Test func listsThoseAlikeThenTheRestEachMostAlikeFirst() {
        let people = [5, 3, 8, 1, 4, 7].map(Person.init)
        let distances: [Int: Float] = [5: 0.2, 3: 0.9, 8: 0.1, 1: 0.5, 7: 0.6]

        let likeness = Likeness(people, alikeUnder: 0.5) { distances[$0.id] }

        #expect(likeness.alike.map(\.id) == [8, 5])
        #expect(likeness.rest.map(\.id) == [1, 7, 3, 4])
        #expect(likeness.all.map(\.id) == [8, 5, 1, 7, 3, 4])
    }

    @Test func listsThoseAsAlikeByNumber() {
        let people = [9, 2, 6, 3].map(Person.init)
        let distances: [Int: Float] = [9: 0.7, 2: 0.7]

        let likeness = Likeness(people, alikeUnder: 0.5) { distances[$0.id] }

        #expect(likeness.rest.map(\.id) == [2, 9, 3, 6])
    }
}
