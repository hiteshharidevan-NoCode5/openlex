package com.example.openlex

import android.accessibilityservice.AccessibilityService
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.content.IntentFilter
import android.content.BroadcastReceiver
import android.content.Intent
import android.database.sqlite.SQLiteDatabase
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import java.io.File
import java.util.Locale

class OpenLexSelectionService : AccessibilityService() {
    private val handler = Handler(Looper.getMainLooper())
    private var pendingRunnable: Runnable? = null
    private var lastTriggeredWord: String? = null
    private var lastTriggerTime: Long = 0L
    private var overlayView: View? = null
    private var toolbarPillView: View? = null
    private var tts: TextToSpeech? = null
    private var isPlainMode: Boolean = true
    private var clipboardManager: ClipboardManager? = null

    private var lastForegroundPkg: String? = null

    private val clipListener = ClipboardManager.OnPrimaryClipChangedListener {
        try {
            val clip = clipboardManager?.primaryClip ?: return@OnPrimaryClipChangedListener
            if (clip.itemCount == 0) return@OnPrimaryClipChangedListener
            val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            if (!prefs.getBoolean("flutter.peek_enabled", false)) return@OnPrimaryClipChangedListener
            if (lastForegroundPkg == packageName) return@OnPrimaryClipChangedListener
            val text = clip.getItemAt(0).coerceToText(this)?.toString() ?: return@OnPrimaryClipChangedListener
            triggerWordLookup(text, delayMs = 150L)
        } catch (_: Exception) {}
    }

    
    private val upiPackages = setOf(
        "com.google.android.apps.nbu.paisa.user",
        "com.phonepe.app",
        "net.one97.paytm",
        "in.org.npci.upiapp"
    )

    private val pauseReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == OpenLexAccessibilityService.ACTION_PAUSE_ACCESSIBILITY) {
                disableSelf()
            }
        }
    }

    private var defineOnCopyHelper: DefineOnCopyHelper? = null

    override fun onServiceConnected() {
        defineOnCopyHelper = DefineOnCopyHelper(this) { word -> if (lastForegroundPkg != packageName) triggerWordLookup(word, delayMs = 150L) }.also { it.start() }
        super.onServiceConnected()
        val pauseFilter = IntentFilter(OpenLexAccessibilityService.ACTION_PAUSE_ACCESSIBILITY)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(pauseReceiver, pauseFilter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            registerReceiver(pauseReceiver, pauseFilter)
        }
        tts = TextToSpeech(this) { status ->
            if (status == TextToSpeech.SUCCESS) {
                tts?.language = Locale.US
            }
        }
        clipboardManager = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
        clipboardManager?.addPrimaryClipChangedListener(clipListener)
    }

    private fun isAppAllowedForPeek(pkg: String): Boolean {
        val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        if (!prefs.getBoolean("flutter.peek_enabled", false)) return false
        val raw = prefs.getString("flutter.peek_allowed_apps", "") ?: ""
        if (raw.isBlank()) return true
        val allowed = raw.split(",").map { it.trim() }.filter { it.isNotEmpty() }.toSet()
        return allowed.contains(pkg)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        defineOnCopyHelper?.setCurrentPackage(event?.packageName?.toString())
        if (event == null) return
        val pkg = event.packageName?.toString() ?: return
        if (pkg != "com.android.systemui") lastForegroundPkg = pkg
        if (pkg in upiPackages) {
            disableSelf()
            return
        }
        if (pkg == packageName || pkg == "com.android.systemui") return
        if (!isAppAllowedForPeek(pkg)) {
            dismissToolbarPill()
            return
        }
        if (event.eventType == AccessibilityEvent.TYPE_VIEW_TEXT_SELECTION_CHANGED) {
            val rawSelection = extractSelectionFromAllWindows(event)
            if (rawSelection != null) {
                dismissToolbarPill()
                triggerWordLookup(rawSelection, delayMs = 350L)
                return
            }
        }
        handler.postDelayed({ checkFloatingSelectionToolbar() }, 180L)
    }

    private fun triggerWordLookup(rawText: String, delayMs: Long) {
        val clean = SmartLookupFilter.extractGenuineLookupWord(rawText) ?: return
        pendingRunnable?.let { handler.removeCallbacks(it) }
        val task = Runnable {
            val now = System.currentTimeMillis()
            if (clean == lastTriggeredWord && (now - lastTriggerTime) < 3500L) return@Runnable
            lastTriggeredWord = clean
            lastTriggerTime = now

            val entry = lookupInLocalDbs(clean) ?: return@Runnable
            showFloatingPeekCard(entry)
        }
        pendingRunnable = task
        handler.postDelayed(task, delayMs)
    }

    private fun extractSelectionFromAllWindows(event: AccessibilityEvent): String? {
        val fullText = event.text?.joinToString(" ") ?: event.source?.text?.toString()
        val start = event.fromIndex
        val end = event.toIndex
        if (!fullText.isNullOrEmpty() && start >= 0 && end > start && end <= fullText.length) {
            return fullText.substring(start, end)
        }

        event.source?.let { src ->
            findSelectedTextInTree(src, 0)?.let { return it }
        }

        rootInActiveWindow?.let { root ->
            findSelectedTextInTree(root, 0)?.let { return it }
        }

        try {
            for (win in windows) {
                val root = win.root ?: continue
                if (root.packageName?.toString() == packageName) continue
                findSelectedTextInTree(root, 0)?.let { return it }
            }
        } catch (_: Exception) {}

        return null
    }

    private fun findSelectedTextInTree(node: AccessibilityNodeInfo?, depth: Int): String? {
        if (node == null || depth > 18) return null
        val t = node.text?.toString()
        val sStart = node.textSelectionStart
        val sEnd = node.textSelectionEnd
        if (!node.isEditable && !t.isNullOrEmpty() && sStart >= 0 && sEnd > sStart && sEnd <= t.length) {
            return t.substring(sStart, sEnd)
        }
        for (i in 0 until node.childCount) {
            val child = node.getChild(i) ?: continue
            val found = findSelectedTextInTree(child, depth + 1)
            if (found != null) return found
        }
        return null
    }

    data class QuickEntry(
        val word: String,
        val ipa: String,
        val pos: String,
        val plainDef: String,
        val scholarDef: String
    )

    private fun lookupInLocalDbs(cleanWord: String): QuickEntry? {
        val baseDirs = listOf(
            File(applicationInfo.dataDir, "databases"),
            File(applicationInfo.dataDir, "app_flutter"),
            filesDir
        )
        for (dir in baseDirs) {
            val names = dir.list() ?: continue
            for (name in names) {
                if (!name.endsWith(".db") || name.endsWith("-journal") || name.endsWith("-wal")) continue
                val f = File(dir, name)
                if (f.isFile && f.length() > 0) {
                    querySingleDb(f, cleanWord)?.let { return it }
                }
            }
        }
        return null
    }

    private fun querySingleDb(dbFile: File, cleanWord: String): QuickEntry? {
        var db: SQLiteDatabase? = null
        try {
            db = SQLiteDatabase.openDatabase(dbFile.path, null, SQLiteDatabase.OPEN_READONLY)
            var hasSimple = false
            db.rawQuery("PRAGMA table_info(definitions)", null).use { pragma ->
                while (pragma.moveToNext()) {
                    if (pragma.getString(1) == "simple_definition") {
                        hasSimple = true
                        break
                    }
                }
            }
            val simpleExpr = if (hasSimple) "COALESCE(d.simple_definition, d.definition)" else "d.definition"
            val sql = """
                SELECT w.word, COALESCE(w.ipa, ''), COALESCE(d.part_of_speech, ''),
                       $simpleExpr, d.definition
                FROM words w
                JOIN definitions d ON d.word_id = w.id
                WHERE w.word_lower = ?
                LIMIT 1
            """.trimIndent()
            db.rawQuery(sql, arrayOf(cleanWord.lowercase())).use { c ->
                if (c.moveToFirst()) {
                    return QuickEntry(
                        word = c.getString(0),
                        ipa = c.getString(1),
                        pos = c.getString(2),
                        plainDef = fixArticle(c.getString(3)),
                        scholarDef = fixArticle(c.getString(4))
                    )
                }
            }
        } catch (_: Exception) {
        } finally {
            db?.close()
        }
        return null
    }

    private fun fixArticle(t: String) = Regex("\\b([Aa])\\s+([aeiouAEIOU][a-zA-Z]*)").replace(t) { m -> if (Regex("^(uni|use|eu|one$)", RegexOption.IGNORE_CASE).containsMatchIn(m.groupValues[2])) m.value else "${if (m.groupValues[1] == "A") "An" else "an"} ${m.groupValues[2]}" }

    private fun dp(v: Int): Int = TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), resources.displayMetrics
    ).toInt()

    private fun showFloatingPeekCard(entry: QuickEntry) {
        dismissOverlay()
        val wm = getSystemService(WINDOW_SERVICE) as WindowManager

        val rootBackdrop = FrameLayout(this).apply {
            setBackgroundColor(Color.parseColor("#55000000"))
            setOnClickListener { dismissOverlay() }
        }

        val cardBg = GradientDrawable().apply {
            setColor(Color.parseColor("#F50F172A"))
            cornerRadii = floatArrayOf(
                dp(20).toFloat(), dp(20).toFloat(),
                dp(20).toFloat(), dp(20).toFloat(),
                0f, 0f, 0f, 0f
            )
            setStroke(dp(1), Color.parseColor("#3338BDF8"))
        }

        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = cardBg
            setPadding(dp(20), dp(16), dp(20), dp(24))
            setOnTouchListener { _, _ -> true }
        }

        val headerRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        val titleView = TextView(this).apply {
            text = if (entry.ipa.isNotEmpty()) "${entry.word}  /${entry.ipa}/" else entry.word
            setTextColor(Color.WHITE)
            textSize = 19f
            setTypeface(null, Typeface.BOLD)
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        }

        val speakBtn = TextView(this).apply {
            text = "🔊"
            textSize = 18f
            setPadding(dp(10), dp(4), dp(10), dp(4))
            setOnClickListener {
                tts?.speak(entry.word, TextToSpeech.QUEUE_FLUSH, null, "openlex_peek")
            }
        }

        val closeBtn = TextView(this).apply {
            text = "✕"
            setTextColor(Color.parseColor("#94A3B8"))
            textSize = 18f
            setPadding(dp(10), dp(4), dp(4), dp(4))
            setOnClickListener { dismissOverlay() }
        }

        headerRow.addView(titleView)
        headerRow.addView(speakBtn)
        headerRow.addView(closeBtn)

        val subRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(6), 0, dp(10))
        }

        val posView = TextView(this).apply {
            text = entry.pos.uppercase()
            setTextColor(Color.parseColor("#2DD4BF"))
            textSize = 11f
            setTypeface(null, Typeface.BOLD)
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        }

        val defView = TextView(this).apply {
            text = if (isPlainMode) entry.plainDef else entry.scholarDef
            setTextColor(Color.parseColor("#F1F5F9"))
            textSize = 16f
            setLineSpacing(0f, 1.35f)
        }

        val modeToggle = TextView(this).apply {
            text = if (isPlainMode) "✓ Plain English  |  Scholar" else "Plain English  |  ✓ Scholar"
            setTextColor(Color.parseColor("#38BDF8"))
            textSize = 12f
            setTypeface(null, Typeface.BOLD)
            setOnClickListener {
                isPlainMode = !isPlainMode
                text = if (isPlainMode) "✓ Plain English  |  Scholar" else "Plain English  |  ✓ Scholar"
                defView.text = if (isPlainMode) entry.plainDef else entry.scholarDef
            }
        }

        subRow.addView(posView)
        subRow.addView(modeToggle)

        val footerBtn = TextView(this).apply {
            text = "Open Full Entry in OpenLex →"
            setTextColor(Color.parseColor("#2DD4BF"))
            textSize = 13f
            setTypeface(null, Typeface.BOLD)
            gravity = Gravity.END
            setPadding(0, dp(14), 0, 0)
            setOnClickListener {
                dismissOverlay()
                val launch = Intent(this@OpenLexSelectionService, MainActivity::class.java).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                    putExtra("open_word", entry.word)
                }
                startActivity(launch)
            }
        }

        card.addView(headerRow)
        card.addView(subRow)
        card.addView(defView)
        card.addView(footerBtn)

        val cardParams = FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.BOTTOM
        )
        rootBackdrop.addView(card, cardParams)

        val wmParams = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        )

        try {
            wm.addView(rootBackdrop, wmParams)
            overlayView = rootBackdrop
        } catch (_: Exception) {
            overlayView = null
        }
    }

    private fun findCopyNodeInWindows(): AccessibilityNodeInfo? {
        try {
            for (win in windows) {
                val root = win.root ?: continue
                if (root.packageName?.toString() == packageName) continue
                val copyNodes = root.findAccessibilityNodeInfosByText("Copy")
                if (!copyNodes.isNullOrEmpty()) {
                    for (node in copyNodes) {
                        var cur: AccessibilityNodeInfo? = node
                        while (cur != null) {
                            if (cur.isClickable) return cur
                            cur = cur.parent
                        }
                    }
                    return copyNodes.firstOrNull()
                }
            }
        } catch (_: Exception) {}
        return null
    }

    private fun checkFloatingSelectionToolbar() {
        val copyNode = findCopyNodeInWindows()
        if (copyNode != null && overlayView == null) {
            showToolbarPill()
        } else if (copyNode == null) {
            dismissToolbarPill()
        }
    }

    private fun showToolbarPill() {
        return // Floating Define capsule disabled
        if (toolbarPillView != null) return
        val wm = getSystemService(WINDOW_SERVICE) as WindowManager
        val bg = GradientDrawable().apply {
            setColor(Color.parseColor("#0F172A"))
            cornerRadius = dp(24).toFloat()
            setStroke(dp(1), Color.parseColor("#38BDF8"))
        }
        val pill = TextView(this).apply {
            text = "📖 Define"
            setTextColor(Color.WHITE)
            textSize = 14f
            setTypeface(null, Typeface.BOLD)
            background = bg
            setPadding(dp(16), dp(10), dp(16), dp(10))
            setOnClickListener {
                val copyBtn = findCopyNodeInWindows()
                dismissToolbarPill()
                copyBtn?.performAction(AccessibilityNodeInfo.ACTION_CLICK)
                handler.postDelayed({
                    val launch = Intent(this@OpenLexSelectionService, PeekActivity::class.java).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                        putExtra("from_clipboard", true)
                    }
                    startActivity(launch)
                }, 220L)
            }
        }
        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.END
            x = dp(16)
            y = dp(72)
        }
        try {
            wm.addView(pill, params)
            toolbarPillView = pill
        } catch (_: Exception) {}
    }

    private fun dismissToolbarPill() {
        toolbarPillView?.let { v ->
            try { (getSystemService(WINDOW_SERVICE) as WindowManager).removeView(v) } catch (_: Exception) {}
        }
        toolbarPillView = null
    }

    private fun dismissOverlay() {
        overlayView?.let { v ->
            try {
                val wm = getSystemService(WINDOW_SERVICE) as WindowManager
                wm.removeView(v)
            } catch (_: Exception) {}
        }
        overlayView = null
        dismissToolbarPill()
    }

    override fun onInterrupt() {
        pendingRunnable?.let { handler.removeCallbacks(it) }
        dismissOverlay()
    }

    override fun onDestroy() {
        defineOnCopyHelper?.stop()
        defineOnCopyHelper = null
        try {
            clipboardManager?.removePrimaryClipChangedListener(clipListener)
        } catch (_: Exception) {}
        dismissOverlay()
        tts?.shutdown()
        try { unregisterReceiver(pauseReceiver) } catch (_: IllegalArgumentException) {}
        super.onDestroy()
    }
}
