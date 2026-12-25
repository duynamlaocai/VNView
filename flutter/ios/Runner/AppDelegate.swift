import UIKit
import Flutter
import AVFoundation
import Vision
import ImageIO

/// Top-level C-compatible function for the Rust log callback.
/// Must be a free function (not a closure) for @convention(c) compatibility.
private func rustLogBridge(_ msg: UnsafePointer<CChar>?) {
    if let msg = msg {
        NSLog("[Rust] %s", String(cString: msg))
    }
}

/// Keeps the iOS app alive in the background during an active remote desktop session
/// using a silent zero-amplitude audio loop under AVAudioSession.Category.playback (.mixWithOthers).
private final class BackgroundKeepAlive {
    static let shared = BackgroundKeepAlive()

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var isActive = false

    private init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMediaReset(_:)),
            name: AVAudioSession.mediaServicesWereResetNotification,
            object: nil
        )
    }

    func start() {
        isActive = true
        startEngineIfNeeded()
    }

    func stop() {
        isActive = false
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
        do {
            try AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        } catch {
            NSLog("[KeepAlive] Failed to deactivate audio session: %@", error.localizedDescription)
        }
    }

    private func startEngineIfNeeded() {
        guard isActive else { return }
        if let eng = engine, eng.isRunning { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)

            let eng = AVAudioEngine()
            let node = AVAudioPlayerNode()
            eng.attach(node)

            guard let format = AVAudioFormat(standardFormatWithSampleRate: 44100.0, channels: 1),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100) else {
                return
            }
            buffer.frameLength = 44100
            // Buffer is zero-initialized (pure silence)
            if let ch = buffer.floatChannelData?[0] {
                memset(ch, 0, Int(buffer.frameLength) * MemoryLayout<Float>.size)
            }

            eng.connect(node, to: eng.mainMixerNode, format: format)
            eng.mainMixerNode.outputVolume = 0.0
            try eng.start()
            node.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
            node.play()

            self.engine = eng
            self.player = node
            NSLog("[KeepAlive] Silent background audio started")
        } catch {
            NSLog("[KeepAlive] Failed to start silent audio: %@", error.localizedDescription)
        }
    }

    @objc private func handleInterruption(_ notification: Notification) {
        guard isActive,
              let info = notification.userInfo,
              let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeVal) else {
            return
        }
        if type == .ended {
            startEngineIfNeeded()
        }
    }

    @objc private func handleMediaReset(_ notification: Notification) {
        guard isActive else { return }
        player = nil
        engine = nil
        startEngineIfNeeded()
    }
}

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    do {
      try AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
    } catch {
      NSLog("Failed to configure audio mixing: %@", error.localizedDescription)
    }
    dummyMethodToEnforceBundling();

    // Register NSLog callback so Rust code can write to the iOS system log.
    // (env_logger's stderr output is not visible in release/TestFlight builds.)
    ios_set_log_callback(rustLogBridge)
    let managed = UserDefaults.standard.dictionary(forKey: "com.apple.configuration.managed")
    if let token = managed?["enrollment_token"] as? String {
        ios_set_managed_enrollment_token(token)
    }
    if let url = managed?["custom_api_url"] as? String {
        ios_set_managed_api_url(url)
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func sceneWillConnect(window: UIWindow?, launchURL: URL?) {
    self.window = window
    GeneratedPluginRegistrant.register(with: self)
    if let controller = window?.rootViewController as? FlutterViewController {
      setUpBroadcast(controller: controller, window: window)
      setUpKeepAlive(controller: controller)
    } else {
      NSLog("[AppDelegate] scene connected without a FlutterViewController")
    }
    var launchOptions: [UIApplication.LaunchOptionsKey: Any] = [:]
    if let launchURL = launchURL {
      launchOptions[.url] = launchURL
    }
    _ = super.application(UIApplication.shared, didFinishLaunchingWithOptions: launchOptions)
  }

  private func setUpKeepAlive(controller: FlutterViewController) {
    let channel = FlutterMethodChannel(
      name: "com.vnview.app/session_keepalive",
      binaryMessenger: controller.binaryMessenger
    )
    channel.setMethodCallHandler { (call, result) in
      switch call.method {
      case "start_keepalive":
        BackgroundKeepAlive.shared.start()
        result(true)
      case "stop_keepalive":
        BackgroundKeepAlive.shared.stop()
        result(true)
      case "open_app_settings":
        if let url = URL(string: UIApplication.openSettingsURLString) {
          DispatchQueue.main.async {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
          }
          result(true)
        } else {
          result(false)
        }
      case "pasteboard_change_count":
        result(UIPasteboard.general.changeCount)
      case "pasteboard_has_strings":
        result(UIPasteboard.general.hasStrings || UIPasteboard.general.hasImages)
      case "pasteboard_read_payload":
        if UIPasteboard.general.hasImages {
          DispatchQueue.global(qos: .userInitiated).async {
            guard let rawImg = UIPasteboard.general.image,
                  let cgRaw = rawImg.cgImage else {
              DispatchQueue.main.async { result(nil) }
              return
            }
            let maxDim: CGFloat = 1280.0
            let rawW = CGFloat(cgRaw.width)
            let rawH = CGFloat(cgRaw.height)
            let scale = (rawW > maxDim || rawH > maxDim) ? min(maxDim / rawW, maxDim / rawH) : 1.0
            let w = max(1, Int(floor(rawW * scale)))
            let h = max(1, Int(floor(rawH * scale)))
            let bytesPerRow = w * 4
            var rgba = Data(count: h * bytesPerRow)
            let ok = rgba.withUnsafeMutableBytes { ptr -> Bool in
              guard let base = ptr.baseAddress else { return false }
              let colorSpace = CGColorSpaceCreateDeviceRGB()
              let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
              guard let ctx = CGContext(
                data: base,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
              ) else { return false }
              ctx.interpolationQuality = .high
              ctx.draw(cgRaw, in: CGRect(x: 0, y: 0, width: w, height: h))
              return true
            }
            if ok {
              let b64 = rgba.base64EncodedString()
              DispatchQueue.main.async {
                result(["type": "image_rgba", "width": w, "height": h, "data": b64])
              }
            } else {
              DispatchQueue.main.async { result(nil) }
            }
          }
        } else if UIPasteboard.general.hasStrings,
                  let text = UIPasteboard.general.string, !text.isEmpty {
          result(["type": "text", "data": text])
        } else {
          result(nil)
        }
      case "pasteboard_write_image":
        if let args = call.arguments as? [String: Any],
           let b64 = args["base64"] as? String,
           let data = Data(base64Encoded: b64) {
          if let img = UIImage(data: data) {
            UIPasteboard.general.setItems([["public.png": data]], options: [:])
            if !UIPasteboard.general.hasImages {
              UIPasteboard.general.image = img
            }
            result(UIPasteboard.general.changeCount)
          } else {
            result(nil)
          }
        } else {
          result(nil)
        }
      case "pasteboard_write_text":
        if let args = call.arguments as? [String: Any],
           let text = args["text"] as? String {
          UIPasteboard.general.string = text
          result(UIPasteboard.general.changeCount)
        } else {
          result(nil)
        }
      case "decode_qr_image":
        if let args = call.arguments as? [String: Any],
           let path = args["path"] as? String {
          DispatchQueue.global(qos: .userInitiated).async {
            let decoded = self.decodeQrFromImageFile(path: path)
            DispatchQueue.main.async {
              result(decoded)
            }
          }
        } else {
          result(nil)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func decodeQrFromImageFile(path: String) -> String? {
    let url = URL(fileURLWithPath: path)
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let cgImg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
      return nil
    }

    // 1. Vision framework barcode detector (handles full-screen photos & small/rotated QR codes)
    let request = VNDetectBarcodesRequest()
    request.symbologies = [.qr]
    let handler = VNImageRequestHandler(cgImage: cgImg, options: [:])
    do {
      try handler.perform([request])
      if let results = request.results {
        for obs in results {
          if let payload = obs.payloadStringValue, !payload.isEmpty {
            return payload
          }
        }
      }
    } catch {
      NSLog("[QR] Vision decode error: %@", error.localizedDescription)
    }

    // 2. Fallback: CoreImage CIDetector
    let ciImg = CIImage(cgImage: cgImg)
    if let detector = CIDetector(
      ofType: CIDetectorTypeQRCode,
      context: nil,
      options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
    ) {
      for feature in detector.features(in: ciImg) {
        if let qr = feature as? CIQRCodeFeature,
           let msg = qr.messageString, !msg.isEmpty {
          return msg
        }
      }
    }
    return nil
  }

  private func setUpBroadcast(controller: FlutterViewController, window: UIWindow?) {
    // Set up the broadcast picker method channel (Flutter → native)
    let broadcastChannel = FlutterMethodChannel(name: "com.hoptodesk.app/broadcast_picker", binaryMessenger: controller.binaryMessenger)
    broadcastChannel.setMethodCallHandler { (call, result) in
        switch call.method {
        case "show_broadcast_picker":
            BroadcastPickerHelper.shared.showPicker()
            result(nil)
        case "stop_broadcast":
            BroadcastManager.shared.requestStopBroadcast()
            result(nil)
        case "get_broadcast_status":
            result(BroadcastManager.shared.isRunning)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    // Initialize BroadcastManager and give it the channel for native → Flutter events
    BroadcastManager.shared.flutterChannel = broadcastChannel

    // Set up the hidden broadcast picker for programmatic triggering
    BroadcastPickerHelper.shared.setup(in: window)

    // Register RPSystemBroadcastPickerView as a Flutter platform view (legacy, kept for compat)
    let factory = BroadcastPickerViewFactory(messenger: controller.binaryMessenger)
    registrar(forPlugin: "BroadcastPickerView")?
        .register(factory, withId: "broadcast_picker_view")
  }

  public func dummyMethodToEnforceBundling() {
      dummy_method_to_enforce_bundling();
    session_get_rgba(nil, 0);
  }
}
