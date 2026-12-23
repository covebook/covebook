// 홈 화면 '읽는 책' 위젯(iOS 17+, 2026-12-02 사용자 시안 · Android app/covebook/readingwidget과 같은 화면 세 가지).
// 앱(Dart services/reading_widget.dart → AppDelegate ReadingWidgetBridge)이 앱 그룹 저장소에 넘긴 값(rw.data, 표지 rw-cover.jpg)을 그린다:
// - 책: 표지 · 제목 · 지은이 · 갈피 단추(흰 바탕 + 회색 선) · 재생 단추 · 앱으로 이동 아이콘(2026-12-03 사용자 '그냥 아이콘으로')
// - 재는 중: 작은 제목 · 흐르는 시계(Text .timer, 위젯이 스스로 센다) · 갈피 · 멈춤
// - 갈피: '‹ 제목'(책으로) · 최근 남긴 문장 · 읽는 중 시간 · ‹ 1/3 ›(화살표는 늘, 하나뿐이면 옅게)
// 재생 · 멈춤은 위젯 시계를 바로 바꾸고(rw.data), 누른 시각을 rw.pending에 남긴다. 앱은 다음에 앞으로 올 때 그대로 따라 한다(ReadingStore).
// 위젯은 앱의 서재 DB를 열 수 없어서(앱 상자 밖) 이렇게 나눴다
import AppIntents
import UIKit
import SwiftUI
import WidgetKit

let readingWidgetGroup = "group.app.covebook"

struct RWBook: Codable {
  let id: String
  let title: String
  let author: String?
  let page: Double?
  let canStart: Bool?
}

struct RWMark: Codable {
  let id: String
  let text: String
  let page: Double?
}

struct RWTimer: Codable {
  var id: String
  var book: String?
  var running: Bool
  var since: Double?
  var acc: Double
}

struct RWData: Codable {
  var book: RWBook?
  var cover: String?
  var noBook: Bool?
  var marks: [RWMark]
  var timer: RWTimer?
}

enum RWStore {
  static var defaults: UserDefaults? { UserDefaults(suiteName: readingWidgetGroup) }

  static func load() -> RWData? {
    guard let s = defaults?.string(forKey: "rw.data"), let d = s.data(using: .utf8) else { return nil }
    return try? JSONDecoder().decode(RWData.self, from: d)
  }

  static func save(_ d: RWData) {
    if let data = try? JSONEncoder().encode(d), let s = String(data: data, encoding: .utf8) { defaults?.set(s, forKey: "rw.data") }
  }

  static var marksMode: Bool {
    get { defaults?.bool(forKey: "rw.marks") ?? false }
    set { defaults?.set(newValue, forKey: "rw.marks") }
  }

  static var index: Int {
    get { defaults?.integer(forKey: "rw.idx") ?? 0 }
    set { defaults?.set(newValue, forKey: "rw.idx") }
  }

  static func cover(_ name: String?) -> UIImage? {
    guard let name, let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: readingWidgetGroup) else { return nil }
    return UIImage(contentsOfFile: dir.appendingPathComponent(name).path)
  }

  /// 위젯에서 누른 재생 · 멈춤(앱이 다음에 앞으로 올 때 따라 한다)
  /// run: 누른 뒤 위젯에 보인 상태(앱이 나중에 따라 할 때 그사이 이미 그 상태면 건너뛴다)
  static func addPending(book: String?, page: Double?, at: Double, run: Bool) {
    var list = defaults?.array(forKey: "rw.pending") as? [[String: Any]] ?? []
    var item: [String: Any] = ["at": at, "run": run]
    if let book { item["book"] = book }
    if let page { item["page"] = page }
    list.append(item)
    defaults?.set(list, forKey: "rw.pending")
  }
}

/// 멈춘 시계: 흐르는 시계(Text .timer)와 같은 모양 '0:07' · '1:02:03'. 시스템 시계는 분 앞에 0을 붙이지 않아,
/// 앱처럼 '00:07'로 적으면 멈출 때마다 글자가 옆으로 튀었다(2026-12-23 시뮬레이터 QA)
func rwClock(_ ms: Double) -> String {
  let t = Int(max(0, ms) / 1000)
  let h = t / 3600, m = (t % 3600) / 60, s = t % 60
  return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

// MARK: 단추(앱 인텐트)

struct ToggleReadingIntent: AppIntent {
  static var title: LocalizedStringResource = "읽기 시작 · 멈추기"
  static var isDiscoverable = false

  func perform() async throws -> some IntentResult {
    guard var d = RWStore.load() else { return .result() }
    let now = Date().timeIntervalSince1970 * 1000
    let book = d.timer != nil ? d.timer?.book : d.book?.id
    if var t = d.timer {
      if t.running {
        t.acc += max(0, now - (t.since ?? now))
        t.running = false
        t.since = nil
      } else {
        t.running = true
        t.since = now
      }
      d.timer = t
    } else {
      d.timer = RWTimer(id: "", book: book, running: true, since: now, acc: 0)
    }
    RWStore.save(d)
    RWStore.addPending(book: book, page: d.book?.page, at: now, run: d.timer?.running ?? true)
    return .result()
  }
}

struct ShowMarksIntent: AppIntent {
  static var title: LocalizedStringResource = "갈피 보기"
  static var isDiscoverable = false

  func perform() async throws -> some IntentResult {
    RWStore.marksMode = true
    RWStore.index = 0
    return .result()
  }
}

struct ShowBookIntent: AppIntent {
  static var title: LocalizedStringResource = "책으로 돌아가기"
  static var isDiscoverable = false

  func perform() async throws -> some IntentResult {
    RWStore.marksMode = false
    return .result()
  }
}

struct MoveMarkIntent: AppIntent {
  static var title: LocalizedStringResource = "갈피 넘기기"
  static var isDiscoverable = false

  @Parameter(title: "방향") var step: Int

  init() { step = 1 }
  init(step: Int) { self.step = step }

  func perform() async throws -> some IntentResult {
    let n = RWStore.load()?.marks.count ?? 0
    if n > 0 { RWStore.index = ((RWStore.index + step) % n + n) % n }
    return .result()
  }
}

// MARK: 타임라인

struct RWEntry: TimelineEntry {
  let date: Date
  let data: RWData?
  let marks: Bool
  let index: Int
}

struct RWProvider: TimelineProvider {
  func placeholder(in context: Context) -> RWEntry {
    RWEntry(date: .now, data: RWData(book: RWBook(id: "", title: "읽는 책", author: "지은이", page: nil, canStart: true), cover: nil, noBook: false, marks: [], timer: nil), marks: false, index: 0)
  }

  func getSnapshot(in context: Context, completion: @escaping (RWEntry) -> Void) {
    completion(context.isPreview ? placeholder(in: context) : entry())
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<RWEntry>) -> Void) {
    // 시계는 Text가 스스로 센다: 앱이 값을 넘기거나 단추를 누를 때만 다시 그린다
    completion(Timeline(entries: [entry()], policy: .never))
  }

  private func entry() -> RWEntry {
    RWEntry(date: .now, data: RWStore.load(), marks: RWStore.marksMode, index: RWStore.index)
  }
}

// MARK: 화면

private extension Color {
  static let rwInk = Color(red: 0x19 / 255, green: 0x1F / 255, blue: 0x28 / 255)
  static let rwGrey700 = Color(red: 0x4E / 255, green: 0x59 / 255, blue: 0x68 / 255)
  static let rwGrey600 = Color(red: 0x6B / 255, green: 0x76 / 255, blue: 0x84 / 255)
  static let rwGrey500 = Color(red: 0x8B / 255, green: 0x95 / 255, blue: 0xA1 / 255)
  static let rwGrey300 = Color(red: 0xD1 / 255, green: 0xD6 / 255, blue: 0xDB / 255)
  static let rwGrey200 = Color(red: 0xE5 / 255, green: 0xE8 / 255, blue: 0xEB / 255)
  static let rwGrey100 = Color(red: 0xF2 / 255, green: 0xF4 / 255, blue: 0xF6 / 255)
  static let rwAccent = Color(red: 0x6C / 255, green: 0x53 / 255, blue: 0x4A / 255)
}

/// 앱으로 이동 아이콘(↗, 글자 없이. 2026-12-03 사용자 '앱으로 이동은 바꾸고 그냥 아이콘으로 넣어')
struct RWOpenIcon: View {
  let url: URL

  var body: some View {
    Link(destination: url) {
      Image(systemName: "arrow.up.right").font(.system(size: 15, weight: .semibold))
        .foregroundStyle(Color.rwGrey700)
        .frame(width: 32, height: 32)
        .contentShape(Rectangle())
    }
    .padding(.top, -6)
    .padding(.trailing, -6)
    .accessibilityLabel("앱으로 이동")
  }
}

/// 재는 시계: 재는 중이면 스스로 흐르고, 멈췄으면 멈춘 값
struct RWClockText: View {
  let timer: RWTimer
  var prefix: String = ""

  var body: some View {
    if timer.running, let since = timer.since {
      let start = Date(timeIntervalSince1970: (since - timer.acc) / 1000)
      (Text(prefix) + Text(start, style: .timer)).monospacedDigit()
    } else {
      Text((prefix.isEmpty ? "" : "멈춤 ") + rwClock(timer.acc)).monospacedDigit()
    }
  }
}

func rwURL(_ path: String, _ book: String?) -> URL {
  var c = URLComponents()
  c.scheme = "chaekjang"
  c.host = "widget"
  c.path = path
  if let book, !book.isEmpty { c.queryItems = [URLQueryItem(name: "book", value: book)] }
  return c.url ?? URL(string: "chaekjang://widget/open")!
}

extension Image {
  /// 틴트 · 투명 홈 화면(iOS 18+)에서도 표지를 원래 색으로(아니면 하얀 칸이 된다)
  @ViewBuilder func rwFullColor() -> some View {
    if #available(iOS 18.0, *) { widgetAccentedRenderingMode(.fullColor) } else { self }
  }
}

struct ReadingWidgetView: View {
  let entry: RWEntry
  @Environment(\.widgetRenderingMode) private var mode

  /// 틴트 · 투명 홈 화면: 색은 버려지고 불투명도만 남는다. 단추 바탕을 옅게 두지 않으면 위의 아이콘과 한 덩어리 흰 칸이 된다(2026-12-23 시뮬레이터 QA)
  private var tinted: Bool { mode != .fullColor }

  var body: some View {
    Group {
      if let d = entry.data, d.book != nil || d.noBook == true {
        if entry.marks, let book = d.book {
          marks(d, book)
        } else {
          bookView(d)
        }
      } else {
        empty(entry.data == nil ? "책장한켠을 열면 읽는 책이 여기에 보여요." : "읽기 목록에 책을 넣으면 여기서 바로 읽을 수 있어요.")
      }
    }
    .containerBackground(.white, for: .widget)
  }

  private func empty(_ text: String) -> some View {
    ZStack(alignment: .topTrailing) {
      Link(destination: rwURL("/open", nil)) {
        Text(text).font(.system(size: 15)).foregroundStyle(Color.rwGrey700)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
          .padding(.trailing, 28)
      }
      RWOpenIcon(url: rwURL("/open", nil))
    }
  }

  private func bookView(_ d: RWData) -> some View {
    let title = d.book?.title ?? "책 없이 읽기"
    let running = d.timer?.running == true
    let canStart = d.timer != nil || d.book?.canStart != false
    return HStack(alignment: .top, spacing: 14) {
      Group {
        if let img = RWStore.cover(d.cover) {
          Image(uiImage: img).resizable().rwFullColor().aspectRatio(contentMode: .fit)
        } else {
          RoundedRectangle(cornerRadius: 4).fill(Color.rwGrey100.opacity(tinted ? 0.2 : 1)).aspectRatio(2.0 / 3.0, contentMode: .fit)
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 4))
      .frame(maxHeight: .infinity, alignment: .top)
      VStack(alignment: .leading, spacing: 2) {
        HStack {
          Spacer()
          RWOpenIcon(url: rwURL("/open", d.book?.id))
        }
        if let t = d.timer {
          Text(title).font(.system(size: 15)).foregroundStyle(Color.rwGrey700).lineLimit(1)
          RWClockText(timer: t).font(.system(size: 34)).foregroundStyle(Color.rwInk).lineLimit(1).minimumScaleFactor(0.6)
        } else {
          Text(title).font(.system(size: 22, weight: .bold)).foregroundStyle(Color.rwInk).lineLimit(2)
          Text(d.book?.author ?? "").font(.system(size: 15)).foregroundStyle(Color.rwGrey500).lineLimit(1)
        }
        Spacer(minLength: 0)
        HStack(spacing: 8) {
          Spacer()
          if d.book != nil {
            Button(intent: ShowMarksIntent()) {
              Image(systemName: "bookmark").font(.system(size: 18)).foregroundStyle(Color.rwInk)
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(tinted ? 0 : 1)))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.rwGrey200.opacity(tinted ? 0.5 : 1), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("갈피 보기")
          }
          let icon = Image(systemName: running ? "pause.fill" : "play.fill").font(.system(size: 18)).foregroundStyle(.white)
            .frame(width: 44, height: 44).background(RoundedRectangle(cornerRadius: 12).fill(Color.rwAccent.opacity(tinted ? 0.3 : 1)))
          if canStart {
            Button(intent: ToggleReadingIntent()) { icon }
              .buttonStyle(.plain)
              .accessibilityLabel(running ? "멈추기" : d.timer != nil ? "이어 읽기" : "읽기 시작")
          } else {
            // 완독한 책은 다시 읽기를 물어야 해서 앱을 연다
            Link(destination: rwURL("/open", d.book?.id)) { icon }.accessibilityLabel("읽기 시작")
          }
        }
      }
    }
  }

  private func marks(_ d: RWData, _ book: RWBook) -> some View {
    let n = d.marks.count
    let i = n == 0 ? 0 : min(max(entry.index, 0), n - 1)
    return VStack(alignment: .leading, spacing: 0) {
      HStack {
        Button(intent: ShowBookIntent()) {
          HStack(spacing: 4) {
            Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
            Text(book.title).font(.system(size: 15)).lineLimit(1)
          }
          .foregroundStyle(Color.rwGrey600)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(book.title), 책으로 돌아가기")
        Spacer()
        RWOpenIcon(url: rwURL("/open", book.id))
      }
      Link(destination: rwURL("/marks", book.id)) {
        Text(n == 0 ? "이 책에 남긴 문장이 아직 없어요." : d.marks[i].text)
          // 앱의 갈피 문장과 같은 명조(quote 16). iOS에는 한글 명조가 없어 앱 글꼴을 위젯에도 넣는다(Info.plist UIAppFonts, tool/add_reading_widget.rb)
          .font(.custom("NotoSerifKR-Regular", fixedSize: 16))
          .foregroundStyle(n == 0 ? Color.rwGrey500 : Color.rwInk)
          .lineLimit(3)
          .frame(maxWidth: .infinity, alignment: .topLeading)
      }
      .padding(.top, 6)
      Spacer(minLength: 0)
      HStack {
        if let t = d.timer {
          RWClockText(timer: t, prefix: "읽는 중 ").font(.system(size: 13)).foregroundStyle(Color.rwGrey500)
        }
        Spacer()
        if n > 0 {
          // 화살표는 늘 둔다(2026-12-03 사용자 '1/1 이거 안 맞는데 < 1/3 > 이런 식으로'): 하나뿐이면 옅게(grey300) 두고 누르지 않는다
          let arrow = n > 1 ? Color.rwGrey600 : Color.rwGrey300
          HStack(spacing: 2) {
            Button(intent: MoveMarkIntent(step: -1)) {
              Image(systemName: "chevron.left").foregroundStyle(arrow).frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .disabled(n <= 1)
            .accessibilityLabel("이전 갈피")
            Text("\(i + 1)/\(n)").font(.system(size: 14)).monospacedDigit().foregroundStyle(Color.rwGrey600)
            Button(intent: MoveMarkIntent(step: 1)) {
              Image(systemName: "chevron.right").foregroundStyle(arrow).frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .disabled(n <= 1)
            .accessibilityLabel("다음 갈피")
          }
        }
      }
      // 화살표 누르는 칸(32)의 빈 자리만큼 내려 문장 세 줄이 들어가게
      .padding(.bottom, -8)
    }
  }
}

@main
struct ReadingWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "ReadingWidget", provider: RWProvider()) { entry in
      ReadingWidgetView(entry: entry)
    }
    .configurationDisplayName("읽는 책")
    .description("읽는 책과 갈피, 독서 시간을 홈 화면에 둬요")
    .supportedFamilies([.systemMedium])
  }
}
