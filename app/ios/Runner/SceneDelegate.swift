import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  // UIWindowSceneDelegate declares both as optional and FlutterSceneDelegate
  // does not implement either (Flutter 3.44.8), so Swift wants `override` but
  // there is nothing to call: a `super` call is an unrecognized selector and
  // crashed build 199 at launch on iPadOS 27. test/ios_project_test.dart
  // guards against bringing the super calls back.

  override func windowScene(
    _ windowScene: UIWindowScene,
    didUpdate previousCoordinateSpace: UICoordinateSpace,
    interfaceOrientation previousInterfaceOrientation: UIInterfaceOrientation,
    traitCollection previousTraitCollection: UITraitCollection
  ) {
    OrientationChannel.shared.send(windowScene.interfaceOrientation)
  }

  @available(iOS 26.0, *)
  override func windowScene(
    _ windowScene: UIWindowScene,
    didUpdateEffectiveGeometry previousEffectiveGeometry: UIWindowScene.Geometry
  ) {
    OrientationChannel.shared.send(windowScene.effectiveGeometry.interfaceOrientation)
  }
}

/// `com.nfcarchiver.cimbar/orientation`: the interface orientation for the
/// camera screens (`lib/features/camera/capture_orientation.dart`).
/// camera_avfoundation turns its output to the device's physical orientation,
/// which on an iPad (where the app's portrait lock is ignored) often differs
/// from the interface's; Dart locks the capture to the value sent here.
/// `current` answers it; `changed` is sent whenever it turns. Values are named
/// in the UIDeviceOrientation sense the camera plugin uses, so interface
/// landscape-left (home button on the left) is `landscapeRight`.
final class OrientationChannel {
  static let shared = OrientationChannel()
  static let channelName = "com.nfcarchiver.cimbar/orientation"

  private var channel: FlutterMethodChannel?
  private var lastSent: UIInterfaceOrientation = .unknown

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: OrientationChannel.channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "current" else { return result(FlutterMethodNotImplemented) }
      result(OrientationChannel.name(for: OrientationChannel.currentInterfaceOrientation()))
    }
    self.channel = channel
  }

  func send(_ orientation: UIInterfaceOrientation) {
    guard orientation != lastSent, let name = OrientationChannel.name(for: orientation) else { return }
    lastSent = orientation
    channel?.invokeMethod("changed", arguments: name)
  }

  static func currentInterfaceOrientation() -> UIInterfaceOrientation {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    return scene?.interfaceOrientation ?? .unknown
  }

  static func name(for orientation: UIInterfaceOrientation) -> String? {
    switch orientation {
    case .portrait: return "portraitUp"
    case .portraitUpsideDown: return "portraitDown"
    case .landscapeLeft: return "landscapeRight"
    case .landscapeRight: return "landscapeLeft"
    default: return nil
    }
  }
}
