import Foundation

/// Someone as the People window lists them.
package protocol ListedPerson: Identifiable where ID: Comparable {
    /// Their name, or what they are called without one: "You", or "Them 52".
    var name: String { get }
    /// Whether they have a name, or are you: listed under Named rather than Unnamed.
    var isNamed: Bool { get }
    /// Whether one of their clips sounds unlike the rest of theirs, as someone else's would: listened to first.
    var hasOddClips: Bool { get }
}

/// How the People window lists people: those with a name, and you, in one tab, the rest in another; each by name, A to
/// Z or Z to A, numbers in order ("Them 9" before "Them 10"), but anyone with a clip that may be someone else's first,
/// whichever the order, as they are the ones to listen to.
package enum PeopleListing {
    package enum Tab: String, CaseIterable, Sendable {
        case named
        case unnamed

        package var title: String {
            switch self {
            case .named: "Named"
            case .unnamed: "Unnamed"
            }
        }
    }

    package enum Order: String, CaseIterable, Sendable {
        case ascending
        case descending

        package var title: String {
            switch self {
            case .ascending: "A–Z"
            case .descending: "Z–A"
            }
        }
    }

    /// Those of `everyone` in `tab`, in `order`, anyone with an odd clip first; two of one name by number.
    package static func people<Person: ListedPerson>(
        _ everyone: [Person],
        in tab: Tab,
        by order: Order
    ) -> [Person] {
        let wanted: ComparisonResult = order == .ascending ? .orderedAscending : .orderedDescending
        return everyone.filter { $0.isNamed == (tab == .named) }
            .sorted { one, other in
                if one.hasOddClips != other.hasOddClips { return one.hasOddClips }
                let comparison = one.name.localizedStandardCompare(other.name)
                return comparison == .orderedSame ? one.id < other.id : comparison == wanted
            }
    }

    /// How many of `everyone` are in `tab`, and how many of them have a clip to listen to.
    package static func count<Person: ListedPerson>(
        _ everyone: [Person],
        in tab: Tab
    ) -> (people: Int, toListenTo: Int) {
        let listed = everyone.filter { $0.isNamed == (tab == .named) }
        return (listed.count, listed.count(where: \.hasOddClips))
    }

    /// "Unnamed (12)", or "Unnamed (12, ⚠ 2)" when some have a clip to listen to: short, as both tabs' titles and the
    /// order share the width of the window.
    package static func title<Person: ListedPerson>(of tab: Tab, for everyone: [Person]) -> String {
        let (people, toListenTo) = count(everyone, in: tab)
        return "\(tab.title) (\(people)" + (toListenTo > 0 ? ", ⚠ \(toListenTo))" : ")")
    }

    /// The people `ids` listed, in that order, as they are now, without those gone: the list as it was while someone's
    /// name is being typed, which is saved as it is typed, and would otherwise move them, or take them to the other tab,
    /// at the first letter.
    package static func held<Person: ListedPerson>(_ ids: [Person.ID], in everyone: [Person]) -> [Person] {
        let byID = Dictionary(everyone.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }
}
