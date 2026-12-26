package com.example.openlex

import android.content.Intent
import android.content.pm.PackageManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val accessibilityChannelName = "com.example.openlex/accessibility"
    private val processTextChannelName = "openlex/process_text"
    private var processTextChannel: MethodChannel? = null
    private var pendingWord: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        pendingWord = extractWord(intent)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, accessibilityChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pauseAccessibility" -> {
                        val intent = Intent(OpenLexAccessibilityService.ACTION_PAUSE_ACCESSIBILITY).apply {
                            setPackage(packageName)
                        }
                        sendBroadcast(intent)
                        result.success(true)
                    }
                    "openAccessibilitySettings" -> {
                        val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        processTextChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, processTextChannelName).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "isPeekMode" -> result.success(false)
                    "getInitialLookupWord", "getInitialWord", "getProcessText", "getPendingWord" -> {
                        val w = pendingWord
                        pendingWord = null
                        result.success(w)
                    }
                    "getInstalledApps" -> {
                        try {
                            val pm = packageManager
                            val apps = pm.getInstalledApplications(PackageManager.GET_META_DATA)
                                .mapNotNull { app ->
                                    if (pm.getLaunchIntentForPackage(app.packageName) == null) return@mapNotNull null
                                    val label = pm.getApplicationLabel(app)?.toString() ?: app.packageName
                                    mapOf("name" to label, "pkg" to app.packageName)
                                }
                                .sortedBy { (it["name"] ?: "").lowercase() }
                            result.success(apps)
                        } catch (e: Exception) {
                            result.success(listOf("").drop(1))
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val w = extractWord(intent)
        if (!w.isNullOrBlank()) {
            pendingWord = w
            processTextChannel?.invokeMethod("openFullWord", w)
        }
    }

    private fun extractWord(intent: Intent?): String? {
        if (intent == null) return null
        val fromExtra = intent.getStringExtra("open_word")?.trim()
        if (!fromExtra.isNullOrEmpty()) return fromExtra
        if (intent.action == Intent.ACTION_PROCESS_TEXT) {
            return intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()?.trim()
        }
        return null
    }
}
