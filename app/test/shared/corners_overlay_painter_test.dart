import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cimbar_scanner/shared/widgets/corners_overlay_painter.dart';

/// The overlay maps camera-frame points onto a BoxFit.contain preview.
/// A landscape 1280x720 sensor shown on a 720x1280 portrait canvas fills it
/// exactly (scale 1, no letterbox), so the corners are easy to name.
void main() {
  const canvas = Size(720, 1280);
  const srcW = 1280, srcH = 720;

  Offset map(double x, double y, int orientation) =>
      CornersOverlayPainter.mapPoint(x, y, canvas, srcW, srcH, orientation);

  test('sensorOrientation 90 rotates the landscape frame clockwise', () {
    // (x, y) -> (H - y, x): the frame's origin lands top-right, and the
    // frame's bottom-left corner (0, 720) lands top-left.
    expect(map(0, 0, 90), const Offset(720, 0));
    expect(map(0, 720, 90), const Offset(0, 0));
    // The remaining two corners complete the portrait rectangle.
    expect(map(1280, 0, 90), const Offset(720, 1280));
    expect(map(1280, 720, 90), const Offset(0, 1280));
  });

  test('sensorOrientation 270 is the mirror of 90', () {
    expect(map(0, 0, 270), const Offset(0, 1280));
    expect(map(0, 720, 270), const Offset(720, 1280));
    expect(map(1280, 0, 270), const Offset(0, 0));
    expect(map(1280, 720, 270), const Offset(720, 0));
    // Point-symmetric about the preview centre relative to the 90 mapping.
    for (final (x, y) in [(0.0, 0.0), (0.0, 720.0), (640.0, 360.0)]) {
      final a = map(x, y, 90), b = map(x, y, 270);
      expect(a.dx + b.dx, closeTo(canvas.width, 1e-9));
      expect(a.dy + b.dy, closeTo(canvas.height, 1e-9));
    }
  });

  test('sensorOrientation 0 is identity with contain scaling', () {
    // Unrotated 1280x720 in a 720x1280 canvas: scale 720/1280 = 0.5625,
    // letterboxed vertically by (1280 - 720 * 0.5625) / 2 = 437.5.
    const scale = 720 / 1280;
    const oy = (1280 - 720 * scale) / 2;
    expect(map(0, 0, 0), const Offset(0, oy));
    expect(map(1280, 720, 0), const Offset(720, oy + 720 * scale));
    expect(map(640, 360, 0), const Offset(640 * scale, oy + 360 * scale));
  });

  test('iOS frames are upright: no turn, portrait or landscape', () {
    // camera_avfoundation reports sensorOrientation 90 for every camera but
    // turns its output to the (locked) capture orientation, so frames arrive
    // the way the screen is. Turning a portrait frame again rotated the quad
    // 90 degrees and shrank it (IMG_3003); turning a landscape one did the
    // same on an iPad held sideways.
    expect(CornersOverlayPainter.frameRotationFor(90, upright: true), 0);
    expect(CornersOverlayPainter.frameRotationFor(90, upright: false), 90);
    expect(CornersOverlayPainter.frameRotationFor(270, upright: false), 270);

    Offset up(double x, double y) => CornersOverlayPainter.mapPoint(x, y, canvas, 720, 1280, 0);
    expect(up(0, 0), const Offset(0, 0)); // TL stays top-left
    expect(up(720, 1280), const Offset(720, 1280));
    expect(up(360, 640), const Offset(360, 640));

    // Landscape 1280x720 frame on a landscape 1280x720 canvas: identity.
    const land = Size(1280, 720);
    Offset side(double x, double y) => CornersOverlayPainter.mapPoint(x, y, land, 1280, 720, 0);
    expect(side(0, 0), const Offset(0, 0));
    expect(side(1280, 0), const Offset(1280, 0));
    expect(side(0, 720), const Offset(0, 720));
    expect(side(640, 360), const Offset(640, 360));
  });

  test('Android frames turn by sensor minus display rotation', () {
    // The camera plugin turns its preview by the same total, so the quad
    // stays on the barcode when an Android tablet ignores the portrait lock.
    int rot(int sensor, int display) => CornersOverlayPainter.frameRotationFor(sensor, upright: false, displayRotation: display);
    expect(rot(90, 0), 90); // phone in portrait, as before
    expect(rot(90, 90), 0); // turned left: the landscape frame is upright
    expect(rot(90, 180), 270);
    expect(rot(90, 270), 180); // turned right: upside down until turned
    // A tablet whose natural orientation is landscape, sensor 0.
    expect(rot(0, 0), 0);
    expect(rot(0, 90), 270);
    expect(rot(0, 270), 90);
    // iOS ignores the display rotation.
    expect(CornersOverlayPainter.frameRotationFor(90, upright: true, displayRotation: 90), 0);

    // Phone turned left (sensor 90, display 90): a landscape frame on a
    // landscape canvas maps straight across.
    const land = Size(1280, 720);
    expect(CornersOverlayPainter.mapPoint(0, 0, land, 1280, 720, rot(90, 90)), Offset.zero);
    // Turned right: 180°, the frame origin lands bottom-right.
    expect(CornersOverlayPainter.mapPoint(0, 0, land, 1280, 720, rot(90, 270)), const Offset(1280, 720));
  });

  test('isRotated matches the mapping the painter uses', () {
    expect(CornersOverlayPainter.isRotated(90), isTrue);
    expect(CornersOverlayPainter.isRotated(270), isTrue);
    expect(CornersOverlayPainter.isRotated(0), isFalse);
    expect(CornersOverlayPainter.isRotated(180), isFalse);
  });
}
