import UIKit
import Flutter
import AVFoundation

/// Top-level C-compatible function for the Rust log callback.
/// Must be a free function (not a closure) for @convention(c) compatibility.
private func rustLogBridge(_ msg: UnsafePointer<CChar>?) {
    if let msg = msg {
        NSLog("[Rust] %s", String(cString: msg))
    }
}

@main
@objc class AppDelegate: FlutterAppDelegate {
  private var vietimeChannelRegistered = false
  private var vietimeLoaded = false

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

    let ok = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    if let controller = window?.rootViewController as? FlutterViewController {
      setUpVietime(controller: controller)
    }
    return ok
  }

  func sceneWillConnect(window: UIWindow?, launchURL: URL?) {
    self.window = window
    GeneratedPluginRegistrant.register(with: self)
    if let controller = window?.rootViewController as? FlutterViewController {
      setUpBroadcast(controller: controller, window: window)
      setUpVietime(controller: controller)
    } else {
      NSLog("[AppDelegate] scene connected without a FlutterViewController")
    }
    var launchOptions: [UIApplication.LaunchOptionsKey: Any] = [:]
    if let launchURL = launchURL {
      launchOptions[.url] = launchURL
    }
    _ = super.application(UIApplication.shared, didFinishLaunchingWithOptions: launchOptions)
  }

  private func loadVietimeFramework() -> Bool {
    if vietimeLoaded { return true }
    if NSClassFromString("VTUnikey") != nil {
      vietimeLoaded = true
      return true
    }
    if let fwDir = Bundle.main.privateFrameworksPath {
      let path = (fwDir as NSString).appendingPathComponent("Vietime.framework/Vietime")
      if dlopen(path, RTLD_NOW) != nil && NSClassFromString("VTUnikey") != nil {
        vietimeLoaded = true
        return true
      }
    }
    return false
  }

  private func getSharedUnikey() -> NSObject? {
    guard loadVietimeFramework(),
          let cls = NSClassFromString("VTUnikey") as? NSObject.Type else {
      return nil
    }
    let sel = NSSelectorFromString("sharedInstance")
    guard cls.responds(to: sel),
          let unmanaged = cls.perform(sel) else {
      return nil
    }
    return unmanaged.takeUnretainedValue() as? NSObject
  }

  private func setUpVietime(controller: FlutterViewController) {
    guard !vietimeChannelRegistered else { return }
    vietimeChannelRegistered = true
    let channel = FlutterMethodChannel(
      name: "com.vnview.app/vietime",
      binaryMessenger: controller.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "isAvailable":
        result(self.loadVietimeFramework())
      case "reset":
        if let uk = self.getSharedUnikey() {
          let sel = NSSelectorFromString("resetBufferWithPreceedString:")
          if uk.responds(to: sel) {
            _ = uk.perform(sel, with: "")
          }
        }
        result(nil)
      case "processString":
        guard let text = call.arguments as? String,
              let uk = self.getSharedUnikey() else {
          result(nil)
          return
        }
        let sel = NSSelectorFromString("processString:")
        guard uk.responds(to: sel),
              let res = uk.perform(sel, with: text)?.takeUnretainedValue() as? NSObject else {
          result(nil)
          return
        }
        let bs = (res.value(forKey: "backspacesCount") as? Int) ?? 0
        let out = (res.value(forKey: "processedString") as? String) ?? ""
        result(["backspaces": bs, "text": out])
      case "processBackspace":
        guard let uk = self.getSharedUnikey() else {
          result(nil)
          return
        }
        let sel = NSSelectorFromString("processBackspace")
        guard uk.responds(to: sel),
              let res = uk.perform(sel)?.takeUnretainedValue() as? NSObject else {
          result(nil)
          return
        }
        let bs = (res.value(forKey: "backspacesCount") as? Int) ?? 0
        let out = (res.value(forKey: "processedString") as? String) ?? ""
        result(["backspaces": bs, "text": out])
      default:
        result(FlutterMethodNotImplemented)
      }
    }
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
