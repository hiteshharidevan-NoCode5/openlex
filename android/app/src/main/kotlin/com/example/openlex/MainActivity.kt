package com.example.openlex

import android.content.Intent
import android.os.Bundle
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "openlex/process_text"
    private var pendingWord: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialLookupWord" -> {
                    val w = pendingWord
                    pendingWord = null
                    result.success(w)
                }
                "isPeekMode" -> result.success(false)
                "openAccessibilitySettings" -> {
                    startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    })
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        pendingWord = intent?.getStringExtra("open_word")
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val w = intent.getStringExtra("open_word")
        if (!w.isNullOrBlank()) {
            flutterEngine?.dartExecutor?.binaryMessenger?.let {
                MethodChannel(it, channelName).invokeMethod("openFullWord", w)
            }
        }
    }
}
