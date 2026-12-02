import 'dart:async';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// iOS only: `current` answers the window scene's interface orientation and
/// the native side calls `changed` when it turns (`ios/Runner/SceneDelegate.swift`).
/// Both are named as the camera plugin's [DeviceOrientation] (the
/// `UIDeviceOrientation` sense), so interface landscape-left arrives as
/// `landscapeRight` and can be handed straight to `lockCaptureOrientation`.
const interfaceOrientationChannel = MethodChannel('com.nfcarchiver.cimbar/orientation');

DeviceOrientation? parseDeviceOrientation(Object? name) => switch (name) {
      'portraitUp' => DeviceOrientation.portraitUp,
      'portraitDown' => DeviceOrientation.portraitDown,
      'landscapeLeft' => DeviceOrientation.landscapeLeft,
      'landscapeRight' => DeviceOrientation.landscapeRight,
      _ => null,
    };

bool isLandscape(DeviceOrientation o) => o == DeviceOrientation.landscapeLeft || o == DeviceOrientation.landscapeRight;

/// The box an iOS preview is laid out in before `BoxFit.contain`.
/// camera_avfoundation reports [previewSize] in the sensor's landscape terms
/// whatever the orientation, but turns the texture (and the image stream) to
/// [orientation], so the box takes that shape: a portrait box for a landscape
/// capture squeezed the picture to 9:16 and shrank it on an iPad held sideways.
Size previewBox(Size previewSize, DeviceOrientation orientation) {
  final long = math.max(previewSize.width, previewSize.height);
  final short = math.min(previewSize.width, previewSize.height);
  return isLandscape(orientation) ? Size(long, short) : Size(short, long);
}

/// What an iOS capture's buffers are turned to: the lock when one is set,
/// otherwise the plugin's own (physical) device orientation.
DeviceOrientation iosCaptureOrientation(CameraValue v) => v.lockedCaptureOrientation ?? v.deviceOrientation;

/// The size a camera preview is laid out at before `BoxFit.contain` scales
/// it to the screen. iOS: shaped by the capture orientation ([previewBox]).
/// Android: the sensor's landscape size turned to portrait when the sensor is
/// mounted at 90/270 (the screen is portrait-locked there and the plugin
/// turns its preview to match), as the screens always did.
Size cameraLayoutSize(CameraValue v, {required int sensorOrientation, required bool upright}) {
  final size = v.previewSize!;
  if (upright) return previewBox(size, iosCaptureOrientation(v));
  return sensorOrientation % 180 == 90 ? Size(size.height, size.width) : size;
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
