import Testing

@testable import AppSupport

/// The People window's tabs and order: named apart from unnamed, by name either way, those to listen to first.
struct PeopleListingTests {
    private struct Person: ListedPerson, Equatable {
        let id: Int
        let name: String
        var isNamed = true
        var hasOddClips = false
    }

    private let everyone = [
        Person(id: 1, name: "You"),
        Person(id: 2, name: "Bea"),
        Person(id: 3, name: "ada"),
        Person(id: 9, name: "Them 9", isNamed: false),
        Person(id: 10, name: "Them 10", isNamed: false),
        Person(id: 12, name: "Them 12", isNamed: false, hasOddClips: true),
        Person(id: 14, name: "Cy", hasOddClips: true),
    ]

    @Test func listsTheNamedAndYouApartFromTheUnnamed() {
        #expect(Set(PeopleListing.people(everyone, in: .named, by: .ascending).map(\.id)) == [1, 2, 3, 14])
        #expect(Set(PeopleListing.people(everyone, in: .unnamed, by: .ascending).map(\.id)) == [9, 10, 12])
    }

    @Test func sortsByNameEitherWayWithThoseToListenToFirst() {
        #expect(PeopleListing.people(everyone, in: .named, by: .ascending).map(\.name) == ["Cy", "ada", "Bea", "You"])
        #expect(PeopleListing.people(everyone, in: .named, by: .descending).map(\.name) == ["Cy", "You", "Bea", "ada"])
    }

    @Test func sortsNumbersInOrder() {
        #expect(PeopleListing.people(everyone, in: .unnamed, by: .ascending).map(\.id) == [12, 9, 10])
        #expect(PeopleListing.people(everyone, in: .unnamed, by: .descending).map(\.id) == [12, 10, 9])
    }

    @Test func sortsThoseToListenToByNameToo() {
        let flagged = [
            Person(id: 1, name: "Bea", hasOddClips: true), Person(id: 2, name: "Ada", hasOddClips: true),
            Person(id: 3, name: "Cy"),
        ]

        #expect(PeopleListing.people(flagged, in: .named, by: .ascending).map(\.name) == ["Ada", "Bea", "Cy"])
        #expect(PeopleListing.people(flagged, in: .named, by: .descending).map(\.name) == ["Bea", "Ada", "Cy"])
    }

    @Test func listsTwoOfOneNameByNumber() {
        let twins = [Person(id: 8, name: "Ada"), Person(id: 3, name: "Ada")]

        #expect(PeopleListing.people(twins, in: .named, by: .ascending).map(\.id) == [3, 8])
        #expect(PeopleListing.people(twins, in: .named, by: .descending).map(\.id) == [3, 8])
    }

    @Test func countsEachTabAndThoseToCheckInIt() {
        #expect(PeopleListing.title(of: .named, for: everyone) == "Named (4, ⚠ 1)")
        #expect(PeopleListing.title(of: .unnamed, for: everyone) == "Unnamed (3, ⚠ 1)")
        #expect(PeopleListing.title(of: .unnamed, for: Array(everyone.prefix(3))) == "Unnamed (0)")
    }

    /// Someone unnamed given a name as it is typed stays put, in the tab they were in, until it is done.
    @Test func holdsTheListWhileANameIsTyped() {
        var now = everyone
        now[3] = Person(id: 9, name: "Zed")
        now.remove(at: 4)

        #expect(PeopleListing.held([12, 9, 10], in: now) == [now[4], now[3]])
    }
}
