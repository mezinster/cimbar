import 'dart:typed_data';

import 'package:flutter/material.dart';

/// Draws the static aiming square and, when known, the located finder quad.
/// Maps camera-frame coordinates to the screen for a BoxFit.contain preview,
/// turning the frame by [frameRotation] first (see [frameRotationFor]).
class CornersOverlayPainter extends CustomPainter {
  final Float64List? corners; // tl,tr,bl,br as x,y pairs (frame px)
  final int sourceImageWidth;
  final int sourceImageHeight;
  final int frameRotation;

  CornersOverlayPainter({required this.corners, required this.sourceImageWidth, required this.sourceImageHeight, required this.frameRotation});

  Offset _map(double x, double y, Size size) =>
      mapPoint(x, y, size, sourceImageWidth, sourceImageHeight, frameRotation);

  /// True when a rotation of [degrees] turns the source frame's axes, so the
  /// preview is laid out with width and height swapped. The screen's preview
  /// sizing must use the same rule as this painter or the overlay drifts.
  static bool isRotated(int degrees) => degrees == 90 || degrees == 270;

  /// The turn the overlay must still apply to an image-stream frame.
  /// Android delivers frames in the sensor's orientation (ImageAnalysis'
  /// target rotation is metadata only), so a back camera's frame turns by
  /// `(sensorOrientation - displayRotation)` — the same total
  /// camera_android_camerax turns its preview by. [displayRotation] is the
  /// display's rotation from its natural orientation; 0 is the portrait-locked
  /// phone this used to assume, which Android 16 tablets no longer honour.
  /// iOS frames are [upright]: camera_avfoundation reports
  /// `sensorOrientation: 90` for every camera but turns its video output to
  /// the capture orientation, which the screens lock to the interface's, so
  /// a frame is already the way the screen is, portrait or landscape.
  /// (Guessing from the frame's shape, as before, turned a landscape iOS
  /// frame on an iPad held sideways by 90°.)
  static int frameRotationFor(int sensorOrientation, {required bool upright, int displayRotation = 0}) =>
      upright ? 0 : (sensorOrientation - displayRotation + 360) % 360;

  /// Maps one source-frame point to the `BoxFit.contain` preview area:
  /// rotate by [frameRotation], then scale and center.
  /// 90 deg CW is `(x, y) -> (H - y, x)`.
  @visibleForTesting
  static Offset mapPoint(double x, double y, Size size, int sourceW, int sourceH, int frameRotation) {
    final rotated = isRotated(frameRotation);
    final rw = rotated ? sourceH.toDouble() : sourceW.toDouble();
    final rh = rotated ? sourceW.toDouble() : sourceH.toDouble();
    final scale = (size.width / rw < size.height / rh) ? size.width / rw : size.height / rh; // contain
    final ox = (size.width - rw * scale) / 2, oy = (size.height - rh * scale) / 2;
    double rx, ry;
    if (frameRotation == 90) {
      rx = sourceH - y;
      ry = x;
    } else if (frameRotation == 270) {
      rx = y;
      ry = sourceW - x;
    } else if (frameRotation == 180) {
      rx = sourceW - x;
      ry = sourceH - y;
    } else {
      rx = x;
      ry = y;
    }
    return Offset(ox + rx * scale, oy + ry * scale);
  }

  @override
  void paint(Canvas canvas, Size size) {
    // Aiming square: 70% of the shorter side, centered.
    final side = (size.width < size.height ? size.width : size.height) * 0.7;
    final rect = Rect.fromCenter(center: Offset(size.width / 2, size.height / 2), width: side, height: side);
    final guide = Paint()
      ..color = Colors.white70
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    const tick = 28.0;
    for (final (cx, cy, sx, sy) in [
      (rect.left, rect.top, 1.0, 1.0),
      (rect.right, rect.top, -1.0, 1.0),
      (rect.left, rect.bottom, 1.0, -1.0),
      (rect.right, rect.bottom, -1.0, -1.0),
    ]) {
      canvas.drawLine(Offset(cx, cy), Offset(cx + sx * tick, cy), guide);
      canvas.drawLine(Offset(cx, cy), Offset(cx, cy + sy * tick), guide);
    }
    final c = corners;
    if (c == null) return;
    final pts = [_map(c[0], c[1], size), _map(c[2], c[3], size), _map(c[6], c[7], size), _map(c[4], c[5], size)];
    final path = Path()..moveTo(pts[0].dx, pts[0].dy);
    for (final p in pts.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    path.close();
    canvas.drawPath(path, Paint()..color = Colors.green.withValues(alpha: 0.15)..style = PaintingStyle.fill);
    canvas.drawPath(path, Paint()..color = Colors.greenAccent..style = PaintingStyle.stroke..strokeWidth = 3);
    canvas.drawCircle(pts[0], 6, Paint()..color = Colors.orangeAccent); // TL marker
  }

  @override
  bool shouldRepaint(CornersOverlayPainter old) =>
      old.corners != corners || old.sourceImageWidth != sourceImageWidth || old.sourceImageHeight != sourceImageHeight || old.frameRotation != frameRotation;
}
