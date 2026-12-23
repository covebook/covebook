// 가상 아이폰 홈 화면에 책장 위젯(기본형 · 벽 없이 · 투명형)을 올리고 단추를 차례로 눌러 본다.
// 단계마다 사진(OUT/이름.png)과 화면 구조(OUT/이름.txt)를 남긴다.
// 홈 화면(SpringBoard)의 단추 이름은 iOS 판마다 달라 영어 · 한국어를 함께 찾고, 못 찾으면 그 단계를 적고 다음으로 넘어간다
import XCTest

final class WidgetHome: XCTestCase {
  let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
  let app = XCUIApplication(bundleIdentifier: "app.covebook")
  let out = ProcessInfo.processInfo.environment["OUT"] ?? NSTemporaryDirectory()
  /// 시험 서재에서 위젯 첫 두 칸에 꽂힌 책(쉼표로)
  let books = (ProcessInfo.processInfo.environment["BOOKS"] ?? "").split(separator: "|").map(String.init)
  var log: [String] = []

  func say(_ s: String) {
    log.append(s)
    print("[widget] \(s)")
    try? log.joined(separator: "\n").write(toFile: out + "/steps.txt", atomically: true, encoding: .utf8)
  }

  func shot(_ name: String, tree: Bool = false) {
    let s = XCUIScreen.main.screenshot()
    try? s.pngRepresentation.write(to: URL(fileURLWithPath: out + "/\(name).png"))
    if tree { try? home.debugDescription.write(toFile: out + "/\(name).txt", atomically: true, encoding: .utf8) }
  }

  func find(_ query: XCUIElementQuery, _ words: [String], wait: Double = 3) -> XCUIElement? {
    for w in words {
      let e = query.matching(NSPredicate(format: "label CONTAINS[c] %@", w)).firstMatch
      if e.waitForExistence(timeout: wait) { return e }
    }
    return nil
  }

  @discardableResult
  func press(_ name: String, _ query: XCUIElementQuery, _ words: [String]) -> Bool {
    guard let e = find(query, words) else { say("못 찾음: \(name)"); return false }
    if e.isHittable { e.tap() } else { e.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
    say("누름: \(name)")
    return true
  }

  /// 위젯 고르기에서 page번째(기본형 중간 · 큰, 벽 없이 중간 · 큰, 투명형 중간 · 큰)를 홈 화면에 올린다
  func add(_ name: String, page: Int) {
    XCUIDevice.shared.press(.home)
    sleep(2)
    home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)).press(forDuration: 2.5)
    sleep(2)
    if !press("위젯 추가(바로)", home.buttons, ["Add Widget", "위젯 추가"]) {
      press("편집", home.buttons, ["Edit", "편집"])
      sleep(1)
      press("위젯 추가", home.descendants(matching: .any), ["Add Widget", "위젯 추가"])
    }
    sleep(3)
    let search = home.searchFields.firstMatch
    if search.waitForExistence(timeout: 8) {
      search.tap()
      sleep(1)
      search.typeText("책장한켠")
      sleep(3)
    } else {
      say("못 찾음: 위젯 찾기 칸")
    }
    shot("\(name)-1-search", tree: page == 0)
    if !press("책장한켠 고르기", home.cells, ["책장한켠"]) { press("책장한켠 고르기(글)", home.staticTexts, ["책장한켠"]) }
    sleep(3)
    // 아래 점(쪽 표시)의 오른쪽을 눌러 넘긴다. 손가락으로 밀면 가상 기기가 느려 되돌아가곤 했다
    let pager = home.pageIndicators.matching(NSPredicate(format: "value ENDSWITH %@", "of 6")).firstMatch
    for _ in 0..<12 {
      let now = Int(((pager.value as? String) ?? "").split(separator: " ").dropFirst().first ?? "") ?? 0
      if now == page + 1 || !pager.exists { break }
      pager.coordinate(withNormalizedOffset: CGVector(dx: now < page + 1 ? 0.9 : 0.1, dy: 0.5)).tap()
      sleep(2)
    }
    say("\(name): \((pager.value as? String) ?? "쪽 모름")")
    sleep(2)
    shot("\(name)-2-preview", tree: page == 0)
    press("이 위젯 추가", home.buttons, ["Add Widget", "위젯 추가"])
    sleep(3)
    if !press("완료", home.buttons, ["Done", "완료"]) { XCUIDevice.shared.press(.home) }
    sleep(4)
    shot("\(name)-3-home", tree: true)
    say("\(name): 올림 시도 끝")
  }

  /// 위젯에서 책을 눌러 읽기 화면을 띄운다
  @discardableResult
  func openBook(_ name: String, from: Int = 0) -> Bool {
    for b in books.dropFirst(from) {
      if let e = find(home.buttons, [b], wait: 1) {
        e.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        say("누름: 책 \(b)")
        sleep(3)
        shot(name)
        return true
      }
    }
    say("못 찾음: 위젯의 책")
    return false
  }

  func testWidget() {
    continueAfterFailure = true
    let any = home.descendants(matching: .any)
    // 투명형 배경 맞추기: 색으로 칠한 화면과 빈 화면을 찍어 앱에 넘기고(시험 빌드만 문서 폴더로 받는다), 맞춘 홈 화면과 앱의 맞추기 화면을 찍는다
    if ProcessInfo.processInfo.environment["ONLY"] == "backdrop" { return backdrop() }
    // 투명형만: 큰 위젯에서 책 누르기, 홈 화면을 '투명'으로 꾸몄을 때 배경이 비치는지
    if ProcessInfo.processInfo.environment["ONLY"] == "clear" {
      add("d-cut-m", page: 4)
      add("h-cut-l", page: 5)
      openBook("h2-cut-l-book", from: 8)
      sleep(8)
      shot("h3-cut-l-book-later")
      press("책장으로 돌아가기", any, ["책장으로 돌아가기"])
      sleep(6)
      home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).press(forDuration: 2.5)
      sleep(2)
      press("편집", home.buttons, ["Edit", "편집"])
      sleep(2)
      press("꾸미기", any, ["Customize", "사용자화"])
      sleep(3)
      shot("k1-customize", tree: true)
      press("투명", any, ["Clear", "투명"])
      sleep(5)
      shot("k2-clear-sheet")
      XCUIDevice.shared.press(.home)
      sleep(3)
      XCUIDevice.shared.press(.home)
      sleep(8)
      shot("k3-clear-home")
      return
    }
    add("a-frame-m", page: 0)
    if openBook("b1-book") {
      press("읽기 시작", any, ["읽기 시작"])
      sleep(5)
      shot("b2-running")
      sleep(6)
      shot("b2-running-later")
      press("멈추기", any, ["멈추기"])
      sleep(3)
      shot("b3-paused")
      press("이어 읽기", any, ["이어 읽기"])
      sleep(3)
      press("갈피 보기", any, ["갈피 보기"])
      sleep(3)
      shot("b4-marks")
      press("다음 갈피", any, ["다음 갈피"])
      sleep(2)
      shot("b5-marks-next")
      press("책으로 돌아가기", any, ["책으로 돌아가기"])
      sleep(2)
      press("소리 켜기", any, ["소리 꺼짐"])
      say(app.wait(for: .runningForeground, timeout: 20) ? "소리: 앱이 열림" : "소리: 앱이 안 열림")
      sleep(25)
      shot("b6-app-sound")
      XCUIDevice.shared.press(.home)
      sleep(4)
      shot("b7-sound-on", tree: true)
      press("소리 바꾸기", any, ["켜짐, 눌러서"])
      sleep(4)
      shot("b8-sound-next")
      press("멈추기", any, ["멈추기"])
      sleep(4)
      shot("b9-paused-with-app")
      press("책장으로 돌아가기", any, ["책장으로 돌아가기"])
      sleep(3)
      shot("b10-shelf")
    }
    add("c-niche-m", page: 2)
    add("d-cut-m", page: 4)
    add("e-frame-l", page: 1)
    // 큰 위젯의 둘째 칸 책: 그 칸에만 읽기 화면이 뜬다
    openBook("f1-large-book", from: 8)
    add("g-niche-l", page: 3)
    openBook("g2-niche-l-book", from: 8)
    add("h-cut-l", page: 5)
    openBook("h2-cut-l-book", from: 8)
  }

  func waitFile(_ path: String, _ seconds: Int) -> Bool {
    for _ in 0..<seconds {
      if FileManager.default.fileExists(atPath: path) { return true }
      sleep(1)
    }
    return false
  }

  func backdrop() {
    let dir = (ProcessInfo.processInfo.environment["APPDATA"] ?? "") + "/Documents/qa-backdrop"
    let fm = FileManager.default
    func signal(_ name: String) { say("신호 \(name) " + (fm.createFile(atPath: dir + "/\(name)", contents: Data()) ? "보냄" : "못 보냄")) }
    func firstPage() {
      for _ in 0..<3 {
        XCUIDevice.shared.press(.home)
        sleep(2)
      }
      sleep(6)
    }
    func capture(_ name: String, _ file: String) {
      let png = XCUIScreen.main.screenshot().pngRepresentation
      try? png.write(to: URL(fileURLWithPath: out + "/\(name).png"))
      try? png.write(to: URL(fileURLWithPath: dir + "/\(file).png"))
    }
    func match(_ name: String, _ file: String) {
      try? fm.removeItem(atPath: dir + "/result.txt")
      try? fm.removeItem(atPath: dir + "/a.png")
      try? fm.copyItem(atPath: dir + "/\(file).png", toPath: dir + "/a.png")
      fm.createFile(atPath: dir + "/ready", contents: Data())
      app.activate()
      say("\(name) " + (waitFile(dir + "/result.txt", 90) ? "맞춤: " + ((try? String(contentsOfFile: dir + "/result.txt", encoding: .utf8)) ?? "") : "맞춤 결과 없음"))
    }
    add("h-cut-l", page: 5)
    add("d-cut-m", page: 4)
    // 구독하지 않은 사람: 잠긴 모양이고, 누르면 앱의 스토어가 열린다
    firstPage()
    shot("l1-locked-page1")
    home.swipeLeft()
    sleep(3)
    shot("l2-locked-page2")
    home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.34)).tap()
    sleep(10)
    shot("l3-store")
    app.swipeUp()
    sleep(3)
    shot("l4-store-widget")
    app.terminate()
    sleep(2)
    // 앱이 떠 있는 동안만 문서 폴더를 본다
    app.activate()
    sleep(25)
    press("내 정보", app.descendants(matching: .any), ["내 정보"])
    sleep(4)
    press("투명 위젯", app.descendants(matching: .any), ["투명 위젯"])
    sleep(4)
    shot("l5-screen")
    say("신호 폴더 " + (fm.fileExists(atPath: dir) ? "있음" : "없음 " + dir))
    signal("on")
    say(waitFile(dir + "/on-done", 90) ? "색으로 칠함" : "색으로 못 칠함")
    firstPage()
    capture("m1-mark-page1", "p1")
    home.swipeLeft()
    sleep(3)
    capture("m1-mark-page2", "p2")
    // 빈 화면: 셋째 쪽 빈자리를 길게 눌러 편집으로 들어가 맨 끝 쪽으로 넘긴다. 위젯이 있는 쪽에서 끌면 위젯이 잡힌다
    home.swipeLeft()
    sleep(3)
    home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).press(forDuration: 2.5)
    sleep(2)
    // 맨 끝 빈 화면 다음은 앱 보관함이다: 앱 보관함이 보이면 한 화면 되돌아간다
    let library = home.searchFields["dewey-search-field"]
    for _ in 0..<5 {
      home.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.6)).press(forDuration: 0.05, thenDragTo: home.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.6)))
      sleep(2)
      if library.exists && library.frame.minX >= 0 && library.frame.maxX <= home.frame.width {
        home.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.6)).press(forDuration: 0.05, thenDragTo: home.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.6)))
        sleep(2)
        say("앱 보관함에서 되돌아옴")
        break
      }
    }
    capture("m2-empty", "b")
    press("완료", home.buttons, ["Done", "완료"])
    match("첫 쪽", "p1")
    match("둘째 쪽", "p2")
    // 구독하지 않은 채 배경만 맞췄으면 잠긴 모양이 투명 위에 놓인다
    firstPage()
    shot("n1-locked-clear-page1")
    home.swipeLeft()
    sleep(3)
    shot("n2-locked-clear-page2")
    app.activate()
    signal("unlock")
    say(waitFile(dir + "/unlock-done", 90) ? "잠금 풂" : "잠금 못 풂")
    firstPage()
    shot("m3-page1")
    home.swipeLeft()
    sleep(3)
    shot("m4-page2")
    openBook("m6-book")
  }
}
