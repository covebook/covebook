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
// - app.covebook/reading_widget: 홈 화면 '읽는 책' 위젯(ReadingWidgetBridge, iOS 17+ 위젯 ReadingWidget/)
// 책장 위젯(app.covebook/shelf_widget)은 Android만(Dart가 부르지 않는다)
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

// 홈 화면 '읽는 책' 위젯(Android ReadingWidgetChannel과 같은 약속, 2026-12-02). 위젯은 앱 상자 밖이라 앱 그룹 저장소로 주고받는다:
// - update: 읽는 책 · 갈피 · 타이머(JSON)를 rw.data에, 표지는 줄여 rw-cover.jpg로 옮기고 위젯을 다시 그린다
// - count: 놓인 위젯 수(앱이 켤 때 타이머를 실제 시계로 셀지 정한다)
// - takeOpen: 위젯의 '앱으로 이동'(chaekjang://widget/open?book=… · /marks?book=…)으로 열렸으면 그 대상을 한 번
// - takePending: 앱이 꺼져 있거나 뒤에 있는 동안 위젯에서 누른 재생 · 멈춤(누른 시각 순서). 앱이 앞으로 올 때 그대로 따라 한다
enum ReadingWidgetBridge {
  static let group = "group.app.covebook"
  static var pendingOpen: String?
  private static var coverKey: String?

  static func register(_ m: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "app.covebook/reading_widget", binaryMessenger: m).setMethodCallHandler { call, result in
      switch call.method {
      case "update":
        update(call.arguments as? String)
        result(0)
      case "count":
        WidgetCenter.shared.getCurrentConfigurations { r in
          let n = ((try? r.get()) ?? []).filter { $0.kind == "ReadingWidget" }.count
          DispatchQueue.main.async { result(n) }
        }
      case "takeOpen":
        result(pendingOpen)
        pendingOpen = nil
      case "takePending":
        let d = UserDefaults(suiteName: group)
        let list = d?.array(forKey: "rw.pending") ?? []
        d?.removeObject(forKey: "rw.pending")
        result(list)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// chaekjang://widget/open?book=… → 책 id(없으면 빈 글자), /marks?book=… → 'marks:책 id'
  static func opened(_ urls: [URL]) -> Bool {
    for url in urls where url.scheme == "chaekjang" && url.host == "widget" {
      let book = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "book" }?.value ?? ""
      pendingOpen = url.path == "/marks" ? "marks:\(book)" : book
      return true
    }
    return false
  }

  private static func update(_ text: String?) {
    guard let text, let defaults = UserDefaults(suiteName: group),
          var obj = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return }
    // 표지는 위젯이 읽을 수 있는 앱 그룹 폴더로(긴 변 400으로 줄여). 같은 파일이면 다시 쓰지 않는다
    let path = obj["cover"] as? String
    obj["cover"] = nil
    if let path, let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
      let dest = dir.appendingPathComponent("rw-cover.jpg")
      let stamp = ((try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date)?.timeIntervalSince1970 ?? 0
      let key = "\(path)|\(stamp)"
      if key == coverKey, FileManager.default.fileExists(atPath: dest.path) {
        obj["cover"] = "rw-cover.jpg"
      } else if let img = UIImage(contentsOfFile: path), img.size.height > 0 {
        let scale = min(1, 400 / max(img.size.width, img.size.height))
        let size = CGSize(width: img.size.width * scale, height: img.size.height * scale)
        let data = UIGraphicsImageRenderer(size: size).jpegData(withCompressionQuality: 0.85) { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
        if (try? data.write(to: dest)) != nil {
          coverKey = key
          obj["cover"] = "rw-cover.jpg"
        }
      }
    }
    if let data = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: data, encoding: .utf8) {
      defaults.set(s, forKey: "rw.data")
    }
    WidgetCenter.shared.reloadTimelines(ofKind: "ReadingWidget")
  }
}
