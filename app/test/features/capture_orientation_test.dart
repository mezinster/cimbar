import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cimbar_scanner/features/camera/capture_orientation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('previewBox', () {
    const sensor = Size(1920, 1080); // what camera_avfoundation reports

    test('portrait capture: a portrait box', () {
      expect(previewBox(sensor, DeviceOrientation.portraitUp), const Size(1080, 1920));
      expect(previewBox(sensor, DeviceOrientation.portraitDown), const Size(1080, 1920));
    });

    test('landscape capture: a landscape box (an iPad held sideways)', () {
      expect(previewBox(sensor, DeviceOrientation.landscapeLeft), const Size(1920, 1080));
      expect(previewBox(sensor, DeviceOrientation.landscapeRight), const Size(1920, 1080));
    });

    test('does not depend on how previewSize is reported', () {
      expect(previewBox(const Size(1080, 1920), DeviceOrientation.landscapeLeft), const Size(1920, 1080));
      expect(previewBox(const Size(1080, 1920), DeviceOrientation.portraitUp), const Size(1080, 1920));
    });
  });

  group('cameraLayoutSize (both platforms)', () {
    const back = CameraDescription(name: '0', lensDirection: CameraLensDirection.back, sensorOrientation: 90);
    CameraValue value(DeviceOrientation device, {DeviceOrientation? locked}) => const CameraValue.uninitialized(back)
        .copyWith(isInitialized: true, previewSize: const Size(1920, 1080), deviceOrientation: device, lockedCaptureOrientation: locked == null ? const Optional.absent() : Optional.of(locked));

    test('follows the orientation CameraPreview lays out for', () {
      expect(cameraLayoutSize(value(DeviceOrientation.portraitUp)), const Size(1080, 1920));
      // An Android tablet held sideways: the plugin reports the interface's
      // orientation, and the box must be landscape too (it was portrait).
      expect(cameraLayoutSize(value(DeviceOrientation.landscapeLeft)), const Size(1920, 1080));
      expect(cameraLayoutSize(value(DeviceOrientation.landscapeRight)), const Size(1920, 1080));
    });

    test('a capture lock wins over the device orientation (iOS)', () {
      expect(cameraLayoutSize(value(DeviceOrientation.portraitUp, locked: DeviceOrientation.landscapeRight)), const Size(1920, 1080));
      expect(cameraLayoutSize(value(DeviceOrientation.landscapeLeft, locked: DeviceOrientation.portraitUp)), const Size(1080, 1920));
    });
  });

  group('DisplayRotationTracker', () {
    const channel = MethodChannel('test/rotation');
    const back = CameraDescription(name: '0', lensDirection: CameraLensDirection.back, sensorOrientation: 90);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late int displayRotation;
    late int queries;

    setUp(() {
      displayRotation = 0;
      queries = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'displayRotation') return null;
        queries++;
        return displayRotation;
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    ValueNotifier<CameraValue> camera() =>
        ValueNotifier(const CameraValue.uninitialized(back).copyWith(deviceOrientation: DeviceOrientation.portraitUp));

    Future<void> turn(ValueNotifier<CameraValue> cam, DeviceOrientation o, int degrees) async {
      displayRotation = degrees;
      cam.value = cam.value.copyWith(deviceOrientation: o);
      await Future<void>.delayed(Duration.zero);
    }

    test('reads the rotation on attach and again on each orientation report', () async {
      var changed = 0;
      final t = DisplayRotationTracker(onChanged: () => changed++, channel: channel, enabled: true);
      final cam = camera();
      await t.attach(cam);
      expect(t.rotation, 0);
      expect(changed, 1);

      await turn(cam, DeviceOrientation.landscapeLeft, 90);
      expect(t.rotation, 90);
      // A 180° flip changes no window size, only the orientation report.
      await turn(cam, DeviceOrientation.landscapeRight, 270);
      expect(t.rotation, 270);
      expect(changed, 3);

      // Other value changes (focus, streaming) don't query.
      final before = queries;
      cam.value = cam.value.copyWith(isStreamingImages: true);
      await Future<void>.delayed(Duration.zero);
      expect(queries, before);
      t.dispose();
    });

    test('a detached camera is no longer followed', () async {
      var changed = 0;
      final t = DisplayRotationTracker(onChanged: () => changed++, channel: channel, enabled: true);
      final cam = camera();
      await t.attach(cam);
      t.detach();
      await turn(cam, DeviceOrientation.landscapeLeft, 90);
      expect(changed, 1);
      expect(t.rotation, 0);
    });

    test('disabled (not Android): never queries', () async {
      final t = DisplayRotationTracker(onChanged: () {}, channel: channel, enabled: false);
      await t.attach(camera());
      expect(queries, 0);
      expect(t.rotation, isNull);
    });

    test('no platform answer: rotation stays null', () async {
      final t = DisplayRotationTracker(onChanged: () {}, channel: const MethodChannel('test/none'), enabled: true);
      await t.attach(camera());
      expect(t.rotation, isNull);
      t.dispose();
    });
  });

  test('parseDeviceOrientation', () {
    expect(parseDeviceOrientation('portraitUp'), DeviceOrientation.portraitUp);
    expect(parseDeviceOrientation('portraitDown'), DeviceOrientation.portraitDown);
    expect(parseDeviceOrientation('landscapeLeft'), DeviceOrientation.landscapeLeft);
    expect(parseDeviceOrientation('landscapeRight'), DeviceOrientation.landscapeRight);
    expect(parseDeviceOrientation(null), isNull);
    expect(parseDeviceOrientation('faceUp'), isNull);
  });

  group('CaptureOrientationFollower', () {
    const channel = MethodChannel('test/orientation');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? current;

    setUp(() {
      current = 'landscapeRight';
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'current') return current;
        return null;
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    Future<void> pushChange(String name) async {
      await messenger.handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(MethodCall('changed', name)),
        (_) {},
      );
      await Future<void>.delayed(Duration.zero);
    }

    test('locks the camera to the interface orientation on attach and on each turn', () async {
      final locks = <DeviceOrientation>[];
      var changed = 0;
      final f = CaptureOrientationFollower(
        onChanged: () => changed++,
        source: InterfaceOrientationSource(channel: channel),
        enabled: true,
      );
      await f.attach((o) async => locks.add(o));
      expect(locks, [DeviceOrientation.landscapeRight]);
      expect(changed, 1);

      await pushChange('portraitUp');
      expect(locks, [DeviceOrientation.landscapeRight, DeviceOrientation.portraitUp]);
      expect(changed, 2);
      expect(f.orientation, DeviceOrientation.portraitUp);
      f.dispose();
    });

    test('a detached camera is not locked; the next camera gets the latest orientation', () async {
      final first = <DeviceOrientation>[];
      final f = CaptureOrientationFollower(
        onChanged: () {},
        source: InterfaceOrientationSource(channel: channel),
        enabled: true,
      );
      await f.attach((o) async => first.add(o));
      f.detach();
      await pushChange('landscapeLeft');
      expect(first, [DeviceOrientation.landscapeRight]);

      current = null; // the platform has no answer this time
      final second = <DeviceOrientation>[];
      await f.attach((o) async => second.add(o));
      expect(second, [DeviceOrientation.landscapeLeft]);
      f.dispose();
    });

    test('a lock that throws (camera disposed mid-turn) is swallowed', () async {
      var changed = 0;
      final f = CaptureOrientationFollower(
        onChanged: () => changed++,
        source: InterfaceOrientationSource(channel: channel),
        enabled: true,
      );
      await f.attach((o) async => throw CameraGoneError());
      expect(changed, 0);
      f.dispose();
    });

    test('disabled (not iOS): does nothing', () async {
      final locks = <DeviceOrientation>[];
      final f = CaptureOrientationFollower(
        onChanged: () {},
        source: InterfaceOrientationSource(channel: channel),
        enabled: false,
      );
      await f.attach((o) async => locks.add(o));
      expect(locks, isEmpty);
      f.dispose();
    });

    test('no platform answer: current() is null', () async {
      expect(await InterfaceOrientationSource(channel: const MethodChannel('test/none')).current(), isNull);
    });
  });
}

class CameraGoneError implements Exception {}
