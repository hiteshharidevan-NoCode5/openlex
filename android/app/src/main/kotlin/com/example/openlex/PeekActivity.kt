package com.example.openlex

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class PeekActivity : FlutterActivity() {
    private val channelName = "openlex/process_text"
    private var methodChannel: MethodChannel? = null
    private var pendingWord: String? = null

    override fun getBackgroundMode(): BackgroundMode = BackgroundMode.transparent

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "getInitialLookupWord" -> {
                        val w = pendingWord
                        pendingWord = null
                        result.success(w)
                    }
                    "isPeekMode" -> result.success(true)
                    "openFullEntry" -> {
                        val word = call.arguments as? String
                        val launch = Intent(this@PeekActivity, MainActivity::class.java).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                            if (!word.isNullOrBlank()) putExtra("open_word", word)
                        }
                        startActivity(launch)
                        finish()
                        result.success(true)
                    }
                    "closePeek" -> {
                        finish()
                        overridePendingTransition(0, 0)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIncoming(intent, fromCreate = true)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncoming(intent, fromCreate = false)
    }

    private fun handleIncoming(intent: Intent?, fromCreate: Boolean) {
        if (intent == null) {
            finish()
            return
        }
        val raw = when (intent.action) {
            Intent.ACTION_PROCESS_TEXT -> intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()
            Intent.ACTION_SEND -> intent.getStringExtra(Intent.EXTRA_TEXT)
            "colordict.intent.action.SEARCH",
            "com.socialnmobile.colordict.intent.action.SEARCH",
            "goldendict.intent.action.SEARCH",
            "com.lingvo.action.SEARCH",
            "aard2.lookup" -> intent.getStringExtra("EXTRA_QUERY")
                ?: intent.getStringExtra("query")
                ?: intent.getStringExtra(Intent.EXTRA_TEXT)
                ?: intent.dataString?.substringAfterLast("/")
            else -> intent.getStringExtra("peek_word")
        }
        val clean = SmartLookupFilter.extractGenuineLookupWord(raw ?: "")
        if (clean == null) {
            finish()
            overridePendingTransition(0, 0)
            return
        }
        if (methodChannel != null && !fromCreate) {
            methodChannel?.invokeMethod("processTextLookup", clean)
        } else {
            pendingWord = clean
        }
    }
}
