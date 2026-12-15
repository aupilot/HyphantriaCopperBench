import Foundation

extension Array where Element == PCBPoint {

    func removingRepeatedPoints() -> [PCBPoint] {
        reduce(into: []) { result, point in
            if result.last.map({ !$0.near(point) }) ?? true { result.append(point) }
        }
    }
}

