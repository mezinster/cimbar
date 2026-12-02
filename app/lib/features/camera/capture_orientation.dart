import 'dart:async';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// iOS: `current` answers the window scene's interface orientation and the
/// native side calls `changed` when it turns (`ios/Runner/SceneDelegate.swift`).
/// Both are named as the camera plugin's [DeviceOrientation] (the
/// `UIDeviceOrientation` sense), so interface landscape-left arrives as
/// `landscapeRight` and can be handed straight to `lockCaptureOrientation`.
/// Android: `displayRotation` answers the display's rotation from its natural
/// orientation in degrees (`MainActivity.java`).
const interfaceOrientationChannel = MethodChannel('com.nfcarchiver.cimbar/orientation');

DeviceOrientation? parseDeviceOrientation(Object? name) => switch (name) {
      'portraitUp' => DeviceOrientation.portraitUp,
      'portraitDown' => DeviceOrientation.portraitDown,
      'landscapeLeft' => DeviceOrientation.landscapeLeft,
      'landscapeRight' => DeviceOrientation.landscapeRight,
      _ => null,
    };

bool isLandscape(DeviceOrientation o) => o == DeviceOrientation.landscapeLeft || o == DeviceOrientation.landscapeRight;

/// The box a preview is laid out in before `BoxFit.contain`. Both camera
/// plugins report [previewSize] in the sensor's landscape terms whatever the
/// orientation, but `CameraPreview` shows the picture turned to
/// [orientation], so the box takes that shape: a portrait box for a landscape
/// one squeezed the picture to 9:16 and shrank it (an iPad or an Android
/// tablet held sideways, or Photo Capture on a phone in landscape).
Size previewBox(Size previewSize, DeviceOrientation orientation) {
  final long = math.max(previewSize.width, previewSize.height);
  final short = math.min(previewSize.width, previewSize.height);
  return isLandscape(orientation) ? Size(long, short) : Size(short, long);
}

/// The orientation `CameraPreview` lays the picture out for: the lock when
/// one is set, otherwise the plugin's device orientation — the physical one
/// on iOS (hence [CaptureOrientationFollower]), the interface's on Android
/// (camera_android_camerax derives it from the display rotation).
DeviceOrientation captureOrientation(CameraValue v) => v.lockedCaptureOrientation ?? v.deviceOrientation;

/// The size a camera preview is laid out at before `BoxFit.contain` scales
/// it to the screen, on both platforms. (Android used to swap by the sensor
/// mount alone, which is right only while the screen is portrait: Android 16
/// ignores the portrait lock on large screens, and Photo Capture never had one.)
Size cameraLayoutSize(CameraValue v) => previewBox(v.previewSize!, captureOrientation(v));

/// The display's rotation from its natural orientation (Android), kept up
/// to date while a camera is attached. The camera plugin reports a new
/// device orientation whenever the display turns (including a 180° flip,
/// which changes no window size), so each report triggers a new query.
class DisplayRotationTracker {
  DisplayRotationTracker({
    required this.onChanged,
    MethodChannel channel = interfaceOrientationChannel,
    bool? enabled,
  })  : _channel = channel,
        enabled = enabled ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  /// Called after each orientation report, once the rotation is re-read.
  final VoidCallback onChanged;
  final bool enabled;
  final MethodChannel _channel;

  ValueListenable<CameraValue>? _camera;
  DeviceOrientation? _seen;
  int _query = 0;

  /// Degrees (0/90/180/270), or null until known.
  int? rotation;

  Future<void> attach(ValueListenable<CameraValue> camera) async {
    if (!enabled) return;
    detach();
    _camera = camera;
    _seen = camera.value.deviceOrientation;
    camera.addListener(_onValue);
    await _refresh();
  }

  void _onValue() {
    final o = _camera?.value.deviceOrientation;
    if (o == null || o == _seen) return;
    _seen = o;
    _refresh();
  }

  Future<void> _refresh() async {
    final q = ++_query;
    int? r;
    try {
      r = await _channel.invokeMethod<int>('displayRotation');
    } on PlatformException {
      r = null;
    } on MissingPluginException {
      r = null;
    }
    if (q != _query || _camera == null) return; // superseded or detached
    rotation = r;
    onChanged();
  }

  void detach() {
    _camera?.removeListener(_onValue);
    _camera = null;
    _query++;
  }

  void dispose() => detach();
}

/// The interface orientation as the iOS runner reports it. One instance owns
/// the channel's handler, so any number of followers can listen.
class InterfaceOrientationSource {
  InterfaceOrientationSource({MethodChannel channel = interfaceOrientationChannel}) : _channel = channel;

  static final instance = InterfaceOrientationSource();

  final MethodChannel _channel;
  final _changes = StreamController<DeviceOrientation>.broadcast();
  bool _listening = false;

  Stream<DeviceOrientation> get changes {
    _listen();
    return _changes.stream;
  }

  /// Null when the platform doesn't answer (not iOS, or no scene yet).
  Future<DeviceOrientation?> current() async {
    _listen();
    try {
      return parseDeviceOrientation(await _channel.invokeMethod<String>('current'));
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  void _listen() {
    if (_listening) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'changed') return;
      final o = parseDeviceOrientation(call.arguments);
      if (o != null) _changes.add(o);
    });
  }
}

/// Keeps an iOS capture turned the way the interface is, not the way the
/// device is held. camera_avfoundation follows the physical orientation
/// (and keeps the last one while the device lies flat), while the screen
/// follows the interface — on an iPad, which ignores the app's portrait lock,
/// the two disagree whenever rotation lock is on, the iPad lies on a table,
/// or the app runs in a window. Locking the capture to the interface makes
/// the preview, the photo and the stream frames all upright on screen.
class CaptureOrientationFollower {
  CaptureOrientationFollower({
    required this.onChanged,
    InterfaceOrientationSource? source,
    bool? enabled,
  })  : _source = source ?? InterfaceOrientationSource.instance,
        enabled = enabled ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS);

  /// Called after each lock, so the screen can lay the preview out again.
  final VoidCallback onChanged;
  final bool enabled;
  final InterfaceOrientationSource _source;

  StreamSubscription<DeviceOrientation>? _sub;
  Future<void> Function(DeviceOrientation)? _lock;
  DeviceOrientation? _last;

  /// The last interface orientation seen, if any.
  DeviceOrientation? get orientation => _last;

  /// Starts following for a freshly initialized camera; [lock] is its
  /// `lockCaptureOrientation`. Call again for each new camera.
  Future<void> attach(Future<void> Function(DeviceOrientation) lock) async {
    if (!enabled) return;
    _lock = lock;
    _sub ??= _source.changes.listen(_apply);
    final o = await _source.current() ?? _last;
    if (o != null && identical(_lock, lock)) await _apply(o);
  }

  Future<void> _apply(DeviceOrientation o) async {
    _last = o;
    final lock = _lock;
    if (lock == null) return;
    try {
      await lock(o);
    } catch (_) {
      // A camera disposed mid-turn; the next attach locks the new one.
      return;
    }
    if (identical(_lock, lock)) onChanged();
  }

  /// The camera went away (backgrounded or closed); keep listening.
  void detach() => _lock = null;

  void dispose() {
    _lock = null;
    _sub?.cancel();
    _sub = null;
  }
}
