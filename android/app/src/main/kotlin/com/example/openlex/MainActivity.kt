package com.example.openlex

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "openlex/process_text"
    private var methodChannel: MethodChannel? = null
    private var pendingWord: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName).apply {
            setMethodCallHandler { call, result ->
                if (call.method == "getInitialLookupWord") {
                    val word = pendingWord
                    pendingWord = null
                    result.success(word)
                } else {
                    result.notImplemented()
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleLookupIntent(intent, fromCreate = true)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleLookupIntent(intent, fromCreate = false)
    }

    private fun handleLookupIntent(intent: Intent?, fromCreate: Boolean) {
        if (intent == null) return
        val action = intent.action
        val rawText = when (action) {
            Intent.ACTION_PROCESS_TEXT -> intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()
            Intent.ACTION_SEND -> intent.getStringExtra(Intent.EXTRA_TEXT)
            else -> null
        } ?: return

        val cleanWord = extractGenuineLookupWord(rawText)
        if (cleanWord == null) {
            // Non-vocabulary selection (URL, OTP, digits, or long paragraph): stay out of the user's way
            if (fromCreate) {
                finish()
            } else {
                moveTaskToBack(true)
            }
            return
        }

        if (methodChannel != null && !fromCreate) {
            methodChannel?.invokeMethod("processTextLookup", cleanWord)
        } else {
            pendingWord = cleanWord
        }
    }

    /**
     * On-device Smart Intent Filter:
     * - Accepts 1 to 3 alphabetic/hyphenated words (e.g., "ephemeral", "in vitro", "well-being")
     * - Rejects URLs, emails, file paths, digits/OTPs, and sentences (> 3 words)
     */
    private fun extractGenuineLookupWord(raw: String): String? {
        val trimmed = raw.trim().trim('"', '\'', '.', ',', ';', ':', '!', '?', '(', ')', '[', ']')
        if (trimmed.length < 2 || trimmed.length > 48) return null

        val lower = trimmed.lowercase()
        if (lower.contains("http://") || lower.contains("https://") || lower.contains("www.") ||
            lower.contains("@") || lower.contains("/") || lower.contains("\\")) {
            return null
        }
        // Reject digits (OTPs, phone numbers, prices, model numbers)
        if (trimmed.any { it.isDigit() }) return null

        val words = trimmed.split(Regex("\\s+")).filter { it.isNotEmpty() }
        if (words.isEmpty() || words.size > 3) return null

        // Every token must be letters with optional internal hyphens/apostrophes
        val validToken = Regex("^[a-zA-Z]+([-'][a-zA-Z]+)*$")
        if (!words.all { validToken.matches(it) }) return null

        return words.joinToString(" ").lowercase()
    }
}
