package com.nfcarchiver.cimbar;

import android.os.Build;
import android.view.Display;
import android.view.Surface;
import androidx.annotation.NonNull;
import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.MethodChannel;

public class MainActivity extends FlutterActivity {
    /**
     * Same channel as iOS's interface orientation (SceneDelegate.swift); on
     * Android it answers {@code displayRotation}: the display's rotation from
     * its natural orientation in degrees (0/90/180/270). Camera stream frames
     * arrive in the sensor's orientation, so the Live Scan overlay turns them
     * by (sensorOrientation - displayRotation), the same total the camera
     * plugin turns its preview by (lib/features/camera/capture_orientation.dart).
     */
    static final String ORIENTATION_CHANNEL = "com.nfcarchiver.cimbar/orientation";

    @Override
    public void configureFlutterEngine(@NonNull FlutterEngine flutterEngine) {
        super.configureFlutterEngine(flutterEngine);
        new PhotoEncoder(flutterEngine.getDartExecutor().getBinaryMessenger());
        new MethodChannel(flutterEngine.getDartExecutor().getBinaryMessenger(), ORIENTATION_CHANNEL)
                .setMethodCallHandler((call, result) -> {
                    if ("displayRotation".equals(call.method)) {
                        result.success(displayRotationDegrees());
                    } else {
                        result.notImplemented();
                    }
                });
    }

    @SuppressWarnings("deprecation")
    private int displayRotationDegrees() {
        Display display = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R
                ? getDisplay()
                : getWindowManager().getDefaultDisplay();
        if (display == null) return 0;
        switch (display.getRotation()) {
            case Surface.ROTATION_90: return 90;
            case Surface.ROTATION_180: return 180;
            case Surface.ROTATION_270: return 270;
            default: return 0;
        }
    }
}
