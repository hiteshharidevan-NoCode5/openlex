package com.example.openlex

import android.accessibilityservice.AccessibilityService
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.view.accessibility.AccessibilityEvent

class OpenLexSelectionService : AccessibilityService() {
    private val handler = Handler(Looper.getMainLooper())
    private var pendingRunnable: Runnable? = null
    private var lastTriggeredWord: String? = null
    private var lastTriggerTime: Long = 0L

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null || event.eventType != AccessibilityEvent.TYPE_VIEW_TEXT_SELECTION_CHANGED) return
        val pkg = event.packageName?.toString() ?: return
        if (pkg == packageName) return

        val fullText = event.text?.joinToString(" ") ?: event.source?.text?.toString() ?: return
        val start = event.fromIndex
        val end = event.toIndex
        if (start < 0 || end <= start || end > fullText.length) return

        val selected = fullText.substring(start, end)
        val clean = SmartLookupFilter.extractGenuineLookupWord(selected) ?: return

        // Debounce 450ms so drag-handles finish moving before popping up
        pendingRunnable?.let { handler.removeCallbacks(it) }
        val task = Runnable {
            val now = System.currentTimeMillis()
            if (clean == lastTriggeredWord && (now - lastTriggerTime) < 3000L) return@Runnable
            lastTriggeredWord = clean
            lastTriggerTime = now

            val peekIntent = Intent(this, PeekActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION)
                putExtra("peek_word", clean)
            }
            startActivity(peekIntent)
        }
        pendingRunnable = task
        handler.postDelayed(task, 450L)
    }

    override fun onInterrupt() {
        pendingRunnable?.let { handler.removeCallbacks(it) }
    }
}
