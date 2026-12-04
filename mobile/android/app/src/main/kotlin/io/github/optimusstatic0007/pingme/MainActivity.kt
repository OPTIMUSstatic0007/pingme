package io.github.optimusstatic0007.pingme

import android.content.Context
import android.os.PowerManager
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var proximityLock: PowerManager.WakeLock? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pingme/call_screen")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // Earpiece call: screen off while the phone is at your ear,
                    // the way the phone app does it.
                    "proximity" -> {
                        setProximity(call.arguments as Boolean)
                        result.success(null)
                    }
                    // Video call: don't let the screen time out.
                    "keepOn" -> {
                        if (call.arguments as Boolean) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun setProximity(on: Boolean) {
        if (on) {
            if (proximityLock?.isHeld == true) return
            val power = getSystemService(Context.POWER_SERVICE) as PowerManager
            if (!power.isWakeLockLevelSupported(PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK)) return
            proximityLock = power.newWakeLock(PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK, "pingme:call")
                .apply {
                    setReferenceCounted(false)
                    acquire(4 * 60 * 60 * 1000L) // safety limit: 4 hours
                }
        } else {
            // Wait for the phone to leave the ear before the screen comes back on.
            proximityLock?.let { if (it.isHeld) it.release(PowerManager.RELEASE_FLAG_WAIT_FOR_NO_PROXIMITY) }
            proximityLock = null
        }
    }

    override fun onDestroy() {
        setProximity(false)
        super.onDestroy()
    }
}
