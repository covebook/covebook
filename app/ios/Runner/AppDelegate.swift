import AuthenticationServices
import Flutter
import Photos
import StoreKit
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Vision
import WidgetKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // 기기 예약 알림(flutter_local_notifications, 연 구독 갱신 전 안내): 앱이 열려 있을 때도 알림을 보여 준다
    UNUserNotificationCenter.current().delegate = self as? UNUserNotificationCenterDelegate
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ChaekjangChannels") {
      ChaekjangChannels.register(with: registrar)
    }
  }
}

// 앱 전용 채널(Android MainActivity와 같은 이름·같은 약속). iOS에서 하는 일:
// - app.covebook/auth: 소셜 로그인 창(ASWebAuthenticationSession). 돌아온 chaekjang:// 주소를 돌려주고, 닫으면 nil
// - app.covebook/gallery: 공유 그림을 사진첩에 저장(추가 권한만)
// - app.covebook/files: 백업 파일 고르기(파일 앱). '다운로드 폴더에 저장'은 iOS에 없어 false(공유창의 '파일에 저장'을 쓴다)
// - app.covebook/text_recognition: 기기 안 문장 인식(Vision, 한국어는 iOS 16부터). 사진은 기기 밖으로 보내지 않는다
// - app.covebook/reading_widget · app.covebook/shelf_widget: 홈 화면 책장 위젯(ReadingWidgetBridge · ShelfWidgetBridge, iOS 17+ 위젯 ReadingWidget/)
final class ChaekjangChannels: NSObject, FlutterPlugin, FlutterSceneLifeCycleDelegate, ASWebAuthenticationPresentationContextProviding, UIDocumentPickerDelegate {
  private static var shared: ChaekjangChannels?
  private var session: ASWebAuthenticationSession?
  private var pickResult: FlutterResult?

  static func register(with registrar: FlutterPluginRegistrar) {
    let me = ChaekjangChannels()
    shared = me
    let m = registrar.messenger()
    FlutterMethodChannel(name: "app.covebook/auth", binaryMessenger: m).setMethodCallHandler { call, result in me.auth(call, result) }
    FlutterMethodChannel(name: "app.covebook/gallery", binaryMessenger: m).setMethodCallHandler { call, result in me.gallery(call, result) }
    FlutterMethodChannel(name: "app.covebook/files", binaryMessenger: m).setMethodCallHandler { call, result in me.files(call, result) }
    FlutterMethodChannel(name: "app.covebook/text_recognition", binaryMessenger: m).setMethodCallHandler { call, result in me.text(call, result) }
    FlutterMethodChannel(name: "app.covebook/iap", binaryMessenger: m).setMethodCallHandler { call, result in me.iap(call, result) }
    ReadingWidgetBridge.register(m)
    // 위젯의 '앱으로 이동'(chaekjang://widget/...)을 받는다
    registrar.addSceneDelegate(me)
  }

  // MARK: 위젯에서 연 주소(FlutterSceneLifeCycleDelegate)

  func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions?) -> Bool {
    ReadingWidgetBridge.opened(connectionOptions?.urlContexts.map { $0.url } ?? [])
  }

  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    ReadingWidgetBridge.opened(URLContexts.map { $0.url })
  }

  // MARK: 결제

  // refundRequest: 그 상품의 가장 최근 거래에 대해 StoreKit의 환불 요청 시트를 앱 위에 띄운다.
  // 결과: requested(요청함) · cancelled(닫음) · none(이 기기의 App Store 계정에 그 상품 거래가 없음) · failed
  // 한 번 사는 상품(소모성)은 끝난 거래가 StoreKit 목록에 남지 않아 none이 된다. 그때는 앱이 환불 주소로 보낸다
  private func iap(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    guard call.method == "refundRequest" else { result(FlutterMethodNotImplemented); return }
    guard let productId = (call.arguments as? [String: Any])?["productId"] as? String,
          let scene = ChaekjangChannels.keyWindow()?.windowScene else { result("failed"); return }
    Task { @MainActor in
      guard let latest = await StoreKit.Transaction.latest(for: productId) else { result("none"); return }
      do {
        let status = try await StoreKit.Transaction.beginRefundRequest(for: latest.unsafePayloadValue.id, in: scene)
        result(status == .success ? "requested" : "cancelled")
      } catch {
        result("failed")
      }
    }
  }

  // MARK: 화면

  private static func keyWindow() -> UIWindow? {
    let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
    return windows.first { $0.isKeyWindow } ?? windows.first
  }

  private static func topController() -> UIViewController? {
    var vc = keyWindow()?.rootViewController
    while let next = vc?.presentedViewController { vc = next }
    return vc
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    return ChaekjangChannels.keyWindow() ?? ASPresentationAnchor()
  }

  // MARK: 로그인 창

  private func auth(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    guard call.method == "authenticate" else { result(FlutterMethodNotImplemented); return }
    guard let args = call.arguments as? [String: Any], let s = args["url"] as? String, let url = URL(string: s) else {
      result(FlutterError(code: "args", message: "url", details: nil))
      return
    }
    let scheme = (args["scheme"] as? String) ?? "chaekjang"
    session?.cancel()
    let next = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { [weak self] callback, _ in
      DispatchQueue.main.async {
        self?.session = nil
        result(callback?.absoluteString)
      }
    }
    next.presentationContextProvider = self
    next.prefersEphemeralWebBrowserSession = false
    session = next
    if !next.start() {
      session = nil
      result(nil)
    }
  }

  // MARK: 사진첩

  private func gallery(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "canSave":
      result(true)
    case "save":
      guard let args = call.arguments as? [String: Any], let path = args["path"] as? String else {
        result(FlutterError(code: "args", message: "path", details: nil))
        return
      }
      let name = (args["name"] as? String) ?? URL(fileURLWithPath: path).lastPathComponent
      PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
        guard status == .authorized || status == .limited else {
          DispatchQueue.main.async { result(FlutterError(code: "denied", message: "사진첩 권한이 없어요", details: nil)) }
          return
        }
        PHPhotoLibrary.shared().performChanges({
          PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: URL(fileURLWithPath: path))
        }) { ok, error in
          DispatchQueue.main.async {
            if ok { result(name) } else { result(FlutterError(code: "save", message: error?.localizedDescription, details: nil)) }
          }
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: 백업 파일

  private func files(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "canSaveDownload":
      result(false)
    case "pick":
      guard let top = ChaekjangChannels.topController() else { result(nil); return }
      pickResult?(nil)
      pickResult = result
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.json, UTType.data], asCopy: true)
      picker.delegate = self
      picker.allowsMultipleSelection = false
      top.present(picker, animated: true)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    let done = pickResult
    pickResult = nil
    guard let url = urls.first else { done?(nil); return }
    // 앱 임시 폴더로 옮겨 넘긴다(Dart가 읽은 뒤 지운다)
    let dest = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("backup-\(UUID().uuidString).json")
    do {
      try? FileManager.default.removeItem(at: dest)
      try FileManager.default.copyItem(at: url, to: dest)
      done?(dest.path)
    } catch {
      done?(FlutterError(code: "read", message: error.localizedDescription, details: nil))
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    pickResult?(nil)
    pickResult = nil
  }

  // MARK: 문장 인식

  private func text(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    guard call.method == "recognize" else { result(FlutterMethodNotImplemented); return }
    guard #available(iOS 16.0, *) else {
      result(FlutterError(code: "unavailable", message: "한국어 문장 인식은 iOS 16부터예요", details: nil))
      return
    }
    guard let path = call.arguments as? String, let image = UIImage(contentsOfFile: path), let cg = image.cgImage else {
      result(FlutterError(code: "read", message: "사진을 읽지 못했어요", details: nil))
      return
    }
    let orientation = ChaekjangChannels.cgOrientation(image.imageOrientation)
    // Vision 상자는 돌려 세운 그림 기준(0~1)이라 같은 기준의 크기로 화소 좌표를 만든다
    let sideways: Bool = [CGImagePropertyOrientation.left, .leftMirrored, .right, .rightMirrored].contains(orientation)
    let w = Double(sideways ? cg.height : cg.width)
    let h = Double(sideways ? cg.width : cg.height)
    DispatchQueue.global(qos: .userInitiated).async {
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .accurate
      request.recognitionLanguages = ["ko-KR", "en-US"]
      request.usesLanguageCorrection = true
      do {
        try VNImageRequestHandler(cgImage: cg, orientation: orientation, options: [:]).perform([request])
        // 문장 고르기(2026-12-01): 줄과 낱말의 네 꼭짓점(왼위 · 오른위 · 오른아래 · 왼아래, 화소). Vision은 왼아래가 0이라 위아래를 뒤집는다
        func pt(_ p: CGPoint) -> [Int] { [Int((Double(p.x) * w).rounded()), Int(((1 - Double(p.y)) * h).rounded())] }
        func quad(_ r: VNRectangleObservation) -> [Int] { pt(r.topLeft) + pt(r.topRight) + pt(r.bottomRight) + pt(r.bottomLeft) }
        var blocks: [[String: Any]] = []
        for obs in request.results ?? [] {
          guard let top = obs.topCandidates(1).first else { continue }
          let b = obs.boundingBox
          let x0 = Double(b.minX), x1 = Double(b.maxX), y0 = Double(b.minY), y1 = Double(b.maxY)
          // 낱말(띄어 쓴 덩어리)마다 상자. 하나라도 못 구하면 비워 두고 앱이 줄 상자를 글자 수로 나눈다
          let s = top.string
          var words: [[String: Any]] = []
          var i = s.startIndex
          while i < s.endIndex {
            if s[i].isWhitespace { i = s.index(after: i); continue }
            var j = i
            while j < s.endIndex && !s[j].isWhitespace { j = s.index(after: j) }
            guard let box = try? top.boundingBox(for: i..<j) else { words = []; break }
            words.append(["text": String(s[i..<j]), "corners": quad(box)])
            i = j
          }
          let line: [String: Any] = [
            "text": s,
            "left": Int((x0 * w).rounded()),
            "top": Int(((1 - y1) * h).rounded()),
            "right": Int((x1 * w).rounded()),
            "bottom": Int(((1 - y0) * h).rounded()),
            "confidence": Double(top.confidence),
            "corners": quad(obs),
            "words": words,
          ]
          blocks.append(["text": s, "lines": [line]])
        }
        let out: [String: Any] = ["width": Int(w), "height": Int(h), "blocks": blocks]
        DispatchQueue.main.async { result(out) }
      } catch {
        DispatchQueue.main.async { result(FlutterError(code: "recognize", message: error.localizedDescription, details: nil)) }
      }
    }
  }

  private static func cgOrientation(_ o: UIImage.Orientation) -> CGImagePropertyOrientation {
    switch o {
    case .up: return .up
    case .upMirrored: return .upMirrored
    case .down: return .down
    case .downMirrored: return .downMirrored
    case .left: return .left
    case .leftMirrored: return .leftMirrored
    case .right: return .right
    case .rightMirrored: return .rightMirrored
    @unknown default: return .up
    }
  }
}

// 홈 화면 책장 위젯의 읽기 화면(Android ReadingWidgetChannel과 같은 약속, 2026-12-02 · 12-23 통일). 위젯은 앱 상자 밖이라 앱 그룹 저장소로 주고받는다:
// - update: 위젯 칸에 있는 책마다 제목 · 지은이 · 표지 · 갈피와 진행 중 독서(JSON)를 rw.data에, 표지는 줄여 rw-covers/로 옮기고 위젯을 다시 그린다
// - count: 놓인 위젯 수(앱이 켤 때 타이머를 실제 시계로 셀지 정한다), bookIds: 위젯 칸에 든 책
// - takeOpen: 위젯에서 앱을 열었으면(chaekjang://widget/open · marks · play · sound?book=…) 그 대상을 한 번
// - takePending: 위젯에서 누른 재생 · 멈춤 · 소리(누른 차례). 앱이 앞으로 올 때, 또는 살아 있는 동안 위젯이 부르면(ring → 'action' pending) 따라 한다
enum ReadingWidgetBridge {
  static let group = "group.app.covebook"
  static let kinds = ["ReadingWidget", "ShelfNicheWidget", "ShelfCutWidget"]
  static var pendingOpen: String?
  private static var channel: FlutterMethodChannel?
  static var defaults: UserDefaults? { UserDefaults(suiteName: group) }
  static var dir: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) }

  static func reload() { kinds.forEach { WidgetCenter.shared.reloadTimelines(ofKind: $0) } }

  static func count(_ done: @escaping (Int) -> Void) {
    WidgetCenter.shared.getCurrentConfigurations { r in
      let n = ((try? r.get()) ?? []).filter { kinds.contains($0.kind) }.count
      DispatchQueue.main.async { done(n) }
    }
  }

  static func register(_ m: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "app.covebook/reading_widget", binaryMessenger: m)
    ch.setMethodCallHandler { call, result in
      switch call.method {
      case "update":
        update(call.arguments as? String)
        result(0)
      case "count":
        count { result($0) }
      case "bookIds":
        result(ShelfWidgetBridge.bookIds())
      case "takeOpen":
        result(pendingOpen)
        pendingOpen = nil
      case "takePending":
        let list = defaults?.array(forKey: "rw.pending") ?? []
        defaults?.removeObject(forKey: "rw.pending")
        result(list)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    channel = ch
    ShelfWidgetBridge.register(m)
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
      DispatchQueue.main.async { ReadingWidgetBridge.ring() }
    }, "app.covebook.rw.pending" as CFString, nil, .deliverImmediately)
  }

  private static func ring() { channel?.invokeMethod("action", arguments: ["action": "pending"]) }

  /// chaekjang://widget/open?book=… → 책 id(없으면 빈 글자), /marks · /play · /sound?book=… → '이름:책 id', /store(잠긴 투명 위젯) → 'store:'
  static func opened(_ urls: [URL]) -> Bool {
    for url in urls where url.scheme == "chaekjang" && url.host == "widget" {
      let book = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "book" }?.value ?? ""
      let what = url.path.replacingOccurrences(of: "/", with: "")
      pendingOpen = ["marks", "play", "sound", "store"].contains(what) ? "\(what):\(book)" : book
      return true
    }
    return false
  }

  private static func update(_ text: String?) {
    guard let text, let defaults, var obj = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return }
    var used = Set<String>()
    var books = obj["books"] as? [String: [String: Any]] ?? [:]
    for (id, b) in books {
      let name = (b["cover"] as? String).flatMap(cover)
      books[id]?["cover"] = name
      if let name { used.insert((name as NSString).lastPathComponent) }
    }
    obj["books"] = books
    if let folder = dir?.appendingPathComponent("rw-covers"), let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path) {
      for f in files where !used.contains(f) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(f)) }
    }
    if let data = try? JSONSerialization.data(withJSONObject: obj) { defaults.set(String(decoding: data, as: UTF8.self), forKey: "rw.data") }
    reload()
  }

  /// 표지는 위젯이 읽을 수 있는 앱 그룹 폴더로(긴 변 400으로 줄여). 딸려 온 가는 테두리(YES24 작은 표지의 1px)는 사방 2px 잘라 없앤다(안드로이드와 같다).
  /// 같은 파일이면 다시 쓰지 않는다. 앱 그룹 폴더 기준 이름
  private static func cover(_ path: String) -> String? {
    guard let folder = dir?.appendingPathComponent("rw-covers") else { return nil }
    let stamp = ((try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date)?.timeIntervalSince1970 ?? 0
    var h: UInt64 = 5381
    for c in "2|\(path)|\(stamp)".utf8 { h = (h &* 33) ^ UInt64(c) }
    let name = String(h, radix: 36) + ".jpg"
    let dest = folder.appendingPathComponent(name)
    if FileManager.default.fileExists(atPath: dest.path) { return "rw-covers/" + name }
    guard let img = UIImage(contentsOfFile: path), img.size.height > 0 else { return nil }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let scale = min(1, 400 / max(img.size.width, img.size.height))
    let size = CGSize(width: img.size.width * scale, height: img.size.height * scale)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { _ in img.draw(in: CGRect(origin: .zero, size: size).insetBy(dx: -2 * scale, dy: -2 * scale)) }
    return (try? data.write(to: dest)) == nil ? nil : "rw-covers/" + name
  }
}

// 홈 화면 책장 위젯의 칸 그림(Android ShelfWidgetChannel과 같은 약속, 2026-12-23). 앱(Dart services/shelf_widget.dart)이 그린 PNG를
// 앱 그룹 폴더 shelf-widget/으로 옮기고, 칸 목록(sw.rows)을 적은 뒤 위젯을 다시 그린다
// - keys: 지금 가진 칸 열쇠(위에서부터), updateRows: 바뀐 칸 그림과 전체 열쇠(열쇠가 다른 칸 · 남는 칸은 버린다)
enum ShelfWidgetBridge {
  private static let key = "sw.rows"
  private static var folder: URL? { ReadingWidgetBridge.dir?.appendingPathComponent("shelf-widget") }

  private static func rows() -> [[String: Any]] {
    guard let s = ReadingWidgetBridge.defaults?.string(forKey: key) else { return [] }
    return (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [[String: Any]] ?? []
  }

  static func bookIds() -> [String] {
    rows().flatMap { r -> [String] in
      let hits = (r["hits"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [[Any]] ?? []
      return hits.compactMap { $0.first as? String }
    }
  }

  static func register(_ m: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "app.covebook/shelf_widget", binaryMessenger: m).setMethodCallHandler { call, result in
      // 위젯은 iOS 17부터다: 그 아래에서는 그림을 만들지 않게 모른다고 한다(Dart가 조용히 그만둔다)
      guard #available(iOS 17.0, *), folder != nil else { result(FlutterMethodNotImplemented); return }
      switch call.method {
      case "keys":
        result(rows().compactMap { $0["key"] as? String })
      case "updateRows":
        update(call.arguments as? [String: Any] ?? [:])
        ReadingWidgetBridge.count { result($0) }
      case "calibrate":
        ReadingWidgetBridge.defaults?.set((call.arguments as? [String: Any])?["on"] as? Bool ?? false, forKey: "sw.calibrate")
        WidgetCenter.shared.reloadTimelines(ofKind: cutKind)
        result(nil)
      case "setCutLocked":
        // 투명형은 플러스 혜택이다. 같은 값이면 위젯을 다시 그리지 않는다
        let locked = (call.arguments as? [String: Any])?["locked"] as? Bool ?? false
        if let d = ReadingWidgetBridge.defaults, d.bool(forKey: "sw.cutLocked") != locked {
          d.set(locked, forKey: "sw.cutLocked")
          WidgetCenter.shared.reloadTimelines(ofKind: cutKind)
        }
        result(nil)
      case "backdropState":
        backdropState { result($0) }
      case "setBackdrop":
        setBackdrop(call.arguments as? [String: Any] ?? [:])
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  // 투명 위젯의 배경(Dart services/widget_backdrop.dart): 빈 홈 화면에서 위젯 자리만큼 자른 그림을 shelf-backdrop/에 두고 sw.bg.<크기>에 이름을 적는다
  private static let cutKind = "ShelfCutWidget"
  private static let slots = ["cut-m", "cut-l"]
  private static func bgKey(_ slot: String) -> String { "sw.bg.\(slot)" }

  private static func backdropState(_ done: @escaping ([String: [String]]) -> Void) {
    let set = slots.filter { ReadingWidgetBridge.defaults?.string(forKey: bgKey($0)) != nil }
    WidgetCenter.shared.getCurrentConfigurations { r in
      let mine = ((try? r.get()) ?? []).filter { $0.kind == cutKind }
      let placed = slots.filter { slot in mine.contains { ($0.family == .systemLarge ? "cut-l" : "cut-m") == slot } }
      DispatchQueue.main.async { done(["placed": placed, "done": set]) }
    }
  }

  private static func setBackdrop(_ args: [String: Any]) {
    guard let slot = args["slot"] as? String, slots.contains(slot), let dir = ReadingWidgetBridge.dir?.appendingPathComponent("shelf-backdrop") else { return }
    let d = ReadingWidgetBridge.defaults
    if let old = d?.string(forKey: bgKey(slot)) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(old)) }
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let name = (args["path"] as? String).flatMap { move($0, dir) }
    d?.set(name, forKey: bgKey(slot))
    WidgetCenter.shared.reloadTimelines(ofKind: cutKind)
  }

  private static func update(_ args: [String: Any]) {
    guard let folder else { return }
    let fm = FileManager.default
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let keys = args["keys"] as? [String] ?? []
    var fresh: [Int: [String: Any]] = [:]
    for r in args["rows"] as? [[String: Any]] ?? [] {
      guard let i = r["index"] as? Int, let path = r["path"] as? String, let cut = r["cut"] as? String,
            let a = move(path, folder), let b = move(cut, folder) else { continue }
      fresh[i] = ["path": a, "cut": b, "key": r["key"] ?? "", "height": r["height"] ?? 0, "safe": r["safe"] ?? 0, "hits": r["hits"] ?? "[]"]
    }
    let had = rows()
    var out: [[String: Any]] = []
    for (i, k) in keys.enumerated() {
      guard let row = fresh[i] ?? (i < had.count ? had[i] : nil), row["key"] as? String == k else { break }
      out.append(row)
    }
    if let data = try? JSONSerialization.data(withJSONObject: out) { ReadingWidgetBridge.defaults?.set(String(decoding: data, as: UTF8.self), forKey: key) }
    let used = Set(out.flatMap { [$0["path"] as? String, $0["cut"] as? String] }.compactMap { $0 })
    for f in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where !used.contains(f) { try? fm.removeItem(at: folder.appendingPathComponent(f)) }
    ReadingWidgetBridge.reload()
  }

  /// 앱 폴더의 그림을 앱 그룹 폴더로 옮긴다(파일 이름)
  private static func move(_ path: String, _ folder: URL) -> String? {
    let from = URL(fileURLWithPath: path), to = folder.appendingPathComponent(from.lastPathComponent)
    try? FileManager.default.removeItem(at: to)
    do { try FileManager.default.moveItem(at: from, to: to) } catch { return nil }
    return to.lastPathComponent
  }
}
