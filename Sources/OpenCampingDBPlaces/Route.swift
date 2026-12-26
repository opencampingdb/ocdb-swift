import Foundation

/// A route as a line on the Earth, to find how far a place is from it and how far along.
///
/// The JavaScript and Kotlin packages measure the same way, so an app finds
/// the same places on every platform. Keep the three in step.
struct Route {
    private struct Vector {
        var x: Double
        var y: Double
        var z: Double

        init(_ x: Double, _ y: Double, _ z: Double) { (self.x, self.y, self.z) = (x, y, z) }

        init(_ location: Location) {
            let (lat, lon) = (location.lat * .pi / 180, location.lon * .pi / 180)
            self.init(cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat))
        }

        static func - (a: Self, b: Self) -> Self { Self(a.x - b.x, a.y - b.y, a.z - b.z) }
        static func * (a: Self, b: Double) -> Self { Self(a.x * b, a.y * b, a.z * b) }
        static func + (a: Self, b: Self) -> Self { Self(a.x + b.x, a.y + b.y, a.z + b.z) }
        func dot(_ b: Self) -> Double { x * b.x + y * b.y + z * b.z }
        func cross(_ b: Self) -> Self { Self(y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x) }
        var length: Double { dot(self).squareRoot() }

        /// The angle between two unit vectors, exact for points that are close too.
        func angle(to b: Self) -> Double { 2 * asin(min(1, (self - b).length / 2)) }
    }

    /// The part of a great circle between two points of the route.
    private struct Leg {
        let start: Vector
        let stop: Vector
        /// Square to the leg's plane and, in that plane, to `start`. Both zero for a leg of no length.
        let normal: Vector
        let ahead: Vector
        let angle: Double
        /// How far along the route the leg starts, as an angle.
        let from: Double
    }

    /// Legs near each other, and a circle that holds every place within the distance of any of them.
    struct Part {
        let centre: Location
        let radiusKm: Double
        fileprivate let legs: Range<Int>
    }

    /// How far a place is from the route, and how far along the route the nearest point to it is.
    struct Nearest {
        let distanceKm: Double
        let alongKm: Double
    }

    /// Legs longer than this are cut, and parts reach about this far, so the circles stay small.
    private static let stepKm = 25.0

    private let legs: [Leg]
    let parts: [Part]

    init(_ points: [Location], withinKm: Double) {
        var ends: [(Location, Vector)] = []
        for point in points {
            let next = Vector(point)
            if let (_, last) = ends.last {
                // More points on the same great circle.
                let angle = last.angle(to: next)
                let count = Int((angle * Geometry.earthRadiusKm / Self.stepKm).rounded(.up))
                let plane = last.cross(next - last)
                if count > 1, plane.length > 1e-9 {
                    let ahead = plane.cross(last) * (1 / plane.length)
                    for i in 1..<count {
                        let part = angle * Double(i) / Double(count)
                        let point = last * cos(part) + ahead * sin(part)
                        ends.append((Location(lat: atan2(point.z, (point.x * point.x + point.y * point.y).squareRoot()) * 180 / .pi, lon: atan2(point.y, point.x) * 180 / .pi), point))
                    }
                }
            }
            ends.append((point, next))
        }
        // One point alone is a route too.
        if ends.count == 1 { ends.append(ends[0]) }

        var legs: [Leg] = []
        var parts: [Part] = []
        var along = 0.0
        var first = 0
        var reach = 0.0
        func endPart() {
            // A place near a leg is as near to one of its ends, or nearer by at most half the leg.
            parts.append(Part(centre: ends[first].0, radiusKm: withinKm + reach + Self.stepKm / 2, legs: first..<legs.count))
        }
        for i in 1..<ends.count {
            let (start, stop) = (ends[i - 1].1, ends[i].1)
            let away = ends[first].1.angle(to: stop) * Geometry.earthRadiusKm
            if away > Self.stepKm, legs.count > first {
                endPart()
                first = i - 1
                reach = 0
            }
            reach = max(reach, ends[first].1.angle(to: stop) * Geometry.earthRadiusKm)
            // From the difference, which keeps its meaning for points a few centimetres apart.
            let plane = start.cross(stop - start)
            let length = plane.length
            let angle = start.angle(to: stop)
            let normal = length > 0 ? plane * (1 / length) : plane
            legs.append(Leg(start: start, stop: stop, normal: normal, ahead: normal.cross(start), angle: angle, from: along))
            along += angle
        }
        endPart()
        self.legs = legs
        self.parts = parts
    }

    /// The nearest point of a part of the route to a place. Of points as near as each other, the first.
    func nearest(to place: Location, in part: Part) -> Nearest {
        let point = Vector(place)
        var distance = Double.infinity
        var best = (distance: Double.infinity, along: 0.0)
        func consider(_ one: Double, _ along: Double) {
            distance = min(distance, one)
            if one < best.distance - Self.same { best = (one, along) }
        }
        for leg in legs[part.legs] {
            let away = point - leg.start
            consider(leg.start.angle(to: point), leg.from)
            let along = atan2(away.dot(leg.ahead), point.dot(leg.start))
            if along > 0, along < leg.angle { consider(asin(min(1, abs(away.dot(leg.normal)))), leg.from + along) }
        }
        // The end of the last leg, which starts no other.
        let last = legs[part.legs.upperBound - 1]
        consider(last.stop.angle(to: point), last.from + last.angle)
        return Nearest(distanceKm: distance * Geometry.earthRadiusKm, alongKm: best.along * Geometry.earthRadiusKm)
    }

    /// About 6 mm, as an angle. Two points of the route this close to as near are as near as each other, whatever the rounding.
    private static let same = 1e-9

    /// Whether a nearest point in a later part of the route is nearer than one found before.
    static func isNearer(_ a: Nearest, than b: Nearest) -> Bool { a.distanceKm < b.distanceKm - same * Geometry.earthRadiusKm }
}
