import Foundation
import CoreLocation
import SwiftUI
import UIKit

/// 地图按速度分段上色：<30 / 30–60 / 60–90 / 90–110 / >110 km/h
enum SpeedBand: Int, CaseIterable, Identifiable {
    case crawl, city, suburban, highway, fast

    var id: Int { rawValue }

    static func band(forKmh kmh: Double) -> SpeedBand {
        switch kmh {
        case ..<30: return .crawl
        case ..<60: return .city
        case ..<90: return .suburban
        case ..<110: return .highway
        default: return .fast
        }
    }

    var label: String {
        switch self {
        case .crawl: return "<30"
        case .city: return "30–60"
        case .suburban: return "60–90"
        case .highway: return "90–110"
        case .fast: return ">110"
        }
    }

    var color: Color {
        switch self {
        case .crawl: return Color(red: 0.33, green: 0.52, blue: 0.96)
        case .city: return Color(red: 0.18, green: 0.74, blue: 0.36)
        case .suburban: return Color(red: 0.97, green: 0.78, blue: 0.15)
        case .highway: return Color(red: 1.0, green: 0.52, blue: 0.10)
        case .fast: return Color(red: 0.89, green: 0.16, blue: 0.20)
        }
    }

    var uiColor: UIColor { UIColor(color) }

    /// 地图上用的颜色：在原色里掺一些白，细线条看起来更柔和
    var mapUIColor: UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        uiColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        let mix: CGFloat = 0.3
        return UIColor(red: r + (1 - r) * mix, green: g + (1 - g) * mix, blue: b + (1 - b) * mix, alpha: 1)
    }

    var mapColor: Color { Color(uiColor: mapUIColor) }
}

/// 地图上画的一条轨迹（一段行程）：坐标、每个点的速度（km/h）和时间。回放也用它。
struct RouteTrack: Identifiable {
    let id: Int
    let coordinates: [CLLocationCoordinate2D]
    let speedsKmh: [Double]
    let times: [Date]
}

struct ChartSample: Identifiable {
    let id: Int
    let date: Date
    let value: Double
    /// 多段行程画在一张图里时，每段一条线（行程之间不连线）
    var series: Int = 0
}

enum TrackAnalysis {
    /// 每个点的速度（km/h）。没有有效速度时用相邻点推算。
    static func speedsKmh(_ points: [TrackPoint]) -> [Double] {
        var result = [Double](repeating: 0, count: points.count)
        for i in points.indices {
            let p = points[i]
            if p.speed >= 0 {
                result[i] = p.speed * 3.6
            } else if i > 0 {
                let dt = p.timestamp.timeIntervalSince(points[i - 1].timestamp)
                result[i] = dt > 0 ? Geo.distance(points[i - 1], p) / dt * 3.6 : result[i - 1]
            }
        }
        return result
    }

    static func smoothed(_ values: [Double], radius: Int) -> [Double] {
        guard radius > 0, values.count > 2 else { return values }
        var prefix = [Double](repeating: 0, count: values.count + 1)
        for i in values.indices {
            prefix[i + 1] = prefix[i] + values[i]
        }
        var out = values
        for i in values.indices {
            let lo = max(0, i - radius)
            let hi = min(values.count - 1, i + radius)
            out[i] = (prefix[hi + 1] - prefix[lo]) / Double(hi - lo + 1)
        }
        return out
    }

    /// 地图轨迹：点太多时等间隔抽稀；没抽稀时对坐标做轻微平滑，去掉 GPS 的小锯齿（起点和终点不动）
    static func route(for points: [TrackPoint], id: Int = 0, maxPoints: Int = 3000) -> RouteTrack? {
        guard points.count >= 2 else { return nil }
        let speeds = smoothed(speedsKmh(points), radius: 2)

        let step = max(1, points.count / max(2, maxPoints))
        var indices = Array(stride(from: 0, to: points.count, by: step))
        if indices.last != points.count - 1 {
            indices.append(points.count - 1)
        }

        var coordinates = indices.map { points[$0].coordinate }
        if step == 1 && coordinates.count > 4 {
            var smoothedCoords = coordinates
            for i in 1..<(coordinates.count - 1) {
                let a = coordinates[i - 1], b = coordinates[i], c = coordinates[i + 1]
                smoothedCoords[i] = CLLocationCoordinate2D(latitude: (a.latitude + 2 * b.latitude + c.latitude) / 4,
                                                           longitude: (a.longitude + 2 * b.longitude + c.longitude) / 4)
            }
            coordinates = smoothedCoords
        }
        return RouteTrack(id: id,
                          coordinates: coordinates,
                          speedsKmh: indices.map { speeds[$0] },
                          times: indices.map { points[$0].timestamp })
    }

    static func speedSamples(for points: [TrackPoint], maxCount: Int = 300) -> [ChartSample] {
        guard !points.isEmpty else { return [] }
        let speeds = smoothed(speedsKmh(points), radius: 1)
        let xy = points.indices.map { XY(x: points[$0].timestamp.timeIntervalSince1970, y: speeds[$0]) }
        return Downsampler.lttb(xy, threshold: maxCount).enumerated().map { index, item in
            ChartSample(id: index, date: Date(timeIntervalSince1970: item.x), value: max(0, item.y))
        }
    }

    static func altitudeSamples(for points: [TrackPoint], maxCount: Int = 300) -> [ChartSample] {
        let valid = points.filter { $0.hasValidAltitude }
        guard !valid.isEmpty else { return [] }
        let xy = valid.map { XY(x: $0.timestamp.timeIntervalSince1970, y: $0.altitude) }
        return Downsampler.lttb(xy, threshold: maxCount).enumerated().map { index, item in
            ChartSample(id: index, date: Date(timeIntervalSince1970: item.x), value: item.y)
        }
    }
}
