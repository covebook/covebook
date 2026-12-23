// 가상 아이폰 홈 화면에 '읽는 책' 위젯을 올리고 단추를 차례로 눌러 본다. 단계마다 사진(OUT/이름.png)과 화면 구조(OUT/이름.txt)를 남긴다.
// 홈 화면(SpringBoard)의 단추 이름은 iOS 판마다 달라 영어 · 한국어를 함께 찾고, 못 찾으면 그 단계를 적고 다음으로 넘어간다
import XCTest

final class WidgetHome: XCTestCase {
  let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
  let app = XCUIApplication(bundleIdentifier: "app.covebook")
  let out = ProcessInfo.processInfo.environment["OUT"] ?? NSTemporaryDirectory()
  var log: [String] = []

  func say(_ s: String) {
    log.append(s)
    print("[widget] \(s)")
    try? log.joined(separator: "\n").write(toFile: out + "/steps.txt", atomically: true, encoding: .utf8)
  }

  func shot(_ name: String, tree: Bool = true) {
    let s = XCUIScreen.main.screenshot()
    try? s.pngRepresentation.write(to: URL(fileURLWithPath: out + "/\(name).png"))
    let a = XCTAttachment(screenshot: s)
    a.name = name
    a.lifetime = .keepAlways
    add(a)
    if tree { try? home.debugDescription.write(toFile: out + "/\(name).txt", atomically: true, encoding: .utf8) }
  }

  func find(_ query: XCUIElementQuery, _ words: [String]) -> XCUIElement? {
    for w in words {
      let e = query.matching(NSPredicate(format: "label CONTAINS[c] %@", w)).firstMatch
      if e.waitForExistence(timeout: 4) { return e }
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

  func testWidget() {
    continueAfterFailure = true
    XCUIDevice.shared.press(.home)
    sleep(3)
    shot("01-home")
    home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)).press(forDuration: 2.5)
    sleep(2)
    shot("02-edit")
    let any = home.descendants(matching: .any)
    if !press("위젯 추가(바로)", home.buttons, ["Add Widget", "위젯 추가"]) {
      press("편집", home.buttons, ["Edit", "편집"])
      sleep(2)
      press("위젯 추가", any, ["Add Widget", "위젯 추가"])
    }
    sleep(4)
    shot("03-gallery")
    let search = home.searchFields.firstMatch
    if search.waitForExistence(timeout: 10) {
      search.tap()
      sleep(1)
      search.typeText("책장한켠")
      sleep(4)
    } else {
      say("못 찾음: 위젯 찾기 칸")
    }
    shot("04-search")
    if !press("책장한켠 고르기", home.cells, ["책장한켠"]) { press("책장한켠 고르기(글)", home.staticTexts, ["책장한켠"]) }
    sleep(4)
    shot("05-preview")
    press("이 위젯 추가", home.buttons, ["Add Widget", "위젯 추가"])
    sleep(4)
    if !press("완료", home.buttons, ["Done", "완료"]) { XCUIDevice.shared.press(.home) }
    sleep(4)
    shot("06-placed")

    // 여기부터 위젯의 단추(위젯 접근성 이름)
    press("읽기 시작", any, ["읽기 시작", "이어 읽기"])
    sleep(6)
    shot("07-running")
    sleep(5)
    shot("08-running-5s", tree: false)
    press("멈추기", any, ["멈추기"])
    sleep(4)
    shot("09-paused")
    press("갈피 보기", any, ["갈피 보기"])
    sleep(4)
    shot("10-marks")
    press("다음 갈피", any, ["다음 갈피"])
    sleep(4)
    shot("11-marks-next")
    press("책으로 돌아가기", any, ["책으로 돌아가기"])
    sleep(4)
    shot("12-back")
    press("앱으로 이동", any, ["앱으로 이동"])
    say(app.wait(for: .runningForeground, timeout: 20) ? "앱이 열림" : "앱이 안 열림")
    sleep(45)
    shot("13-app", tree: false)
    XCUIDevice.shared.press(.home)
    sleep(4)
    shot("14-home-after-app")
  }
}
