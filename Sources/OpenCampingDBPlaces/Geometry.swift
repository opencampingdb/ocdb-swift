import Foundation

enum Geometry {
    static let earthRadiusKm = 6371.0088
    private static let radian = Double.pi / 180

    /// Great circle distance in kilometres.
    static func distanceKm(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let sinLat = sin((lat2 - lat1) * radian / 2)
        let sinLon = sin((lon2 - lon1) * radian / 2)
        let a = sinLat * sinLat + cos(lat1 * radian) * cos(lat2 * radian) * sinLon * sinLon
        return 2 * earthRadiusKm * asin(min(1, a.squareRoot()))
    }

    struct Box: Equatable {
        var south: Double
        var west: Double
        var north: Double
        var east: Double
    }

    /// The latitude and longitude boxes a circle fits in: two when it crosses longitude 180.
    static func boxes(latitude lat: Double, longitude lon: Double, radiusKm: Double) -> [Box] {
        // A little more than the radius, so rounding never drops a place on the edge: the exact distance decides.
        let angle = (radiusKm / earthRadiusKm) * (1 + 1e-9) + 1e-12
        let south = max(-90, lat - angle / radian)
        let north = min(90, lat + angle / radian)
        // A circle over a pole, or one wide enough that its east and west edges meet, takes every longitude.
        let sinAngle = sin(min(angle, .pi / 2))
        let cosLat = cos(lat * radian)
        if south <= -90 || north >= 90 || angle >= .pi / 2 || sinAngle >= cosLat {
            return [Box(south: south, west: -180, north: north, east: 180)]
        }
        let dLon = asin(sinAngle / cosLat) / radian
        let west = lon - dLon
        let east = lon + dLon
        if west < -180 {
            return [Box(south: south, west: west + 360, north: north, east: 180), Box(south: south, west: -180, north: north, east: east)]
        }
        if east > 180 {
            return [Box(south: south, west: west, north: north, east: 180), Box(south: south, west: -180, north: north, east: east - 360)]
        }
        return [Box(south: south, west: west, north: north, east: east)]
    }
}
