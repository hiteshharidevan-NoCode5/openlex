package com.example.openlex

import android.accessibilityservice.AccessibilityService
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.view.accessibility.AccessibilityEvent

class OpenLexAccessibilityService : AccessibilityService() {

private val upiPackages = setOf(
    "com.google.android.apps.nbu.paisa.user", // Google Pay
    "com.phonepe.app",                        // PhonePe
    "net.one97.paytm",                        // Paytm
    "in.org.npci.upiapp"                      // BHIM
)

private val pauseReceiver = object : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
        if (intent?.action == ACTION_PAUSE_ACCESSIBILITY) {
            disableSelf()
        }
    }
}

override fun onServiceConnected() {
    super.onServiceConnected()
    val filter = IntentFilter(ACTION_PAUSE_ACCESSIBILITY)
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        registerReceiver(pauseReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
    } else {
        @Suppress("UnspecifiedRegisterReceiverFlag")
        registerReceiver(pauseReceiver, filter)
    }
}

override fun onAccessibilityEvent(event: AccessibilityEvent?) {
    if (event?.eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) return
    val pkg = event.packageName?.toString() ?: return
    if (pkg in upiPackages) {
        disableSelf()
        return
    }
    // Normal Instant Word Peek handling goes here
}

override fun onInterrupt() = Unit

override fun onDestroy() {
    try {
        unregisterReceiver(pauseReceiver)
    } catch (_: IllegalArgumentException) {
        // Already unregistered or never registered
    }
    super.onDestroy()
}

companion object {
    const val ACTION_PAUSE_ACCESSIBILITY = "com.example.openlex.ACTION_PAUSE_ACCESSIBILITY"
}
}
