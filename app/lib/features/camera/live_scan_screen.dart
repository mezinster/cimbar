import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/decode/yuv_frame.dart';
import '../../core/models/decode_result.dart';
import '../../core/providers/debug_mode_provider.dart';
import '../../core/services/capture_policy.dart';
import '../../core/services/file_service.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../shared/widgets/corners_overlay_painter.dart';
import '../../shared/widgets/file_actions.dart';
import '../../shared/widgets/passphrase_prompt.dart';
import '../../shared/widgets/result_card.dart';
import 'capture_orientation.dart';
import 'live_scan_controller.dart';

class LiveScanScreen extends ConsumerStatefulWidget {
  final String passphrase;
  const LiveScanScreen({super.key, this.passphrase = ''});

  @override
  ConsumerState<LiveScanScreen> createState() => _LiveScanScreenState();
}

class _LiveScanScreenState extends ConsumerState<LiveScanScreen> with WidgetsBindingObserver {
  CameraController? _cameraController;
  bool _initializing = false;
  bool _disposed = false;
  String? _cameraError;
  bool _finishTriggered = false;
  int _tapCount = 0;
  DateTime _lastTapTime = DateTime(0);
  final ScrollController _debugScrollController = ScrollController();
  // Captured once in initState: `ref` is invalid inside dispose() because
  // flutter_riverpod's StatefulElement.unmount runs before State.dispose.
  late final LiveScanController _scan;
  // iOS: keeps the capture turned the way the interface is (an iPad ignores
  // the portrait lock below), so the preview and frames match the screen.
  late final CaptureOrientationFollower _orientation = CaptureOrientationFollower(onChanged: _relayout);
  // Android: the display's rotation, which the overlay turns sensor-oriented
  // frames by (Android 16 ignores the portrait lock on large screens).
  late final DisplayRotationTracker _displayRotation = DisplayRotationTracker(onChanged: _relayout);

  void _relayout() {
    if (mounted && !_disposed) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _scan = ref.read(liveScanControllerProvider.notifier);
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp, DeviceOrientation.portraitDown]);
    _initCamera();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scan.startScan();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _orientation.dispose();
    _displayRotation.dispose();
    _cameraController?.stopImageStream().catchError((_) {});
    _cameraController?.dispose();
    _debugScrollController.dispose();
    _scan.disposeIsolate();
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_disposed) return;
    if (state == AppLifecycleState.inactive) {
      final cam = _cameraController;
      if (cam == null) return;
      _cameraController = null;
      _orientation.detach();
      _displayRotation.detach();
      cam.stopImageStream().catchError((_) {});
      cam.dispose();
      if (mounted) setState(() {});
    } else if (state == AppLifecycleState.resumed) {
      if (_cameraController == null) _initCamera();
    }
  }

  Future<void> _initCamera() async {
    if (_initializing || _disposed) return;
    _initializing = true;
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        if (mounted) setState(() => _cameraError = 'no_camera');
        return;
      }
      final camera = cameras.firstWhere((c) => c.lensDirection == CameraLensDirection.back, orElse: () => cameras.first);
      final controller = CameraController(camera, ResolutionPreset.veryHigh, enableAudio: false, imageFormatGroup: ImageFormatGroup.yuv420);
      await controller.initialize();
      if (!mounted) {
        controller.dispose();
        return;
      }
      _cameraController = controller;
      await _orientation.attach(controller.lockCaptureOrientation);
      await _displayRotation.attach(controller);
      if (!mounted || _disposed || !identical(_cameraController, controller)) return;
      setState(() {});
      await controller.startImageStream(_onCameraImage);
    } catch (e) {
      if (mounted) setState(() => _cameraError = e.toString());
    } finally {
      _initializing = false;
    }
  }

  void _onCameraImage(CameraImage image) {
    if (_disposed) return;
    final controller = ref.read(liveScanControllerProvider.notifier);
    if (!controller.wantsFrame) return; // drop before copying anything
    // Android delivers 3 planes (YUV_420_888), iOS 2 (NV12, video range);
    // fromPlanes copies the ephemeral plane bytes and returns null otherwise.
    final frame = YuvFrame.fromPlanes(
      planes: [for (final p in image.planes) p.bytes],
      rowStrides: [for (final p in image.planes) p.bytesPerRow],
      pixelStrides: [for (final p in image.planes) p.bytesPerPixel],
      width: image.width,
      height: image.height,
    );
    if (frame == null) return;
    controller.onCameraFrame(frame);
  }

  Future<void> _applyLock(LockAction action) async {
    final cam = _cameraController;
    if (cam == null || !cam.value.isInitialized) return;
    try {
      if (action == LockAction.lock) {
        await cam.setFocusMode(FocusMode.locked);
        await cam.setExposureMode(ExposureMode.locked);
      } else if (action == LockAction.unlock) {
        await cam.setFocusMode(FocusMode.auto);
        await cam.setExposureMode(ExposureMode.auto);
      }
    } catch (_) {
      // Some devices reject lock modes; scanning continues without them.
    }
  }

  void _onStatusTap() {
    final now = DateTime.now();
    if (now.difference(_lastTapTime).inMilliseconds > 500) _tapCount = 0;
    _lastTapTime = now;
    _tapCount++;
    if (_tapCount >= 3) {
      _tapCount = 0;
      ref.read(liveScanControllerProvider.notifier).toggleDebug();
    }
  }

  String _hintText(AppLocalizations l10n, ScanHint hint) => switch (hint) {
        ScanHint.moveCloser => l10n.hintMoveCloser,
        ScanHint.moveBack => l10n.hintMoveBack,
        ScanHint.holdStill => l10n.hintHoldStill,
        ScanHint.adjustAngle => l10n.hintAdjustAngle,
        ScanHint.none => '',
      };

  /// Maps the controller's error code ('passphrase_required',
  /// 'wrong_passphrase' or 'decoder_failed:<detail>') to a localized message.
  String _errorText(AppLocalizations l10n, String code) {
    if (code == 'passphrase_required') return l10n.errorPassphraseRequired;
    if (code == 'wrong_passphrase') return l10n.errorWrongPassphrase;
    if (code.startsWith('decoder_failed:')) {
      return l10n.errorDecoderFailed(code.substring('decoder_failed:'.length));
    }
    return code;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final scanState = ref.watch(liveScanControllerProvider);
    final controller = ref.read(liveScanControllerProvider.notifier);
    controller.updateDebugMode(ref.watch(debugModeProvider));

    if (scanState.pendingLock != LockAction.none) {
      final action = scanState.pendingLock;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        controller.consumeLockAction();
        _applyLock(action);
      });
    }
    if (scanState.debugEnabled && scanState.debugLog.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_debugScrollController.hasClients) {
          _debugScrollController.jumpTo(_debugScrollController.position.maxScrollExtent);
        }
      });
    }
    if (scanState.captureStatus != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final saved = scanState.captureStatus == 'saved';
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(saved ? l10n.captureSaved : l10n.captureFailed),
          backgroundColor: saved ? Colors.green : Colors.red,
          duration: const Duration(seconds: 2),
        ));
        controller.clearCaptureStatus();
      });
    }
    if (scanState.isComplete && !_finishTriggered && !scanState.isDecrypting && scanState.result == null && scanState.errorMessage == null) {
      _finishTriggered = true;
      _cameraController?.stopImageStream().catchError((_) {});
      Future.microtask(() => controller.finish(widget.passphrase));
    }

    final cam = _cameraController;
    final previewReady = !_disposed && cam != null && cam.value.isInitialized;
    final upright = _orientation.enabled; // iOS frames come turned to the capture orientation
    final layoutSize = previewReady ? cameraLayoutSize(cam.value) : null;

    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _cameraController?.stopImageStream().catchError((_) {});
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          children: [
            if (previewReady)
              Positioned.fill(
                child: FittedBox(
                  fit: BoxFit.contain,
                  child: SizedBox(
                    // The same turn CornersOverlayPainter maps with, so the
                    // overlay and the preview always agree.
                    width: layoutSize!.width,
                    height: layoutSize.height,
                    child: CameraPreview(cam),
                  ),
                ),
              )
            else if (_cameraError != null)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Text(
                    _cameraError == 'no_camera' ? l10n.noCameraAvailable : l10n.cameraPermissionDenied,
                    style: const TextStyle(color: Colors.white, fontSize: 16),
                    textAlign: TextAlign.center,
                  ),
                ),
              )
            else
              const Center(child: CircularProgressIndicator(color: Colors.white)),
            // Aiming square + located corners
            if (previewReady)
              Positioned.fill(
                child: CustomPaint(
                  painter: CornersOverlayPainter(
                    corners: scanState.isScanning ? scanState.corners : null,
                    sourceImageWidth: scanState.imageWidth ?? cam.value.previewSize!.width.toInt(),
                    sourceImageHeight: scanState.imageHeight ?? cam.value.previewSize!.height.toInt(),
                    frameRotation: CornersOverlayPainter.frameRotationFor(
                      cam.description.sensorOrientation,
                      upright: upright,
                      displayRotation: _displayRotation.rotation ?? 0,
                    ),
                  ),
                ),
              ),
            Positioned(
              top: MediaQuery.of(context).padding.top + 8,
              left: 8,
              child: IconButton(
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close, color: Colors.white, size: 28),
                style: IconButton.styleFrom(backgroundColor: Colors.black54),
              ),
            ),
            if (scanState.debugEnabled && scanState.isScanning)
              Positioned(
                top: MediaQuery.of(context).padding.top + 8,
                right: 8,
                child: IconButton(
                  onPressed: controller.captureDebugFrame,
                  icon: const Icon(Icons.camera, color: Colors.white, size: 28),
                  style: IconButton.styleFrom(backgroundColor: Colors.black54),
                ),
              ),
            if (scanState.debugEnabled && scanState.debugLog.isNotEmpty)
              Positioned(
                left: 0,
                right: 0,
                bottom: 180,
                child: Container(
                  constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.4),
                  color: Colors.black.withValues(alpha: 0.8),
                  padding: const EdgeInsets.all(8),
                  child: ListView(
                    controller: _debugScrollController,
                    shrinkWrap: true,
                    children: [
                      for (final line in scanState.debugLog)
                        Text(line, style: const TextStyle(color: Colors.greenAccent, fontSize: 11, fontFamily: 'monospace')),
                    ],
                  ),
                ),
              ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: GestureDetector(
                onTap: _onStatusTap,
                child: Container(
                  color: Colors.black.withValues(alpha: 0.6),
                  padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(context).padding.bottom + 16),
                  child: _buildStatusPanel(l10n, scanState, controller),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusPanel(AppLocalizations l10n, LiveScanState s, LiveScanController controller) {
    if (s.result != null) {
      return LiveScanResultPanel(result: s.result!, onCancel: () => Navigator.of(context).pop());
    }
    if (s.errorMessage == 'passphrase_required' || s.errorMessage == 'wrong_passphrase') {
      // The frames are all assembled; only the passphrase is missing or wrong.
      // Ask for it here and retry the decrypt — no rescan.
      return Theme(
        data: ThemeData.dark(useMaterial3: true),
        child: PassphrasePrompt(
          errorText: s.errorMessage == 'wrong_passphrase' ? l10n.errorWrongPassphrase : null,
          busy: s.isDecrypting,
          onSubmit: (p) => controller.finish(p),
          onCancel: () => Navigator.of(context).pop(),
        ),
      );
    }
    if (s.errorMessage != null) {
      return Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.error_outline, color: Colors.red.shade300, size: 40),
        const SizedBox(height: 8),
        Text(_errorText(l10n, s.errorMessage!), style: TextStyle(color: Colors.red.shade300, fontSize: 14), textAlign: TextAlign.center),
        const SizedBox(height: 12),
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l10n.cancel, style: const TextStyle(color: Colors.white70))),
      ]);
    }
    if (s.isDecrypting) {
      return Column(mainAxisSize: MainAxisSize.min, children: [
        const CircularProgressIndicator(color: Colors.white),
        const SizedBox(height: 12),
        Text(l10n.progressDecrypting, style: const TextStyle(color: Colors.white, fontSize: 16)),
      ]);
    }
    final hint = _hintText(l10n, s.hint);
    if (s.total > 0) {
      return Column(mainAxisSize: MainAxisSize.min, children: [
        LinearProgressIndicator(value: s.rank / s.total, backgroundColor: Colors.white24, valueColor: const AlwaysStoppedAnimation(Colors.greenAccent)),
        const SizedBox(height: 12),
        Text(s.isComplete ? l10n.liveScanComplete : l10n.liveScanProgress(s.rank, s.total), style: const TextStyle(color: Colors.white, fontSize: 16)),
        if (hint.isNotEmpty) ...[const SizedBox(height: 4), Text(hint, style: const TextStyle(color: Colors.amberAccent, fontSize: 14))],
      ]);
    }
    return Column(mainAxisSize: MainAxisSize.min, children: [
      const CircularProgressIndicator(color: Colors.white54),
      const SizedBox(height: 12),
      Text(s.corners == null ? l10n.liveScanAim : l10n.liveScanSearching, style: const TextStyle(color: Colors.white70, fontSize: 16)),
      if (hint.isNotEmpty) ...[const SizedBox(height: 4), Text(hint, style: const TextStyle(color: Colors.amberAccent, fontSize: 14))],
      if (s.framesAnalyzed > 0) ...[
        const SizedBox(height: 4),
        Text(l10n.liveScanFramesAnalyzed(s.framesAnalyzed), style: const TextStyle(color: Colors.white38, fontSize: 12)),
      ],
    ]);
  }
}

/// The finished-scan panel. Scrolls inside 70% of the screen height so a long
/// text message cannot push it off a short or landscape screen.
class LiveScanResultPanel extends StatelessWidget {
  final DecodeResult result;
  final VoidCallback onCancel;

  const LiveScanResultPanel({super.key, required this.result, required this.onCancel});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.7),
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ResultCard(
            result: result,
            onOpen: () => openWithFeedback(context, () => FileService.openResult(result)),
            onExport: () => exportWithFeedback(context, () => FileService.exportBytes(result.filename, result.data)),
            onShare: () => FileService.shareResult(result),
            onShareText: (t) => SharePlus.instance.share(ShareParams(text: t)),
          ),
          const SizedBox(height: 8),
          TextButton(onPressed: onCancel, child: Text(l10n.cancel, style: const TextStyle(color: Colors.white70))),
        ]),
      ),
    );
  }
}
