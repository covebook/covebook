// 홈 화면 책장 위젯 세 가지(iOS 17+, 2026-12-23 사용자 'ios랑 안드로이드 둘 다 통일해야지'). 안드로이드 ShelfWidgetProvider와 같은 이름 · 같은 그림이다:
// - 기본형: 흰 카드 안에 책장. 전에 놓은 '읽는 책' 위젯이 이것으로 바뀐다(kind 'ReadingWidget'을 그대로 쓴다)
// - 벽 없이: 책장 칸이 곧 위젯
// - 투명형: 선반 판과 책만. 아이폰은 기본 홈 화면에서 위젯 배경을 비우지 못하고 흰 바탕이 된다(2026-12-23 가상 아이폰 확인). 홈 화면을 '투명'으로 꾸민 때만
//   배경이 유리처럼 비친다. 앱의 '투명 위젯'에서 빈 홈 화면 캡처로 맞추면 그 자리의 배경 그림을 뒤에 깔아 투명해 보인다(sw.bg, 맞추는 동안은 한 가지 색 sw.calibrate)
//   플러스 혜택이다(2026-12-23 사용자 '유료로 바꾸고'): 구독하지 않았으면 안드로이드와 같은 잠금 모양이고 누르면 앱의 스토어가 열린다(sw.cutLocked)
// 칸 그림은 앱이 그려 넘긴다(Dart ui/widget_row_art.dart → AppDelegate ShelfWidgetBridge). 여기서는 위 칸부터 이어 붙여 위젯을 채운다:
// 가로로 긴 위젯은 한 칸, 네모난 큰 위젯은 두 칸. 책을 누르면 그 칸 자리에 읽기 화면(ReadingCard)이 뜨고 '‹ 책장'으로 돌아온다. 다른 곳은 앱을 연다
import SwiftUI
import UIKit
import WidgetKit

enum SWKind: String {
  case frame, niche, cut

  var name: String {
    switch self {
    case .frame: return "기본형"
    case .niche: return "벽 없이"
    case .cut: return "투명형"
    }
  }

  var about: String {
    switch self {
    case .frame: return "흰 테를 두른 책장을 홈 화면에 둬요"
    case .niche: return "테 없이 책장 칸만 홈 화면에 둬요"
    case .cut: return "선반과 책만 둬요. 앱의 내 정보 › 투명 위젯에서 배경을 맞춰요"
    }
  }

  /// 위젯을 고르는 화면의 그림(안드로이드와 같은 시안 그림)
  var preview: String { "shelf_widget_\(rawValue)_preview" }
}

/// 앱이 넘긴 칸 하나. safe: 가운데에서 꼭 남겨야 하는 폭(px), hits: [[책 id, 왼, 위, 오른, 아래], …](칸 그림 px)
struct SWRow: Codable {
  let path: String
  let cut: String
  let key: String
  let height: Double
  let safe: Double
  let hits: String

  var places: [(book: String, rect: CGRect)] {
    guard let list = (try? JSONSerialization.jsonObject(with: Data(hits.utf8))) as? [[Any]] else { return [] }
    return list.compactMap { h in
      guard h.count == 5, let id = h[0] as? String else { return nil }
      let v = h[1...4].map { ($0 as? NSNumber)?.doubleValue ?? 0 }
      return (id, CGRect(x: v[0], y: v[1], width: v[2] - v[0], height: v[3] - v[1]))
    }
  }
}

enum SWStore {
  static func rows() -> [SWRow] {
    guard let s = RWStore.defaults?.string(forKey: "sw.rows") else { return [] }
    return (try? JSONDecoder().decode([SWRow].self, from: Data(s.utf8))) ?? []
  }

  static var calibrate: Bool { RWStore.defaults?.bool(forKey: "sw.calibrate") ?? false }

  /// 투명형이 잠겼는지(결제를 켠 앱에서 구독하지 않음. 앱이 알린다)
  static var cutLocked: Bool { RWStore.defaults?.bool(forKey: "sw.cutLocked") ?? false }

  /// 맞춰 둔 배경(그 크기의 투명 위젯)
  static func backdrop(_ slot: String) -> UIImage? {
    guard let dir = RWStore.dir, let name = RWStore.defaults?.string(forKey: "sw.bg.\(slot)") else { return nil }
    return UIImage(contentsOfFile: dir.appendingPathComponent("shelf-backdrop").appendingPathComponent(name).path)
  }

  static func image(_ name: String) -> UIImage? {
    guard let dir = RWStore.dir else { return nil }
    return UIImage(contentsOfFile: dir.appendingPathComponent("shelf-widget").appendingPathComponent(name).path)
  }
}

/// 위젯 크기로 만든 그림과 책 누르는 자리 · 칸 자리(위젯 좌표)
struct SWArt {
  struct Hit: Identifiable {
    let id: String
    let book: String
    let row: Int
    let rect: CGRect
  }

  let image: UIImage
  let hits: [Hit]
  /// 칸마다 위 · 아래 끝(첫 칸은 위젯 위 끝부터, 마지막 칸은 아래 끝까지)
  let bands: [(top: CGFloat, bottom: CGFloat)]
  /// 칸마다 선반 판 앞면의 위 · 아래 끝
  let planks: [(top: CGFloat, bottom: CGFloat)]
}

enum SWRenderer {
  private static let scale: CGFloat = 3
  /// 기본형 흰 테 폭과 안쪽 칸 모서리. 바깥 모서리는 아이폰이 정한 둥근 모양이다
  private static let frame: CGFloat = 10
  private static let innerCorner: CGFloat = 8
  /// 투명형은 양옆과 아래를 이만큼 들여 판 끝이 아이폰의 둥근 모서리에 깎이지 않게 한다(2026-12-23 사용자 '밑에 선반이 곡선에 안 짤리게').
  /// 가상 아이폰 캡처에서 잰 최소가 8.3
  private static let cutInset: CGFloat = 10
  /// 벽 없이는 폭을 다 쓰니 맨 아래 판을 곡선 위로 올리고 그 아래로 벽을 잇는다(2026-12-23 사용자 '투명 말고도 다른 것도 그런식으로')
  private static let nicheLift: CGFloat = 18
  /// 판 앞면 높이(칸 그림 폭의 비율)
  private static let plankFront: CGFloat = 0.0295

  private static func context(_ size: CGSize, _ scale: CGFloat) -> UIGraphicsImageRenderer {
    let f = UIGraphicsImageRendererFormat()
    f.scale = scale
    f.opaque = false
    f.preferredRange = .standard
    return UIGraphicsImageRenderer(size: size, format: f)
  }

  static func render(size: CGSize, count: Int, kind: SWKind) -> SWArt? {
    let rows = Array(SWStore.rows().prefix(count))
    guard !rows.isEmpty, size.width > 0, size.height > 0 else { return nil }
    // 1. 칸들을 이어 붙인다(그림 px 그대로 이어야 칸 사이에 줄이 생기지 않는다)
    var width: CGFloat = 0
    let heights = rows.map { CGFloat($0.height) }
    let total = heights.reduce(0, +)
    guard let first = SWStore.image(kind == .cut ? rows[0].cut : rows[0].path) else { return nil }
    width = first.size.width * first.scale
    let tall = context(CGSize(width: width, height: total), 1).image { _ in
      var y: CGFloat = 0
      for (i, r) in rows.enumerated() {
        autoreleasepool {
          SWStore.image(kind == .cut ? r.cut : r.path)?.draw(in: CGRect(x: 0, y: y, width: width, height: heights[i]))
        }
        y += heights[i]
      }
    }
    // 2. 자리: 위젯(기본형은 흰 테 안, 투명형은 둥근 모서리 안쪽, 벽 없이는 곡선 위)을 채운다. 그림이 더 길면 양옆 벽을 책이 잘리지 않는 데까지 자르고, 모자라면 책 위 빈 곳을 조금 자른다
    var box = CGRect(origin: .zero, size: size)
    if kind == .frame { box = box.insetBy(dx: frame, dy: frame) }
    if kind == .cut { box = CGRect(x: cutInset, y: 0, width: size.width - cutInset * 2, height: size.height - cutInset) }
    if kind == .niche { box.size.height -= nicheLift }
    var src = CGRect(x: 0, y: 0, width: width, height: total)
    var dst = box
    let want = box.width / box.height
    if width / total > want {
      let w = max(total * want, rows.map { CGFloat($0.safe) }.max() ?? width)
      src = CGRect(x: (width - w) / 2, y: 0, width: w, height: total)
      let h = box.width * total / w
      // 기본형 말고는 맨 아래 판이 늘 아래에 닿는다
      dst = CGRect(x: box.minX, y: kind == .frame ? box.minY + (box.height - h) / 2 : box.maxY - h, width: box.width, height: h)
    } else {
      let keep = max(width / want, total - heights[0] * 0.08)
      src = CGRect(x: 0, y: total - keep, width: width, height: keep)
      let w = box.height * width / keep
      dst = CGRect(x: box.minX + (box.width - w) / 2, y: box.minY, width: w, height: box.height)
    }
    let s = dst.width / src.width
    let place = CGRect(x: dst.minX - src.minX * s, y: dst.minY - src.minY * s, width: width * s, height: total * s)
    let out = context(size, scale).image { c in
      c.cgContext.interpolationQuality = .high
      if kind == .niche, let last = rows.last {
        autoreleasepool { wall(c.cgContext, last, width: width, from: place.minX, s: s, to: CGRect(x: 0, y: dst.maxY - 1, width: size.width, height: size.height - dst.maxY + 1)) }
      }
      if kind == .frame { UIBezierPath(roundedRect: dst, cornerRadius: innerCorner).addClip() } else { c.clip(to: dst) }
      tall.draw(in: place)
    }
    // 3. 책 누르는 자리와 칸 자리
    var hits: [SWArt.Hit] = []
    var bands: [(top: CGFloat, bottom: CGFloat)] = []
    var planks: [(top: CGFloat, bottom: CGFloat)] = []
    var y: CGFloat = 0
    for (i, r) in rows.enumerated() {
      let top = place.minY + y * s, bottom = place.minY + (y + heights[i]) * s
      bands.append((i == 0 ? 0 : top, i == rows.count - 1 ? size.height : bottom))
      planks.append((bottom - width * plankFront * s, bottom))
      for p in r.places {
        let rect = CGRect(x: place.minX + p.rect.minX * s, y: top + p.rect.minY * s, width: p.rect.width * s, height: p.rect.height * s).intersection(dst)
        if !rect.isNull, rect.width >= 2, rect.height >= 2 { hits.append(.init(id: "\(i)-\(p.book)", book: p.book, row: i, rect: rect)) }
      }
      y += heights[i]
    }
    return SWArt(image: out, hits: hits, bands: bands, planks: planks)
  }

  /// 맨 아래 판 밑의 벽: 판 바로 밑에서 시작하는 칸 그림의 위쪽(그늘 → 벽)을 그대로 쓴다. 책이 없는 양옆은 제 크기로, 책이 있는 가운데는 그 안쪽 끝 색을 이어 채운다
  private static func wall(_ g: CGContext, _ row: SWRow, width: CGFloat, from x0: CGFloat, s: CGFloat, to rect: CGRect) {
    guard let art = SWStore.image(row.path)?.cgImage, rect.height > 0 else { return }
    let side = max(2, ((width - CGFloat(row.safe)) / 2).rounded(.down)), tall = (rect.height / s).rounded(.up)
    func part(_ x: CGFloat, _ w: CGFloat) -> UIImage? { art.cropping(to: CGRect(x: x, y: 0, width: w, height: tall)).map { UIImage(cgImage: $0) } }
    let at = { (x: CGFloat, w: CGFloat) in CGRect(x: x0 + x * s, y: rect.minY, width: w * s, height: tall * s) }
    g.saveGState()
    g.clip(to: rect)
    // 가운데: 왼쪽 끝 색과 오른쪽 끝 색을 두 점으로 이어 늘린다
    let two = context(CGSize(width: 2, height: tall), 1).image { _ in
      part(side - 1, 1)?.draw(in: CGRect(x: 0, y: 0, width: 1, height: tall))
      part(width - side, 1)?.draw(in: CGRect(x: 1, y: 0, width: 1, height: tall))
    }
    two.draw(in: at(side - 2, width - side * 2 + 4))
    part(0, side)?.draw(in: at(0, side))
    part(width - side, side)?.draw(in: at(width - side, side))
    g.restoreGState()
  }

  /// 흰 원 위 자물쇠(안드로이드 ShelfWidgetRenderer.lock · 앱 home/lock_icon과 같은 모양 · 색, 32×40 기준). 그림이라야 투명 · 색조 홈 화면에서도 색이 남는다
  static let lock: UIImage = context(CGSize(width: 52, height: 52), scale).image { c in
    let g = c.cgContext, k: CGFloat = 0.72
    UIColor(white: 1, alpha: 0.92).setFill()
    g.fillEllipse(in: CGRect(x: 0, y: 0, width: 52, height: 52))
    g.translateBy(x: 26 - 16 * k, y: 26 - 21 * k)
    g.scaleBy(x: k, y: k)
    let ink = UIColor(red: 0x3F / 255, green: 0x43 / 255, blue: 0x47 / 255, alpha: 1)
    let bow = UIBezierPath()
    bow.move(to: CGPoint(x: 8.5, y: 19))
    bow.addLine(to: CGPoint(x: 8.5, y: 11.5))
    bow.addArc(withCenter: CGPoint(x: 16, y: 11.5), radius: 7.5, startAngle: .pi, endAngle: 0, clockwise: true)
    bow.addLine(to: CGPoint(x: 23.5, y: 19))
    bow.lineWidth = 3.6
    ink.setStroke()
    bow.stroke()
    ink.setFill()
    UIBezierPath(roundedRect: CGRect(x: 2.5, y: 16.5, width: 27, height: 22), cornerRadius: 5.5).fill()
    UIColor(red: 0xF4 / 255, green: 0xF3 / 255, blue: 0xF2 / 255, alpha: 1).setFill()
    g.fillEllipse(in: CGRect(x: 12.9, y: 22.4, width: 6.2, height: 6.2))
    UIBezierPath(roundedRect: CGRect(x: 14.5, y: 25.5, width: 3, height: 6.5), cornerRadius: 1.5).fill()
  }
}

// MARK: 타임라인

struct SWEntry: TimelineEntry {
  let date: Date
  let kind: SWKind
  let slot: String
  let size: CGSize
  let art: SWArt?
  let data: RWData?
  let state: RWState
  /// 투명형: 배경을 맞추는 중이면 칠할 색, 맞춰 둔 배경 그림
  let mark: Color?
  let backdrop: UIImage?
  /// 투명형이 구독으로 잠겼다
  let locked: Bool
  /// 위젯을 고르는 화면(아직 책장을 받지 않았으면 시안 그림)
  let preview: Bool
}

struct SWProvider: TimelineProvider {
  let kind: SWKind

  func placeholder(in context: Context) -> SWEntry { entry(context, preview: true) }

  func getSnapshot(in context: Context, completion: @escaping (SWEntry) -> Void) { completion(entry(context, preview: context.isPreview)) }

  // 시계는 Text가 스스로 센다: 앱이 값을 넘기거나 단추를 누를 때만 다시 그린다
  func getTimeline(in context: Context, completion: @escaping (Timeline<SWEntry>) -> Void) {
    completion(Timeline(entries: [entry(context, preview: false)], policy: .never))
  }

  private func entry(_ context: Context, preview: Bool) -> SWEntry {
    let large = context.family == .systemLarge
    let slot = "\(kind.rawValue)-\(large ? "l" : "m")"
    let data = RWStore.load()
    var state = preview ? RWState() : RWStore.state(slot)
    // 앱이 그 책을 넘기지 않았으면(칸에서 빠졌으면) 책장으로 돌아간다
    if let b = state.book, data?.books[b] == nil { state = RWState() }
    if state.book == nil { state.mode = .shelf }
    let cut = kind == .cut && !preview, locked = cut && SWStore.cutLocked
    if locked { state = RWState(); state.mode = .shelf }
    return SWEntry(date: .now, kind: kind, slot: slot, size: context.displaySize,
                   art: SWRenderer.render(size: context.displaySize, count: large ? 2 : 1, kind: kind),
                   data: data, state: state,
                   mark: cut && !locked && SWStore.calibrate ? (large ? Color(red: 0, green: 200 / 255, blue: 1) : Color(red: 1, green: 0, blue: 180 / 255)) : nil,
                   backdrop: cut && !locked ? SWStore.backdrop(slot) : nil, locked: locked, preview: preview)
  }
}

// MARK: 화면

struct ShelfWidgetView: View {
  let entry: SWEntry
  @Environment(\.widgetRenderingMode) private var mode

  private var card: (id: String, book: RWBook, data: RWData)? {
    guard entry.state.mode != .shelf, let id = entry.state.book, let data = entry.data, let book = data.books[id] else { return nil }
    return (id, book, data)
  }

  /// 읽기 화면을 얹을 칸. 한 칸짜리 위젯이거나 그 책 칸이 보이지 않으면 nil(위젯 전체가 읽기 화면)
  private var row: Int? {
    guard let art = entry.art, art.bands.count > 1, let id = card?.id else { return nil }
    return art.hits.first { $0.book == id }?.row
  }

  var body: some View {
    ZStack(alignment: .topLeading) {
      if entry.mark != nil {
        Text("이 화면을 캡처해 주세요").font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let c = card, row == nil {
        reading(c)
      } else if let art = entry.art {
        if entry.locked { locked(art) } else { shelf(art) }
      } else {
        empty
      }
    }
    .frame(width: entry.size.width, height: entry.size.height, alignment: .topLeading)
    .widgetURL(entry.locked && entry.art != nil ? rwURL("store") : rwURL("open", card?.id))
    .containerBackground(for: .widget) {
      if let mark = entry.mark {
        mark
      } else if entry.kind == .cut, card == nil || row != nil, entry.art != nil {
        if let b = entry.backdrop { Image(uiImage: b).resizable() } else { Color.clear }
      } else {
        Color.white
      }
    }
  }

  private func reading(_ c: (id: String, book: RWBook, data: RWData)) -> some View {
    ReadingCard(slot: entry.slot, bookId: c.id, book: c.book, data: c.data, state: entry.state, width: entry.size.width)
  }

  private func shelf(_ art: SWArt) -> some View {
    ZStack(alignment: .topLeading) {
      Image(uiImage: art.image).resizable().rwFullColor()
        .frame(width: entry.size.width, height: entry.size.height)
        .mask { visible(art) }
        .accessibilityLabel("나의 책장")
      ForEach(art.hits.filter { $0.row != row }) { h in
        hit(h).frame(width: h.rect.width, height: h.rect.height).offset(x: h.rect.minX, y: h.rect.minY)
      }
      if let c = card, let row {
        let band = art.bands[row]
        reading(c)
          .background(RoundedRectangle(cornerRadius: 16).fill(.white.opacity(mode == .fullColor ? 1 : 0.15)))
          .frame(width: entry.size.width, height: band.bottom - band.top)
          .offset(y: band.top)
      }
    }
  }

  /// 잠긴 투명형(안드로이드 ShelfWidgetRenderer.renderLocked와 같은 모양): 책은 흐리게, 판 앞면은 또렷하게, 가운데 자물쇠. 책마다 누르는 자리는 두지 않는다
  private func locked(_ art: SWArt) -> some View {
    let sharp = Image(uiImage: art.image).resizable().rwFullColor().frame(width: entry.size.width, height: entry.size.height)
    return ZStack(alignment: .topLeading) {
      // 흐림이 위젯 위 끝에서 잘린 줄처럼 보이지 않게 옅어지게
      sharp.blur(radius: 5).mask {
        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 10 / max(entry.size.height, 11))], startPoint: .top, endPoint: .bottom)
      }
      sharp.mask(alignment: .topLeading) {
        ZStack(alignment: .topLeading) {
          ForEach(art.planks.indices, id: \.self) { i in
            Rectangle().frame(height: max(0, art.planks[i].bottom - art.planks[i].top)).offset(y: art.planks[i].top)
          }
        }
      }
      Image(uiImage: SWRenderer.lock).rwFullColor()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .offset(y: -((art.planks.last.map { $0.bottom - $0.top }) ?? 0) / 2)
    }
    .frame(width: entry.size.width, height: entry.size.height)
    .clipped()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("잠긴 투명 책장 위젯, 눌러서 스토어 열기")
  }

  /// 읽기 화면을 얹은 칸의 책장 그림은 지운다(그대로 두면 읽기 화면 둥근 모서리 밖으로 선반 끝이 삐져나온다)
  private func visible(_ art: SWArt) -> some View {
    let band = row.map { art.bands[$0] }
    return VStack(spacing: 0) {
      Rectangle().frame(height: band?.top ?? entry.size.height)
      Color.clear.frame(height: band.map { $0.bottom - $0.top } ?? 0)
      Rectangle().frame(height: band.map { max(0, entry.size.height - $0.bottom) } ?? 0)
    }
  }

  /// 책마다 누르는 자리(보이지 않는 칸). 앱이 그 책을 넘겨 두었으면 읽기 화면으로, 아니면 앱의 그 책으로
  @ViewBuilder private func hit(_ h: SWArt.Hit) -> some View {
    let area = Color.white.opacity(0.001).contentShape(Rectangle())
    if let b = entry.data?.books[h.book] {
      Button(intent: OpenBookIntent(slot: entry.slot, book: h.book)) { area }
        .buttonStyle(.plain)
        .accessibilityLabel(b.title)
    } else {
      Link(destination: rwURL("open", h.book)) { area }.accessibilityLabel("책")
    }
  }

  @ViewBuilder private var empty: some View {
    if entry.preview, let url = Bundle.main.url(forResource: entry.kind.preview, withExtension: "webp"), let img = UIImage(contentsOfFile: url.path) {
      Image(uiImage: img).resizable().rwFullColor().aspectRatio(contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      Text("앱을 열면 책장이 보여요.").font(.system(size: 15)).foregroundStyle(Color.rwGrey700)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

private func shelfConfiguration(_ id: String, _ kind: SWKind) -> some WidgetConfiguration {
  StaticConfiguration(kind: id, provider: SWProvider(kind: kind)) { ShelfWidgetView(entry: $0) }
    .configurationDisplayName(kind.name)
    .description(kind.about)
    .supportedFamilies([.systemMedium, .systemLarge])
    .contentMarginsDisabled()
}

struct ShelfFrameWidget: Widget {
  var body: some WidgetConfiguration { shelfConfiguration("ReadingWidget", .frame) }
}

struct ShelfNicheWidget: Widget {
  var body: some WidgetConfiguration { shelfConfiguration("ShelfNicheWidget", .niche) }
}

struct ShelfCutWidget: Widget {
  var body: some WidgetConfiguration { shelfConfiguration("ShelfCutWidget", .cut) }
}

@main
struct CovebookWidgets: WidgetBundle {
  var body: some Widget {
    ShelfFrameWidget()
    ShelfNicheWidget()
    ShelfCutWidget()
  }
}
