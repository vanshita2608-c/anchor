import Flutter
import UIKit
import CryptoKit
import LocalAuthentication
import PDFKit
import Security
import Vision

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Lets expiry reminders (flutter_local_notifications) show while Anchor is open.
    UNUserNotificationCenter.current().delegate = self as UNUserNotificationCenterDelegate
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "AnchorNative") {
      SecureEnclaveChannel.register(messenger: registrar.messenger())
      VisionOcrChannel.register(messenger: registrar.messenger())
      ScreenEventsChannel.register(messenger: registrar.messenger())
    }
  }
}

// MARK: - Secure Enclave

/// Wraps the vault key with a P-256 key that lives inside the Secure Enclave.
/// The private key can never be exported, and using it requires a successful
/// Face ID / Touch ID match for the currently enrolled biometrics, checked by
/// the Secure Enclave itself. Enrolling a new face invalidates it.
enum SecureEnclaveChannel {
  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "anchor/secure_enclave", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      let args = call.arguments as? [String: Any] ?? [:]
      let tag = (args["tag"] as? String ?? "").data(using: .utf8)!
      switch call.method {
      case "isAvailable":
        result(SecureEnclave.isAvailable)
      case "wrap":
        guard let data = (args["data"] as? FlutterStandardTypedData)?.data else {
          return result(FlutterError(code: "bad_args", message: "data missing", details: nil))
        }
        do { result(FlutterStandardTypedData(bytes: try wrap(data, tag: tag))) }
        catch { result(FlutterError(code: "wrap_failed", message: error.localizedDescription, details: nil)) }
      case "unwrap":
        guard let data = (args["data"] as? FlutterStandardTypedData)?.data else {
          return result(FlutterError(code: "bad_args", message: "data missing", details: nil))
        }
        let reason = args["reason"] as? String ?? "Unlock your vault"
        // Runs off the main thread: the Face ID prompt blocks until answered.
        DispatchQueue.global(qos: .userInitiated).async {
          do {
            let clear = try unwrap(data, tag: tag, reason: reason)
            DispatchQueue.main.async { result(FlutterStandardTypedData(bytes: clear)) }
          } catch {
            DispatchQueue.main.async {
              result(FlutterError(code: "unwrap_failed", message: error.localizedDescription, details: nil))
            }
          }
        }
      case "delete":
        deleteKey(tag: tag)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static let algorithm = SecKeyAlgorithm.eciesEncryptionCofactorVariableIVX963SHA256AESGCM

  private static func deleteKey(tag: Data) {
    SecItemDelete([
      kSecClass as String: kSecClassKey,
      kSecAttrApplicationTag as String: tag,
    ] as CFDictionary)
  }

  /// Creates a fresh Secure Enclave key (replacing any old one) and encrypts
  /// [data] to its public key. Encrypting needs no biometrics.
  private static func wrap(_ data: Data, tag: Data) throws -> Data {
    deleteKey(tag: tag)
    var error: Unmanaged<CFError>?
    guard let access = SecAccessControlCreateWithFlags(
      kCFAllocatorDefault,
      kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
      [.privateKeyUsage, .biometryCurrentSet],
      &error
    ) else { throw error!.takeRetainedValue() as Error }

    let attributes: [String: Any] = [
      kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
      kSecAttrKeySizeInBits as String: 256,
      kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
      kSecPrivateKeyAttrs as String: [
        kSecAttrIsPermanent as String: true,
        kSecAttrApplicationTag as String: tag,
        kSecAttrAccessControl as String: access,
      ],
    ]
    guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &error),
          let publicKey = SecKeyCopyPublicKey(privateKey) else { throw error!.takeRetainedValue() as Error }
    guard let sealed = SecKeyCreateEncryptedData(publicKey, algorithm, data as CFData, &error) else {
      throw error!.takeRetainedValue() as Error
    }
    return sealed as Data
  }

  /// Decrypts inside the Secure Enclave; iOS shows the Face ID prompt.
  private static func unwrap(_ data: Data, tag: Data, reason: String) throws -> Data {
    let context = LAContext()
    context.localizedReason = reason
    var item: CFTypeRef?
    let status = SecItemCopyMatching([
      kSecClass as String: kSecClassKey,
      kSecAttrApplicationTag as String: tag,
      kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
      kSecReturnRef as String: true,
      kSecUseAuthenticationContext as String: context,
    ] as CFDictionary, &item)
    guard status == errSecSuccess, let item else {
      throw NSError(domain: "anchor.se", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "No Secure Enclave key"])
    }
    let privateKey = item as! SecKey
    var error: Unmanaged<CFError>?
    guard let clear = SecKeyCreateDecryptedData(privateKey, algorithm, data as CFData, &error) else {
      throw error!.takeRetainedValue() as Error
    }
    return clear as Data
  }
}

// MARK: - Screen capture detection

/// Tells Dart when the user takes a screenshot, so Anchor can warn them and
/// record it in the audit log (data-loss prevention).
enum ScreenEventsChannel {
  private static var observer: NSObjectProtocol?

  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "anchor/screen_events", binaryMessenger: messenger)
    if let observer { NotificationCenter.default.removeObserver(observer) }
    observer = NotificationCenter.default.addObserver(
      forName: UIApplication.userDidTakeScreenshotNotification, object: nil, queue: .main
    ) { _ in
      channel.invokeMethod("screenshot", arguments: nil)
    }
  }
}

// MARK: - On-device text recognition

/// Reads the text in a photo or the first page of a PDF with Apple's Vision
/// framework, entirely on the device. Nothing is uploaded.
enum VisionOcrChannel {
  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "anchor/vision_ocr", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "recognizeText",
            let path = (call.arguments as? [String: Any])?["path"] as? String else {
        return result(FlutterMethodNotImplemented)
      }
      DispatchQueue.global(qos: .userInitiated).async {
        do {
          let lines = try recognize(path: path)
          DispatchQueue.main.async { result(lines) }
        } catch {
          DispatchQueue.main.async { result(FlutterError(code: "ocr_failed", message: error.localizedDescription, details: nil)) }
        }
      }
    }
  }

  private static func image(at path: String) -> CGImage? {
    let url = URL(fileURLWithPath: path)
    if url.pathExtension.lowercased() == "pdf" {
      guard let page = PDFDocument(url: url)?.page(at: 0) else { return nil }
      let bounds = page.bounds(for: .mediaBox)
      let scale: CGFloat = 2000 / max(bounds.width, bounds.height)
      return page.thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox).cgImage
    }
    return UIImage(contentsOfFile: path)?.cgImage
  }

  /// Returns the recognised lines, top to bottom.
  private static func recognize(path: String) throws -> [String] {
    guard let cgImage = image(at: path) else {
      throw NSError(domain: "anchor.ocr", code: 1, userInfo: [NSLocalizedDescriptionKey: "Couldn't open the image"])
    }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
    let observations = (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
    return observations.compactMap { $0.topCandidates(1).first?.string }
  }
}
