// 책장 위젯(ShelfWidget.swift)에서 책을 누르면 그 자리에 뜨는 읽기 화면(iOS 17+). 안드로이드 ReadingCard와 같은 화면 · 같은 약속이다
// (2026-12-23 사용자 'ios랑 안드로이드 둘 다 통일해야지'. 전에는 따로 놓는 '읽는 책' 위젯이었다):
// - 책: '‹ 책장' · 표지 · 제목 · 지은이 · 갈피 단추 · 재생 단추 · 앱으로 이동 아이콘
// - 재는 중(그 책을 재고 있을 때): 작은 제목 · 흐르는 시계(Text .timer, 위젯이 스스로 센다) · 스피커와 소리 이름 · 갈피 · 멈춤
// - 갈피: '‹ 제목'(책으로) · 최근 남긴 문장 · 읽는 중 시간 · ‹ 1/3 ›(화살표는 늘, 하나뿐이면 옅게)
// 다른 책을 재는 중이거나 완독한 책이면 재생은 앱을 연다(바꿔 읽기 · 다시 읽기를 앱이 묻는다).
// 값은 앱(Dart services/reading_widget.dart → AppDelegate ReadingWidgetBridge)이 앱 그룹 저장소 rw.data에 넘긴다.
// 위젯은 앱의 서재 DB를 열 수 없어서(앱 상자 밖) 재생 · 멈춤 · 소리는 위젯 값을 바로 바꾸고, 누른 것을 rw.pending에 남긴 뒤 앱을 부른다(ring).
// 앱이 살아 있으면(소리가 나는 중) 바로, 아니면 다음에 앞으로 올 때 누른 시각대로 따라 한다(ReadingStore)
import AppIntents
import SwiftUI
import UIKit
import WidgetKit

let readingWidgetGroup = "group.app.covebook"

struct RWMark: Codable {
  let id: String
  let text: String
  let page: Double?
}

struct RWBook: Codable {
  let title: String
  let author: String?
  let page: Double?
  let canStart: Bool?
  let cover: String?
  let marks: [RWMark]?
}

struct RWScene: Codable {
  let id: String
  let name: String
}

/// 지금 나는 소리(now, 없으면 꺼짐)와 스피커가 도는 차례(all)
struct RWSound: Codable {
  var now: String?
  var all: [RWScene]?

  var current: RWScene? { all?.first { $0.id == now } }

  /// 꺼짐 → 첫 소리 → 다음 소리 → … 마지막 소리 다음은 꺼짐(nil)
  var next: RWScene? {
    guard let all, !all.isEmpty else { return nil }
    guard let now, let i = all.firstIndex(where: { $0.id == now }) else { return all[0] }
    return i + 1 < all.count ? all[i + 1] : nil
  }
}

struct RWTimer: Codable {
  var id: String
  var book: String?
  var running: Bool
  var since: Double?
  var acc: Double
  var sound: RWSound?
}

struct RWData: Codable {
  var v: Int?
  var books: [String: RWBook]
  var timer: RWTimer?
}

/// 위젯이 보이는 화면. 같은 종류 · 같은 크기의 위젯은 함께 바뀐다(iOS는 놓인 위젯을 하나씩 가려 주지 않는다)
struct RWState {
  enum Mode: String { case shelf, book, marks }
  var mode: Mode = .shelf
  var book: String?
  var index = 0
}

enum RWStore {
  static var defaults: UserDefaults? { UserDefaults(suiteName: readingWidgetGroup) }
  static var dir: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: readingWidgetGroup) }

  static func load() -> RWData? {
    guard let s = defaults?.string(forKey: "rw.data") else { return nil }
    return try? JSONDecoder().decode(RWData.self, from: Data(s.utf8))
  }

  static func save(_ d: RWData) {
    if let data = try? JSONEncoder().encode(d) { defaults?.set(String(decoding: data, as: UTF8.self), forKey: "rw.data") }
  }

  static func cover(_ name: String?) -> UIImage? {
    guard let name, let dir else { return nil }
    return UIImage(contentsOfFile: dir.appendingPathComponent(name).path)
  }

  static func state(_ slot: String) -> RWState {
    let d = defaults
    return RWState(mode: RWState.Mode(rawValue: d?.string(forKey: "sw.mode.\(slot)") ?? "") ?? .shelf, book: d?.string(forKey: "sw.book.\(slot)"), index: d?.integer(forKey: "sw.idx.\(slot)") ?? 0)
  }

  static func set(_ slot: String, _ s: RWState) {
    defaults?.set(s.mode.rawValue, forKey: "sw.mode.\(slot)")
    defaults?.set(s.book, forKey: "sw.book.\(slot)")
    defaults?.set(s.index, forKey: "sw.idx.\(slot)")
  }

  static func addPending(_ item: [String: Any]) {
    var list = defaults?.array(forKey: "rw.pending") as? [[String: Any]] ?? []
    list.append(item)
    defaults?.set(list, forKey: "rw.pending")
  }

  /// 앱이 아직 가져가지 않은 소리 누름이 있으면 지우고 true
  static func dropPendingSound() -> Bool {
    let list = defaults?.array(forKey: "rw.pending") as? [[String: Any]] ?? []
    let rest = list.filter { $0["sound"] == nil }
    if rest.count == list.count { return false }
    defaults?.set(rest, forKey: "rw.pending")
    return true
  }

  /// 앱 부르기(앱이 살아 있으면 rw.pending을 바로 가져간다)
  static func ring() {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName("app.covebook.rw.pending" as CFString), nil, nil, true)
  }
}

/// 멈춘 시계: 흐르는 시계(Text .timer)와 같은 모양 '0:07' · '1:02:03'. 시스템 시계는 분 앞에 0을 붙이지 않아,
/// 앱처럼 '00:07'로 적으면 멈출 때마다 글자가 옆으로 튀었다(2026-12-23 시뮬레이터 QA)
func rwClock(_ ms: Double) -> String {
  let t = Int(max(0, ms) / 1000)
  let h = t / 3600, m = (t % 3600) / 60, s = t % 60
  return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

// MARK: 단추(앱 인텐트). slot: 어느 위젯인지(종류-크기)

struct OpenBookIntent: AppIntent {
  static var title: LocalizedStringResource = "책 펼치기"
  static var isDiscoverable = false
  @Parameter(title: "위젯") var slot: String
  @Parameter(title: "책") var book: String

  init() {}
  init(slot: String, book: String) {
    self.slot = slot
    self.book = book
  }

  func perform() async throws -> some IntentResult {
    RWStore.set(slot, RWState(mode: .book, book: book))
    return .result()
  }
}

/// '‹ 책장'(shelf) · 갈피 보기(marks) · '‹ 제목'(book)
struct ShowIntent: AppIntent {
  static var title: LocalizedStringResource = "위젯 화면 바꾸기"
  static var isDiscoverable = false
  @Parameter(title: "위젯") var slot: String
  @Parameter(title: "화면") var mode: String

  init() {}
  init(slot: String, mode: RWState.Mode) {
    self.slot = slot
    self.mode = mode.rawValue
  }

  func perform() async throws -> some IntentResult {
    var s = RWStore.state(slot)
    s.mode = RWState.Mode(rawValue: mode) ?? .shelf
    if s.mode == .marks { s.index = 0 }
    RWStore.set(slot, s)
    return .result()
  }
}

struct MoveMarkIntent: AppIntent {
  static var title: LocalizedStringResource = "갈피 넘기기"
  static var isDiscoverable = false
  @Parameter(title: "위젯") var slot: String
  @Parameter(title: "방향") var step: Int

  init() {}
  init(slot: String, step: Int) {
    self.slot = slot
    self.step = step
  }

  func perform() async throws -> some IntentResult {
    var s = RWStore.state(slot)
    let n = s.book.flatMap { RWStore.load()?.books[$0]?.marks?.count } ?? 0
    if n > 0 {
      s.index = ((s.index + step) % n + n) % n
      RWStore.set(slot, s)
    }
    return .result()
  }
}

struct ToggleReadingIntent: AppIntent {
  static var title: LocalizedStringResource = "읽기 시작 · 멈추기"
  static var isDiscoverable = false
  @Parameter(title: "책") var book: String

  init() {}
  init(book: String) { self.book = book }

  func perform() async throws -> some IntentResult {
    guard var d = RWStore.load(), let info = d.books[book], d.timer == nil || d.timer?.book == book else { return .result() }
    let now = Date().timeIntervalSince1970 * 1000
    var t = d.timer ?? RWTimer(id: "", book: book, running: false, since: nil, acc: 0, sound: nil)
    if t.running {
      t.acc += max(0, now - (t.since ?? now))
      t.running = false
      t.since = nil
    } else {
      t.running = true
      t.since = now
    }
    d.timer = t
    RWStore.save(d)
    // run: 누른 뒤 위젯에 보인 상태(앱이 나중에 따라 할 때 그사이 이미 그 상태면 건너뛴다)
    var item: [String: Any] = ["at": now, "run": t.running, "book": book]
    if let page = info.page { item["page"] = page }
    RWStore.addPending(item)
    RWStore.ring()
    WidgetCenter.shared.reloadAllTimelines()
    return .result()
  }
}

/// 스피커(소리가 나는 동안): 다음 소리로, 마지막 다음은 끔. 앱이 꺼져 소리도 이미 멎었으면 꺼짐으로만 고친다(다음에 누르면 앱을 열어 켠다)
struct NextSoundIntent: AppIntent {
  static var title: LocalizedStringResource = "소리 바꾸기"
  static var isDiscoverable = false
  @Parameter(title: "책") var book: String

  init() {}
  init(book: String) { self.book = book }

  func perform() async throws -> some IntentResult {
    guard var d = RWStore.load(), var t = d.timer, t.book == book, var sound = t.sound, sound.current != nil else { return .result() }
    sound.now = sound.next?.id
    t.sound = sound
    d.timer = t
    RWStore.save(d)
    RWStore.addPending(["at": Date().timeIntervalSince1970 * 1000, "sound": sound.now ?? ""])
    RWStore.ring()
    try? await Task.sleep(nanoseconds: 700_000_000)
    if RWStore.dropPendingSound() {
      sound.now = nil
      t.sound = sound
      d.timer = t
      RWStore.save(d)
    }
    WidgetCenter.shared.reloadAllTimelines()
    return .result()
  }
}

// MARK: 화면

extension Color {
  static let rwInk = Color(red: 0x19 / 255, green: 0x1F / 255, blue: 0x28 / 255)
  static let rwGrey700 = Color(red: 0x4E / 255, green: 0x59 / 255, blue: 0x68 / 255)
  static let rwGrey600 = Color(red: 0x6B / 255, green: 0x76 / 255, blue: 0x84 / 255)
  static let rwGrey500 = Color(red: 0x8B / 255, green: 0x95 / 255, blue: 0xA1 / 255)
  static let rwGrey300 = Color(red: 0xD1 / 255, green: 0xD6 / 255, blue: 0xDB / 255)
  static let rwGrey200 = Color(red: 0xE5 / 255, green: 0xE8 / 255, blue: 0xEB / 255)
  static let rwGrey100 = Color(red: 0xF2 / 255, green: 0xF4 / 255, blue: 0xF6 / 255)
  static let rwAccent = Color(red: 0x6C / 255, green: 0x53 / 255, blue: 0x4A / 255)
}

/// 위젯에서 앱 열기. path: open(그 책을 맨 앞에) · marks(그 책 갈피) · play(앱에서 시작) · sound(소리를 켠 타이머) · store(스토어)
func rwURL(_ path: String, _ book: String? = nil) -> URL {
  var c = URLComponents()
  c.scheme = "chaekjang"
  c.host = "widget"
  c.path = "/" + path
  if let book, !book.isEmpty { c.queryItems = [URLQueryItem(name: "book", value: book)] }
  return c.url ?? URL(string: "chaekjang://widget/open")!
}

extension Image {
  /// 틴트 · 투명 홈 화면(iOS 18+)에서도 그림을 원래 색으로(아니면 하얀 칸이 된다)
  @ViewBuilder func rwFullColor() -> some View {
    if #available(iOS 18.0, *) { widgetAccentedRenderingMode(.fullColor) } else { self }
  }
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

/// 재는 시계: 재는 중이면 스스로 흐르고, 멈췄으면 멈춘 값. 앞글자를 시계와 한 글로 이으면(Text + Text) 시계가 흐르지 않고
/// 0:00에 서 있었다(2026-12-23 가상 아이폰 점검): 따로 놓는다
struct RWClockText: View {
  let timer: RWTimer
  var prefix: String = ""

  var body: some View {
    if timer.running, let since = timer.since {
      let start = Date(timeIntervalSince1970: (since - timer.acc) / 1000)
      HStack(spacing: 0) {
        if !prefix.isEmpty { Text(prefix) }
        Text(timerInterval: start...start.addingTimeInterval(24 * 3600), countsDown: false).monospacedDigit().multilineTextAlignment(.leading)
      }
    } else {
      Text((prefix.isEmpty ? "" : "멈춤 ") + rwClock(timer.acc)).monospacedDigit()
    }
  }
}

/// '‹ 책장' · '‹ 제목'
private struct RWBackLabel: View {
  let text: String

  var body: some View {
    HStack(spacing: 4) {
      Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
      Text(text).font(.system(size: 14)).lineLimit(1)
    }
    .foregroundStyle(Color.rwGrey600)
    .frame(height: 26)
    .contentShape(Rectangle())
  }
}

struct ReadingCard: View {
  let slot: String
  let bookId: String
  let book: RWBook
  let data: RWData
  let state: RWState
  let width: CGFloat
  @Environment(\.widgetRenderingMode) private var mode

  /// 틴트 · 투명 홈 화면: 색은 버려지고 불투명도만 남는다. 단추 바탕을 옅게 두지 않으면 위의 아이콘과 한 덩어리 흰 칸이 된다(2026-12-23 시뮬레이터 QA)
  private var tinted: Bool { mode != .fullColor }

  /// 그 책을 재는 중인 독서(다른 책이면 nil)
  private var timer: RWTimer? { data.timer?.book == bookId ? data.timer : nil }

  var body: some View {
    Group {
      if state.mode == .marks { marks } else { page }
    }
    .padding(16)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var page: some View {
    let running = timer?.running == true
    // 다른 책을 재는 중이거나 완독한 책은 앱을 열어 시작한다
    let canStart = timer != nil || (data.timer == nil && book.canStart != false)
    return HStack(alignment: .top, spacing: 14) {
      Link(destination: rwURL("open", bookId)) {
        Group {
          if let img = RWStore.cover(book.cover) {
            Image(uiImage: img).resizable().rwFullColor().aspectRatio(contentMode: .fit)
          } else {
            RoundedRectangle(cornerRadius: 4).fill(Color.rwGrey100.opacity(tinted ? 0.2 : 1)).aspectRatio(2.0 / 3.0, contentMode: .fit)
          }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
      }
      .accessibilityLabel("\(book.title), 앱에서 보기")
      .frame(maxHeight: .infinity, alignment: .top)
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .top) {
          Button(intent: ShowIntent(slot: slot, mode: .shelf)) { RWBackLabel(text: "책장") }
            .buttonStyle(.plain)
            .accessibilityLabel("책장으로 돌아가기")
          Spacer()
          RWOpenIcon(url: rwURL("open", bookId))
        }
        .frame(height: 26, alignment: .top)
        if let t = timer {
          Text(book.title).font(.system(size: 15)).foregroundStyle(Color.rwGrey700).lineLimit(1)
          RWClockText(timer: t).font(.system(size: 34)).foregroundStyle(Color.rwInk).lineLimit(1).minimumScaleFactor(0.6)
        } else {
          Text(book.title).font(.system(size: 20, weight: .bold)).foregroundStyle(Color.rwInk).lineLimit(2).minimumScaleFactor(0.8)
          Text(book.author ?? "").font(.system(size: 14)).foregroundStyle(Color.rwGrey500).lineLimit(1)
        }
        Spacer(minLength: 0)
        HStack(spacing: 8) {
          if let t = timer, width >= 300 { sound(t) }
          Spacer(minLength: 0)
          Button(intent: ShowIntent(slot: slot, mode: .marks)) {
            Image(systemName: "bookmark").font(.system(size: 18)).foregroundStyle(Color.rwInk)
              .frame(width: 44, height: 44)
              .background(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(tinted ? 0 : 1)))
              .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.rwGrey200.opacity(tinted ? 0.5 : 1), lineWidth: 1))
          }
          .buttonStyle(.plain)
          .accessibilityLabel("갈피 보기")
          let icon = Image(systemName: running ? "pause.fill" : "play.fill").font(.system(size: 18)).foregroundStyle(.white)
            .frame(width: 44, height: 44).background(RoundedRectangle(cornerRadius: 12).fill(Color.rwAccent.opacity(tinted ? 0.3 : 1)))
          if canStart {
            Button(intent: ToggleReadingIntent(book: bookId)) { icon }
              .buttonStyle(.plain)
              .accessibilityLabel(running ? "멈추기" : timer != nil ? "이어 읽기" : "읽기 시작")
          } else {
            Link(destination: rwURL("play", bookId)) { icon }.accessibilityLabel("읽기 시작")
          }
        }
      }
    }
  }

  /// 스피커 + 지금 소리 이름. 누를 때마다 꺼짐 → 빗소리 → 벽난로 → 꺼짐(안드로이드와 같다).
  /// 꺼져 있을 때는 소리를 낼 앱이 자고 있을 수 있어 앱을 열어 켠다
  @ViewBuilder private func sound(_ t: RWTimer) -> some View {
    let now = t.sound?.current
    let label = HStack(spacing: 4) {
      Image(systemName: now != nil ? "speaker.wave.2" : "speaker.slash").font(.system(size: 15))
      Text(now?.name ?? "소리 꺼짐").font(.system(size: 13)).lineLimit(1)
    }
    .foregroundStyle(Color.rwGrey600)
    .frame(height: 44)
    .contentShape(Rectangle())
    if let now {
      Button(intent: NextSoundIntent(book: bookId)) { label }
        .buttonStyle(.plain)
        .accessibilityLabel("\(now.name) 켜짐, \(t.sound?.next.map { "눌러서 \($0.name) 켜기" } ?? "눌러서 소리 끄기")")
    } else {
      Link(destination: rwURL("sound", bookId)) { label }.accessibilityLabel("소리 꺼짐, 눌러서 켜기")
    }
  }

  private var marks: some View {
    let list = book.marks ?? []
    let n = list.count
    let i = n == 0 ? 0 : min(max(state.index, 0), n - 1)
    return VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top) {
        Button(intent: ShowIntent(slot: slot, mode: .book)) { RWBackLabel(text: book.title) }
          .buttonStyle(.plain)
          .accessibilityLabel("\(book.title), 책으로 돌아가기")
        Spacer()
        RWOpenIcon(url: rwURL("open", bookId))
      }
      .frame(height: 26, alignment: .top)
      Link(destination: rwURL("marks", bookId)) {
        Text(n == 0 ? "이 책에 남긴 문장이 아직 없어요." : list[i].text)
          // 앱의 갈피 문장과 같은 명조(quote 16). iOS에는 한글 명조가 없어 앱 글꼴을 위젯에도 넣는다(Info.plist UIAppFonts, tool/add_reading_widget.rb)
          .font(.custom("NotoSerifKR-Regular", fixedSize: 16))
          .foregroundStyle(n == 0 ? Color.rwGrey500 : Color.rwInk)
          .lineLimit(3)
          .frame(maxWidth: .infinity, alignment: .topLeading)
      }
      .padding(.top, 6)
      Spacer(minLength: 0)
      HStack {
        if let t = timer {
          RWClockText(timer: t, prefix: "읽는 중 ").font(.system(size: 13)).foregroundStyle(Color.rwGrey500)
        }
        Spacer()
        if n > 0 {
          // 화살표는 늘 둔다(2026-12-03 사용자 '1/1 이거 안 맞는데 < 1/3 > 이런 식으로'): 하나뿐이면 옅게(grey300) 두고 누르지 않는다
          let arrow = n > 1 ? Color.rwGrey600 : Color.rwGrey300
          HStack(spacing: 2) {
            Button(intent: MoveMarkIntent(slot: slot, step: -1)) {
              Image(systemName: "chevron.left").foregroundStyle(arrow).frame(width: 32, height: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(n <= 1)
            .accessibilityLabel("이전 갈피")
            Text("\(i + 1)/\(n)").font(.system(size: 14)).monospacedDigit().foregroundStyle(Color.rwGrey600)
            Button(intent: MoveMarkIntent(slot: slot, step: 1)) {
              Image(systemName: "chevron.right").foregroundStyle(arrow).frame(width: 32, height: 32).contentShape(Rectangle())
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
