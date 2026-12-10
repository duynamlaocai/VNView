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
  private var keyboardChannel: FlutterMethodChannel?
  private var k84Channel: FlutterMethodChannel?
  private var remoteTextInput: RemoteTextInputView?
  private var crossdeskKeyboardOpen = false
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

    if let controller = window?.rootViewController as? FlutterViewController {
      setUpCrossdeskKeyboard(controller: controller)
    } else {
      setUp84KeyViaRegistrar()
      setUpKeyboardViaRegistrar()
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func sceneWillConnect(window: UIWindow?, launchURL: URL?) {
    self.window = window
    GeneratedPluginRegistrant.register(with: self)
    if let controller = window?.rootViewController as? FlutterViewController {
      setUpBroadcast(controller: controller, window: window)
      setUpCrossdeskKeyboard(controller: controller)
    } else {
      setUp84KeyViaRegistrar()
      setUpKeyboardViaRegistrar()
      NSLog("[AppDelegate] scene connected without a FlutterViewController")
    }
    var launchOptions: [UIApplication.LaunchOptionsKey: Any] = [:]
    if let launchURL = launchURL {
      launchOptions[.url] = launchURL
    }
    _ = super.application(UIApplication.shared, didFinishLaunchingWithOptions: launchOptions)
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

  private func setUp84KeyViaRegistrar(messenger fallbackMessenger: FlutterBinaryMessenger? = nil) {
    if k84Channel != nil { return }
    guard let messenger = registrar(forPlugin: "VNView84Key")?.messenger() ?? fallbackMessenger else {
      return
    }
    Key84Bridge.initializeEngine()
    let ch84 = FlutterMethodChannel(name: "vnview_84key", binaryMessenger: messenger)
    k84Channel = ch84
    ch84.setMethodCallHandler { (call, result) in
      let args = call.arguments as? [String: Any]
      switch call.method {
      case "init":
        Key84Bridge.initializeEngine()
        result(true)
      case "reset":
        Key84Bridge.resetSession()
        result(true)
      case "set_lang":
        let vi = (args?["vi"] as? Bool) ?? true
        Key84Bridge.setLanguageVietnamese(vi)
        result(true)
      case "char":
        let ch = (args?["ch"] as? String) ?? ""
        let shift = (args?["shift"] as? Bool) ?? false
        result(Key84Bridge.processChar(ch, shift: shift))
      case "backspace":
        result(Key84Bridge.processBackspace())
      case "enter":
        result(Key84Bridge.processEnter())
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func activeFlutterViewController() -> FlutterViewController? {
    if let vc = window?.rootViewController as? FlutterViewController {
      return vc
    }
    for scene in UIApplication.shared.connectedScenes {
      guard let ws = scene as? UIWindowScene else { continue }
      if let vc = ws.windows.first(where: { $0.isKeyWindow })?.rootViewController as? FlutterViewController {
        return vc
      }
      if let vc = ws.windows.first?.rootViewController as? FlutterViewController {
        return vc
      }
    }
    return nil
  }

  private func setUpKeyboardViaRegistrar(messenger fallbackMessenger: FlutterBinaryMessenger? = nil) {
    if keyboardChannel != nil { return }
    guard let messenger = registrar(forPlugin: "VNViewKeyboard")?.messenger() ?? fallbackMessenger else {
      return
    }
    let channel = FlutterMethodChannel(name: "vnview_keyboard", binaryMessenger: messenger)
    keyboardChannel = channel
    NotificationCenter.default.addObserver(
      forName: UIResponder.keyboardDidHideNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      guard let self else { return }
      if self.crossdeskKeyboardOpen && (self.remoteTextInput?.isFirstResponder != true) {
        self.crossdeskKeyboardOpen = false
      }
    }
    channel.setMethodCallHandler { [weak self] (call, result) in
      guard let self else {
        result(false)
        return
      }
      switch call.method {
      case "open":
        guard let controller = self.activeFlutterViewController() else {
          result(false)
          return
        }
        self.openCrossdeskKeyboard(in: controller)
        result(true)
      case "close":
        self.closeCrossdeskKeyboard()
        result(true)
      case "toggle":
        if self.crossdeskKeyboardOpen && (self.remoteTextInput?.isFirstResponder == true) {
          self.closeCrossdeskKeyboard()
        } else if let controller = self.activeFlutterViewController() {
          self.openCrossdeskKeyboard(in: controller)
        } else {
          result(false)
          return
        }
        result(self.crossdeskKeyboardOpen)
      case "reset_context":
        self.remoteTextInput?.finishInputContext()
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func setUpCrossdeskKeyboard(controller: FlutterViewController) {
    setUp84KeyViaRegistrar(messenger: controller.binaryMessenger)
    setUpKeyboardViaRegistrar(messenger: controller.binaryMessenger)
  }

  private func ensureRemoteTextInput(in controller: FlutterViewController) -> RemoteTextInputView {
    if let existing = remoteTextInput {
      if existing.superview == nil {
        controller.view.addSubview(existing)
      }
      return existing
    }
    let editor = RemoteTextInputView()
    editor.automaticallyFocus = false
    editor.isAccessibilityElement = false
    editor.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
    controller.view.addSubview(editor)
    remoteTextInput = editor
    return editor
  }

  private func openCrossdeskKeyboard(in controller: FlutterViewController) {
    let editor = ensureRemoteTextInput(in: controller)
    controller.view.bringSubviewToFront(editor)
    editor.isHidden = false
    editor.isEnabled = true
    editor.isUserInteractionEnabled = true
    editor.prepare(
      applyEdit: { [weak self] deletions, text in
        DispatchQueue.main.async {
          self?.keyboardChannel?.invokeMethod("on_text_edit", arguments: [
            "deletions": deletions,
            "text": text
          ])
        }
        return true
      },
      key: { [weak self] code in
        DispatchQueue.main.async {
          self?.keyboardChannel?.invokeMethod("on_key", arguments: [
            "code": Int(code)
          ])
        }
      }
    )
    crossdeskKeyboardOpen = true
    let became = editor.becomeFirstResponder()
    if !became || !editor.isFirstResponder {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
        if self.crossdeskKeyboardOpen && !editor.isFirstResponder {
          controller.view.bringSubviewToFront(editor)
          _ = editor.becomeFirstResponder()
        }
      }
    }
  }

  private func closeCrossdeskKeyboard() {
    crossdeskKeyboardOpen = false
    remoteTextInput?.stop()
    remoteTextInput?.resignFirstResponder()
  }
}

/// Ported from CrossDesk RemoteSystemKeyboard.swift (RemoteTextInputView).
/// UIKit owns composition, candidate selection, keyboard switching and dictation.
/// Confirmed text is mirrored to the remote app; preedit stays in the IME.
private final class RemoteTextInputView: UITextField, UITextFieldDelegate {
  var applyEdit: ((Int, String) -> Bool)?
  var key: ((UInt) -> Void)?
  private(set) var acceptingInput = false
  var automaticallyFocus = false
  private var sentText = ""
  private var committedText = ""
  private var changeScheduled = false
  private var resetting = false
  private var generation: UInt64 = 0

  override var canBecomeFirstResponder: Bool { acceptingInput && super.canBecomeFirstResponder }

  init() {
    super.init(frame: .zero)
    delegate = self
    textColor = .clear
    tintColor = .clear
    backgroundColor = .clear
    borderStyle = .none
    keyboardType = .default
    returnKeyType = .default
    autocorrectionType = .default
    autocapitalizationType = .none
    spellCheckingType = .default
    smartQuotesType = .no
    smartDashesType = .no
    smartInsertDeleteType = .no
    inputAssistantItem.leadingBarButtonGroups = []
    inputAssistantItem.trailingBarButtonGroups = []
    addTarget(self, action: #selector(scheduleTextChange), for: .editingChanged)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func prepare(applyEdit: @escaping (Int, String) -> Bool, key: @escaping (UInt) -> Void) {
    self.applyEdit = applyEdit
    self.key = key
    if !acceptingInput {
      resetContext()
      acceptingInput = true
    }
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil && acceptingInput && automaticallyFocus { becomeFirstResponder() }
  }

  override func caretRect(for position: UITextPosition) -> CGRect { .zero }
  override func selectionRects(for range: UITextRange) -> [UITextSelectionRect] { [] }

  func textFieldDidChangeSelection(_ textField: UITextField) { scheduleTextChange() }

  override func insertText(_ text: String) {
    guard acceptingInput else { return }
    if (text == "\n" || text == "\r") && markedTextRange == nil {
      _ = textFieldShouldReturn(self)
      return
    }
    super.insertText(text)
    scheduleTextChange()
  }

  override func replace(_ range: UITextRange, withText text: String) {
    guard acceptingInput else { return }
    super.replace(range, withText: text)
    scheduleTextChange()
  }

  override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
    guard acceptingInput else { return }
    if markedTextRange == nil { committedText = text ?? "" }
    super.setMarkedText(markedText, selectedRange: selectedRange)
    scheduleTextChange()
  }

  override func unmarkText() {
    super.unmarkText()
    scheduleTextChange()
  }

  override func deleteBackward() {
    guard acceptingInput else { return }
    if !hasText && markedTextRange == nil {
      if synchronizeText() { key?(0x08) }
    } else {
      super.deleteBackward()
      scheduleTextChange()
    }
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    guard acceptingInput, markedTextRange == nil else { return false }
    if synchronizeText() {
      key?(0x0d)
      resetContext()
    }
    return false
  }

  @objc private func scheduleTextChange() {
    guard acceptingInput, !resetting, !changeScheduled else { return }
    changeScheduled = true
    let currentGeneration = generation
    DispatchQueue.main.async { [weak self] in
      guard let self, self.generation == currentGeneration else { return }
      self.changeScheduled = false
      _ = self.synchronizeText()
    }
  }

  @discardableResult
  func synchronizeText() -> Bool {
    guard acceptingInput, !resetting else { return false }
    let marked = markedTextRange
    if let marked {
      if let range = textRange(from: beginningOfDocument, to: marked.start),
         let prefix = text(in: range), prefix.hasPrefix(committedText) {
        committedText = prefix
      }
    } else {
      committedText = text ?? ""
    }
    let current = committedText
    guard current != sentText else { return marked == nil }
    let prefixCount = zip(sentText, current).prefix(while: { $0 == $1 }).count
    let deleteCount = sentText.count - prefixCount
    let insertion = String(current.dropFirst(prefixCount))
    guard applyEdit?(deleteCount, insertion) == true else {
      resetContext()
      return false
    }
    sentText = current
    if marked == nil && current.utf8.count >= 2048 { resetContext() }
    return marked == nil
  }

  func finishInputContext() {
    guard acceptingInput else { return }
    _ = synchronizeText()
    resetContext()
  }

  func stop() {
    guard acceptingInput else { return }
    _ = synchronizeText()
    acceptingInput = false
    applyEdit = nil
    key = nil
    resetContext()
  }

  private func resetContext() {
    generation &+= 1
    changeScheduled = false
    resetting = true
    super.unmarkText()
    text = ""
    sentText = ""
    committedText = ""
    resetting = false
  }
}
