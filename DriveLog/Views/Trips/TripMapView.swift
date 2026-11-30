import SwiftUI
import MapKit
import UIKit
import QuartzCore

// MARK: - 地图轨迹

/// 轨迹的白色描边（垫在彩色轨迹下面，任何底图上都清楚）
final class RouteCasingPolyline: MKPolyline {}

/// 按速度渐变上色的轨迹
final class RouteGradientPolyline: MKPolyline {
    var colors: [UIColor] = []
}

/// 起点 / 终点的小圆点（点一下显示时间、速度、距离）
final class RouteEndpointAnnotation: NSObject, MKAnnotation {
    enum Kind { case start, end }
    let kind: Kind
    let coordinate: CLLocationCoordinate2D
    let title: String?
    let subtitle: String?
    /// 回放时间轴上的时刻
    let playTime: Double

    init(kind: Kind, frame: RouteFrame, title: String, subtitle: String) {
        self.kind = kind
        self.coordinate = frame.coordinate
        self.title = title
        self.subtitle = subtitle
        self.playTime = frame.time
    }
}

/// 轨迹上的打点（点一下显示时间、速度、距离；回放时点一下跳到这个时刻）
final class RouteDotAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let title: String?
    let subtitle: String?
    let playTime: Double
    let band: SpeedBand

    init(frame: RouteFrame, title: String, subtitle: String) {
        self.coordinate = frame.coordinate
        self.title = title
        self.subtitle = subtitle
        self.playTime = frame.time
        self.band = SpeedBand.band(forKmh: frame.speedKmh)
    }
}

/// 回放时移动的箭头
final class PlayheadAnnotation: NSObject, MKAnnotation {
    @objc dynamic var coordinate: CLLocationCoordinate2D

    init(coordinate: CLLocationCoordinate2D) {
        self.coordinate = coordinate
    }
}

/// 回放位置
struct Playhead: Equatable {
    var coordinate: CLLocationCoordinate2D
    /// 行驶方向（度，正北为 0）
    var heading: Double

    static func == (lhs: Playhead, rhs: Playhead) -> Bool {
        lhs.coordinate.latitude == rhs.coordinate.latitude
            && lhs.coordinate.longitude == rhs.coordinate.longitude
            && lhs.heading == rhs.heading
    }
}

/// 尺寸确定后再把轨迹放进视野（SwiftUI 第一次布局前地图大小是 0）
final class RouteMKMapView: MKMapView {
    var pendingFit: (rect: MKMapRect, padding: UIEdgeInsets)?

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, let fit = pendingFit else { return }
        pendingFit = nil
        setVisibleMapRect(fit.rect, edgePadding: fit.padding, animated: false)
    }
}

/// 轨迹地图（MapKit）：
/// 淡化底图 + 白色描边 + 按速度平滑渐变的轨迹，起终点是小圆点；可以显示回放箭头。
struct TrackMapView: UIViewRepresentable {
    let tracks: [RouteTrack]
    /// 轨迹内容的标识，变了才重新画（回放时每帧都会刷新视图，不能每次都重画轨迹）
    let tracksID: String
    var lineWidth: CGFloat = 5
    var interactive: Bool = true
    var edgePadding = UIEdgeInsets(top: 64, left: 36, bottom: 64, right: 36)
    var playhead: Playhead? = nil
    var follow: Bool = false
    /// 轨迹上打点（首页小地图不打）
    var showsDots: Bool = true
    /// 点了某个点：传回它在回放时间轴上的时刻
    var onSelectTime: ((Double) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> RouteMKMapView {
        let map = RouteMKMapView()
        map.delegate = context.coordinator
        let config = MKStandardMapConfiguration(emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = config
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.showsCompass = false
        map.isScrollEnabled = interactive
        map.isZoomEnabled = interactive
        return map
    }

    func updateUIView(_ map: RouteMKMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.lineWidth = lineWidth
        coordinator.onSelectTime = onSelectTime

        if coordinator.tracksID != tracksID {
            coordinator.tracksID = tracksID
            map.removeOverlays(map.overlays)
            map.removeAnnotations(map.annotations)
            coordinator.playheadAnnotation = nil

            var rect = MKMapRect.null
            for track in tracks where track.coordinates.count >= 2 {
                var coords = track.coordinates
                let casing = RouteCasingPolyline(coordinates: &coords, count: coords.count)
                let line = RouteGradientPolyline(coordinates: &coords, count: coords.count)
                line.colors = track.speedsKmh.map { SpeedBand.band(forKmh: $0).uiColor }
                map.addOverlay(casing, level: .aboveRoads)
                map.addOverlay(line, level: .aboveRoads)
                rect = rect.union(line.boundingMapRect)
            }
            // 起终点 + 打点
            let frames = RouteTimeline.frames(for: tracks)
            if let first = frames.first, let last = frames.last {
                let calendar = Calendar.current
                let formatter = calendar.isDate(first.clock, inSameDayAs: last.clock) ? Fmt.playbackClock : Fmt.playbackDayClock
                func subtitle(_ frame: RouteFrame) -> String {
                    "\(Int(frame.speedKmh.rounded())) km/h · 已行驶 \(Fmt.distance(frame.distance))"
                }
                if showsDots {
                    for dot in RouteTimeline.dots(from: frames) {
                        map.addAnnotation(RouteDotAnnotation(frame: dot,
                                                             title: formatter.string(from: dot.clock),
                                                             subtitle: subtitle(dot)))
                    }
                }
                map.addAnnotation(RouteEndpointAnnotation(kind: .start, frame: first,
                                                          title: "起点 \(formatter.string(from: first.clock))",
                                                          subtitle: subtitle(first)))
                map.addAnnotation(RouteEndpointAnnotation(kind: .end, frame: last,
                                                          title: "终点 \(formatter.string(from: last.clock))",
                                                          subtitle: subtitle(last)))
            }
            if !rect.isNull {
                // 很短的行程也留一点范围，不要放大到看不清街道
                let minSize = 600 * MKMapPointsPerMeterAtLatitude(rect.origin.coordinate.latitude)
                if rect.size.width < minSize && rect.size.height < minSize {
                    rect = rect.insetBy(dx: -(minSize - rect.size.width) / 2, dy: -(minSize - rect.size.height) / 2)
                }
                if map.bounds.width > 0 && map.bounds.height > 0 {
                    map.setVisibleMapRect(rect, edgePadding: edgePadding, animated: false)
                } else {
                    map.pendingFit = (rect, edgePadding)
                }
            }
        }

        // 回放箭头
        if let playhead {
            if let annotation = coordinator.playheadAnnotation {
                annotation.coordinate = playhead.coordinate
            } else {
                let annotation = PlayheadAnnotation(coordinate: playhead.coordinate)
                coordinator.playheadAnnotation = annotation
                map.addAnnotation(annotation)
            }
            if let annotation = coordinator.playheadAnnotation,
               let view = map.view(for: annotation) as? PlayheadAnnotationView {
                view.setHeading(playhead.heading)
            }
            coordinator.playheadHeading = playhead.heading
            if follow {
                map.setCenter(playhead.coordinate, animated: false)
            }
        } else if let annotation = coordinator.playheadAnnotation {
            map.removeAnnotation(annotation)
            coordinator.playheadAnnotation = nil
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var tracksID: String?
        var lineWidth: CGFloat = 5
        var playheadAnnotation: PlayheadAnnotation?
        var playheadHeading: Double = 0
        var onSelectTime: ((Double) -> Void)?

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            if let dot = view.annotation as? RouteDotAnnotation {
                onSelectTime?(dot.playTime)
            } else if let endpoint = view.annotation as? RouteEndpointAnnotation {
                onSelectTime?(endpoint.playTime)
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let line = overlay as? RouteGradientPolyline {
                let renderer = MKGradientPolylineRenderer(polyline: line)
                let count = line.colors.count
                if count >= 2 {
                    let locations = (0..<count).map { CGFloat($0) / CGFloat(count - 1) }
                    renderer.setColors(line.colors, locations: locations)
                } else {
                    renderer.strokeColor = line.colors.first ?? SpeedBand.city.uiColor
                }
                renderer.lineWidth = lineWidth
                renderer.lineCap = .round
                renderer.lineJoin = .round
                return renderer
            }
            if let casing = overlay as? RouteCasingPolyline {
                let renderer = MKPolylineRenderer(polyline: casing)
                let dark = mapView.traitCollection.userInterfaceStyle == .dark
                renderer.strokeColor = dark ? UIColor(white: 0.05, alpha: 0.85) : UIColor.white.withAlphaComponent(0.95)
                renderer.lineWidth = lineWidth + 4
                renderer.lineCap = .round
                renderer.lineJoin = .round
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let endpoint = annotation as? RouteEndpointAnnotation {
                let id = endpoint.kind == .start ? "route.start" : "route.end"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: id)
                    ?? MKAnnotationView(annotation: endpoint, reuseIdentifier: id)
                view.annotation = endpoint
                view.image = Self.endpointImage(endpoint.kind)
                view.displayPriority = .required
                view.zPriority = .defaultUnselected
                view.canShowCallout = true
                return view
            }
            if let dot = annotation as? RouteDotAnnotation {
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: "route.dot")
                    ?? MKAnnotationView(annotation: dot, reuseIdentifier: "route.dot")
                view.annotation = dot
                view.image = Self.dotImage(dot.band)
                // 点挤在一起时（缩小地图）系统会自动隐藏一部分，放大后再出现
                view.displayPriority = .defaultLow
                view.collisionMode = .circle
                view.zPriority = .min
                view.canShowCallout = true
                return view
            }
            if let playhead = annotation as? PlayheadAnnotation {
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: "route.playhead") as? PlayheadAnnotationView)
                    ?? PlayheadAnnotationView(annotation: playhead, reuseIdentifier: "route.playhead")
                view.annotation = playhead
                view.setHeading(playheadHeading)
                return view
            }
            return nil
        }

        private static var dotImages: [SpeedBand: UIImage] = [:]

        /// 打点：白底 + 速度颜色的圈（图片比圆点大一圈，方便点中）
        static func dotImage(_ band: SpeedBand) -> UIImage {
            if let cached = dotImages[band] { return cached }
            let size: CGFloat = 22
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
            let image = renderer.image { ctx in
                let dot = CGRect(x: (size - 11) / 2, y: (size - 11) / 2, width: 11, height: 11)
                ctx.cgContext.setShadow(offset: CGSize(width: 0, height: 0.5), blur: 1.5,
                                        color: UIColor.black.withAlphaComponent(0.25).cgColor)
                UIColor.white.setFill()
                UIBezierPath(ovalIn: dot).fill()
                ctx.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
                band.uiColor.setStroke()
                let ring = UIBezierPath(ovalIn: dot.insetBy(dx: 1.5, dy: 1.5))
                ring.lineWidth = 3
                ring.stroke()
            }
            dotImages[band] = image
            return image
        }

        /// 起点绿色、终点红色的小圆点，白边 + 阴影
        static func endpointImage(_ kind: RouteEndpointAnnotation.Kind) -> UIImage {
            let size: CGFloat = 22
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
            return renderer.image { ctx in
                let rect = CGRect(x: 3, y: 3, width: size - 6, height: size - 6)
                ctx.cgContext.setShadow(offset: CGSize(width: 0, height: 1), blur: 3,
                                        color: UIColor.black.withAlphaComponent(0.3).cgColor)
                UIColor.white.setFill()
                UIBezierPath(ovalIn: rect).fill()
                ctx.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
                let color = kind == .start ? SpeedBand.city.uiColor : SpeedBand.fast.uiColor
                color.setFill()
                UIBezierPath(ovalIn: rect.insetBy(dx: 3.5, dy: 3.5)).fill()
            }
        }
    }
}

/// 回放箭头：白色圆底 + 蓝色方向箭头
final class PlayheadAnnotationView: MKAnnotationView {
    private let arrow = UIImageView()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 34, height: 34)
        backgroundColor = .white
        layer.cornerRadius = 17
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 2)
        arrow.image = UIImage(systemName: "location.north.fill",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .bold))
        arrow.tintColor = UIColor(Theme.accent)
        arrow.contentMode = .center
        arrow.frame = bounds
        addSubview(arrow)
        displayPriority = .required
        zPriority = .max
        canShowCallout = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setHeading(_ degrees: Double) {
        arrow.transform = CGAffineTransform(rotationAngle: CGFloat(degrees * .pi / 180))
    }
}

/// 速度图例
struct SpeedLegendView: View {
    var body: some View {
        HStack(spacing: 10) {
            ForEach(SpeedBand.allCases) { band in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(band.color)
                        .frame(width: 14, height: 6)
                    Text(band.label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Text("km/h")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

/// 地图右上角的圆形玻璃按钮（放大、回放）
struct MapCircleButton: View {
    let systemName: String
    let action: () -> Void

    var body: some View {
        // 玻璃不接管触摸（interactive 的玻璃会吃掉点击），整个圆都能点
        Button(action: action) {
            Image(systemName: systemName)
                .font(.body.weight(.semibold))
                .frame(width: 40, height: 40)
                .glassCircle(interactive: false)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

/// 行程详情 / 汇总里的地图：轨迹 + 右上角「放大」「回放」+ 底部图例
struct TripMapPreview: View {
    let tracks: [RouteTrack]
    let tracksID: String
    let onExpand: () -> Void
    let onPlay: () -> Void

    var body: some View {
        TrackMapView(tracks: tracks, tracksID: tracksID)
            .overlay(alignment: .topTrailing) {
                VStack(spacing: 10) {
                    MapCircleButton(systemName: "arrow.up.left.and.arrow.down.right", action: onExpand)
                    MapCircleButton(systemName: "play.fill", action: onPlay)
                }
                .padding(10)
            }
            .overlay(alignment: .bottom) {
                SpeedLegendView()
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassCapsule()
                    .padding(10)
            }
    }
}

// MARK: - 时间轴（回放和打点共用）

/// 时间轴上的一个点
struct RouteFrame {
    /// 回放时间轴上的秒数（多段行程首尾相接，中间的空档跳过）
    let time: Double
    let coordinate: CLLocationCoordinate2D
    let speedKmh: Double
    /// 真实时间
    let clock: Date
    /// 从第一段行程起点开始累计的距离（米）
    let distance: Double
}

enum RouteTimeline {
    static func frames(for tracks: [RouteTrack]) -> [RouteFrame] {
        var frames: [RouteFrame] = []
        var offset = 0.0
        var distance = 0.0
        for track in tracks {
            let count = min(track.coordinates.count, track.times.count, track.speedsKmh.count)
            guard count > 0, let start = track.times.first else { continue }
            for i in 0..<count {
                if let previous = frames.last, i > 0 {
                    distance += Geo.distance(lat1: previous.coordinate.latitude, lon1: previous.coordinate.longitude,
                                             lat2: track.coordinates[i].latitude, lon2: track.coordinates[i].longitude)
                }
                frames.append(RouteFrame(time: offset + max(0, track.times[i].timeIntervalSince(start)),
                                         coordinate: track.coordinates[i],
                                         speedKmh: track.speedsKmh[i],
                                         clock: track.times[i],
                                         distance: distance))
            }
            // 下一段行程紧接着播（空档留 1 秒）
            offset = (frames.last?.time ?? offset) + 1
        }
        return frames
    }

    static let dotIntervals: [Double] = [5, 10, 15, 20, 30, 60, 120, 300, 600, 900, 1800, 3600]

    /// 轨迹打点：每隔相同的时间打一个点，所以开得快的地方点距大、开得慢的地方点距小，一眼能看出快慢。
    /// 时间间隔按总时长自动选（全程大约 120 个点）；停车时同一个地方不重复打，离起终点太近的不打。
    static func dots(from frames: [RouteFrame]) -> [RouteFrame] {
        guard let first = frames.first, let last = frames.last, last.time > 0 else { return [] }
        let target = last.time / 120
        let interval = dotIntervals.first { $0 >= target } ?? dotIntervals[dotIntervals.count - 1]
        func meters(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
            Geo.distance(lat1: a.latitude, lon1: a.longitude, lat2: b.latitude, lon2: b.longitude)
        }
        var result: [RouteFrame] = []
        var nextTime = interval
        var previous = first.coordinate
        for frame in frames {
            guard frame.time >= nextTime else { continue }
            while nextTime <= frame.time {
                nextTime += interval
            }
            guard meters(frame.coordinate, previous) >= 15,
                  meters(frame.coordinate, last.coordinate) >= 20 else { continue }
            result.append(frame)
            previous = frame.coordinate
        }
        return result
    }
}

// MARK: - 回放

/// 轨迹回放：按真实时间（乘倍速）沿轨迹移动。多段行程依次播放，段与段之间的空档跳过。
@MainActor
final class TrackPlayer: NSObject, ObservableObject {
    struct State {
        var playhead: Playhead
        var speedKmh: Double
        var clock: Date
        var distance: Double
    }

    static let rates: [Double] = [1, 2, 5, 10, 20, 30, 60, 120, 300, 600]

    let frames: [RouteFrame]
    let duration: Double
    @Published var time: Double = 0
    @Published private(set) var isPlaying = false
    @Published var rate: Double

    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?

    init(tracks: [RouteTrack]) {
        let frames = RouteTimeline.frames(for: tracks)
        self.frames = frames
        self.duration = frames.last?.time ?? 0
        // 默认倍速：整段大约 30 秒播完
        let target = (frames.last?.time ?? 0) / 30
        _rate = Published(initialValue: Self.rates.first { $0 >= target } ?? Self.rates.last ?? 1)
        super.init()
    }

    var isAtEnd: Bool { time >= duration }

    func play() {
        guard duration > 0 else { return }
        if isAtEnd { time = 0 }
        isPlaying = true
        lastTimestamp = nil
        if link == nil {
            let link = CADisplayLink(target: self, selector: #selector(step(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    func pause() {
        isPlaying = false
        link?.invalidate()
        link = nil
        lastTimestamp = nil
    }

    func toggle() {
        isPlaying ? pause() : play()
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let last = lastTimestamp else {
            lastTimestamp = link.timestamp
            return
        }
        let dt = link.timestamp - last
        lastTimestamp = link.timestamp
        time = min(duration, time + dt * rate)
        if time >= duration {
            pause()
        }
    }

    /// 当前时间所在的位置（相邻两个点之间线性插值）
    var state: State? {
        guard let first = frames.first else { return nil }
        guard frames.count > 1 else {
            return State(playhead: Playhead(coordinate: first.coordinate, heading: 0),
                         speedKmh: first.speedKmh, clock: first.clock, distance: 0)
        }
        // 二分查找：最后一个 time <= 当前时间的点
        var lo = 0
        var hi = frames.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if frames[mid].time <= time { lo = mid } else { hi = mid - 1 }
        }
        let a = frames[lo]
        let b = frames[min(lo + 1, frames.count - 1)]
        let span = b.time - a.time
        let f = span > 0 ? min(1, max(0, (time - a.time) / span)) : 0
        let coordinate = CLLocationCoordinate2D(latitude: a.coordinate.latitude + (b.coordinate.latitude - a.coordinate.latitude) * f,
                                                longitude: a.coordinate.longitude + (b.coordinate.longitude - a.coordinate.longitude) * f)
        return State(playhead: Playhead(coordinate: coordinate, heading: heading(at: lo)),
                     speedKmh: a.speedKmh + (b.speedKmh - a.speedKmh) * f,
                     clock: a.clock.addingTimeInterval(span > 0 ? (time - a.time) : 0),
                     distance: a.distance + (b.distance - a.distance) * f)
    }

    /// 行驶方向：往后找第一段有位移的线段；停车时沿用之前的方向
    private func heading(at index: Int) -> Double {
        var i = index
        while i < frames.count - 1 && i < index + 30 {
            let a = frames[i].coordinate
            let b = frames[i + 1].coordinate
            if Geo.distance(lat1: a.latitude, lon1: a.longitude, lat2: b.latitude, lon2: b.longitude) > 2 {
                return Self.bearing(from: a, to: b)
            }
            i += 1
        }
        i = index
        while i > 0 && i > index - 30 {
            let a = frames[i - 1].coordinate
            let b = frames[i].coordinate
            if Geo.distance(lat1: a.latitude, lon1: a.longitude, lat2: b.latitude, lon2: b.longitude) > 2 {
                return Self.bearing(from: a, to: b)
            }
            i -= 1
        }
        return 0
    }

    static func bearing(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let lat1 = a.latitude * .pi / 180
        let lat2 = b.latitude * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let degrees = atan2(y, x) * 180 / .pi
        return degrees >= 0 ? degrees : degrees + 360
    }

    static func rateLabel(_ rate: Double) -> String {
        "\(Int(rate))×"
    }
}

/// 全屏地图：轨迹 + 回放控制
struct FullScreenTripMap: View {
    let tracks: [RouteTrack]
    let tracksID: String
    var autoplay: Bool = false

    @StateObject private var player: TrackPlayer
    @State private var follow = false
    @State private var resumeAfterScrub = false
    @Environment(\.dismiss) private var dismiss

    init(tracks: [RouteTrack], tracksID: String, autoplay: Bool = false) {
        self.tracks = tracks
        self.tracksID = tracksID
        self.autoplay = autoplay
        _player = StateObject(wrappedValue: TrackPlayer(tracks: tracks))
    }

    private var clockFormatter: DateFormatter {
        tracks.count > 1 ? Fmt.playbackDayClock : Fmt.playbackClock
    }

    var body: some View {
        let state = player.state
        NavigationStack {
            TrackMapView(tracks: tracks,
                         tracksID: tracksID,
                         lineWidth: 6,
                         edgePadding: UIEdgeInsets(top: 48, left: 40, bottom: 240, right: 40),
                         playhead: state?.playhead,
                         follow: follow,
                         onSelectTime: { time in
                             // 点了轨迹上的点：回放跳到那个时刻（正在播就接着播）
                             player.time = min(max(0, time), player.duration)
                         })
                .ignoresSafeArea(edges: .bottom)
                .safeAreaInset(edge: .bottom) {
                    controls(state)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                }
                .navigationTitle("轨迹")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
        }
        .onAppear {
            if autoplay {
                player.play()
            }
        }
        .onDisappear {
            player.pause()
        }
    }

    private func controls(_ state: TrackPlayer.State?) -> some View {
        VStack(spacing: 12) {
            SpeedLegendView()
            HStack(spacing: 12) {
                Button {
                    player.toggle()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3.weight(.semibold))
                        .frame(width: 30, height: 30)
                        .contentTransition(.symbolEffect(.replace))
                }
                .glassButtonStyle(prominent: true)
                .buttonBorderShape(.circle)
                .disabled(player.duration <= 0)

                VStack(alignment: .leading, spacing: 2) {
                    Text(state.map { clockFormatter.string(from: $0.clock) } ?? "--:--:--")
                        .font(.headline.monospacedDigit())
                    Text("\(Int((state?.speedKmh ?? 0).rounded())) km/h · \(Fmt.distance(state?.distance ?? 0))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                Menu {
                    ForEach(TrackPlayer.rates, id: \.self) { rate in
                        Button {
                            player.rate = rate
                        } label: {
                            if rate == player.rate {
                                Label(TrackPlayer.rateLabel(rate), systemImage: "checkmark")
                            } else {
                                Text(TrackPlayer.rateLabel(rate))
                            }
                        }
                    }
                } label: {
                    Text(TrackPlayer.rateLabel(player.rate))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .glassCapsule()
                }
                .buttonStyle(.plain)

                MapCircleButton(systemName: follow ? "location.fill" : "location") {
                    follow.toggle()
                }
            }

            Slider(value: $player.time, in: 0...max(player.duration, 0.1)) { editing in
                if editing {
                    resumeAfterScrub = player.isPlaying
                    player.pause()
                } else if resumeAfterScrub {
                    player.play()
                }
            }
            HStack {
                Text(Self.elapsed(player.time))
                Spacer()
                Text(Self.elapsed(player.duration))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(16)
        .glassCard(cornerRadius: 26)
    }

    /// 行程内经过的时间 "12:03" / "1:02:03"
    static func elapsed(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
