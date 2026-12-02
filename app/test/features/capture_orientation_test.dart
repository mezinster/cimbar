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
