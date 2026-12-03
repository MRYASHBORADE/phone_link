package com.yash.net_control

import android.accessibilityservice.AccessibilityService
import android.content.ComponentName
import android.content.Context
import android.os.Build
import android.provider.Settings
import android.view.accessibility.AccessibilityEvent

/**
 * Turns the screen off and locks it, like the power button, when the other
 * phone asks. Accessibility (not device admin) so fingerprint / face unlock
 * keep working afterwards. Reads no screen content.
 */
class LockService : AccessibilityService() {

    override fun onServiceConnected() {
        instance = this
    }

    override fun onUnbind(intent: android.content.Intent?): Boolean {
        if (instance === this) instance = null
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}

    override fun onInterrupt() {}

    companion object {
        @Volatile private var instance: LockService? = null

        /** Turned on in Settings > Accessibility (the service may still be binding). */
        fun enabled(ctx: Context): Boolean {
            val me = ComponentName(ctx, LockService::class.java).flattenToString()
            val list = Settings.Secure.getString(
                ctx.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
            ) ?: return false
            return list.split(':').any { it.equals(me, ignoreCase = true) }
        }

        /** null on success, else why it failed: noaccess | old | fail. */
        fun lock(ctx: Context): String? {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return "old"
            val s = instance ?: return "noaccess"
            return if (s.performGlobalAction(GLOBAL_ACTION_LOCK_SCREEN)) null else "fail"
        }
    }
}
