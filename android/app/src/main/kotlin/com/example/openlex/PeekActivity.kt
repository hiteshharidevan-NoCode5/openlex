package com.example.openlex

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.database.sqlite.SQLiteDatabase
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.speech.tts.TextToSpeech
import android.util.TypedValue
import android.view.Gravity
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import java.io.File
import java.util.Locale

class PeekActivity : Activity() {
    private var tts: TextToSpeech? = null
    private var isPlainMode = true

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        tts = TextToSpeech(this) { if (it == TextToSpeech.SUCCESS) tts?.language = Locale.US }
        handleIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIntent(intent)
    }

    private fun handleIntent(intent: Intent?) {
        val raw = if (intent?.getBooleanExtra("from_clipboard", false) == true) {
            val cm = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            cm.primaryClip?.getItemAt(0)?.coerceToText(this)?.toString()
        } else when (intent?.action) {
            Intent.ACTION_PROCESS_TEXT -> intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()
            Intent.ACTION_SEND -> intent.getStringExtra(Intent.EXTRA_TEXT)
            "colordict.intent.action.SEARCH",
            "com.socialnmobile.colordict.intent.action.SEARCH",
            "goldendict.intent.action.SEARCH",
            "com.lingvo.action.SEARCH",
            "android.intent.action.DEFINE",
            "android.intent.action.SEARCH",
            "aard2.lookup" -> intent.getStringExtra("EXTRA_QUERY")
                ?: intent.getStringExtra("query")
                ?: intent.getStringExtra(Intent.EXTRA_TEXT)
                ?: intent.dataString?.substringAfterLast("/")
            else -> intent?.getStringExtra("peek_word")
        }
        val clean = SmartLookupFilter.extractGenuineLookupWord(raw ?: "")
        if (clean == null) {
            finish()
            return
        }
        val entry = queryLocalDatabases(clean)
        renderFloatingCard(clean, entry)
    }

    data class PeekSense(val pos: String, val plain: String, val scholar: String)
    data class PeekResult(val word: String, val ipa: String, val senses: List<PeekSense>)

    private fun findAllDbFiles() = listOf(
        File(applicationInfo.dataDir, "databases"),
        File(applicationInfo.dataDir, "app_flutter"),
        filesDir
    ).filter { it.exists() && it.isDirectory }
        .flatMap { it.listFiles()?.toList() ?: emptyList() }
        .filter { it.isFile && it.name.endsWith(".db") && !it.name.endsWith("-journal") && !it.name.endsWith("-wal") }
        .distinctBy { it.canonicalPath }

    private fun queryLocalDatabases(wordLower: String): PeekResult? {
        val dbFiles = findAllDbFiles()
        var ipa = ""
        val senses = mutableListOf<PeekSense>()
        val seen = mutableSetOf<String>()

        for (file in dbFiles) {
            var db: SQLiteDatabase? = null
            try {
                db = SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READONLY)
                val wCur = db.rawQuery("SELECT id, ipa FROM words WHERE word_lower = ? LIMIT 1", arrayOf(wordLower))
                var wordId = -1L
                if (wCur.moveToFirst()) {
                    wordId = wCur.getLong(0)
                    if (ipa.isEmpty()) ipa = wCur.getString(1) ?: ""
                }
                wCur.close()
                if (wordId != -1L) {
                    val cols = mutableSetOf<String>()
                    val cInfo = db.rawQuery("PRAGMA table_info(definitions)", null)
                    while (cInfo.moveToNext()) cols.add(cInfo.getString(1))
                    cInfo.close()
                    val sql = if (cols.contains("simple_definition")) {
                        "SELECT part_of_speech, definition, simple_definition FROM definitions WHERE word_id = ?"
                    } else {
                        "SELECT part_of_speech, definition, NULL FROM definitions WHERE word_id = ?"
                    }
                    val dCur = db.rawQuery(sql, arrayOf(wordId.toString()))
                    while (dCur.moveToNext()) {
                        val pos = dCur.getString(0) ?: ""
                        val scholar = dCur.getString(1) ?: ""
                        val plain = dCur.getString(2)?.takeIf { it.isNotBlank() } ?: scholar
                        val norm = plain.lowercase().replace(Regex("[^a-z0-9 ]"), "").trim()
                        if (norm.isNotEmpty() && seen.add(norm)) {
                            senses.add(PeekSense(pos, plain, scholar))
                        }
                    }
                    dCur.close()
                }
            } catch (_: Exception) {
            } finally {
                db?.close()
            }
        }
        if (senses.isEmpty()) return null
        return PeekResult(wordLower, ipa, senses.take(4))
    }

    private fun dp(v: Int): Int = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), resources.displayMetrics).toInt()

    private fun renderFloatingCard(word: String, result: PeekResult?) {
        val backdrop = FrameLayout(this).apply {
            setBackgroundColor(Color.parseColor("#66000000"))
            setOnClickListener { finish() }
        }

        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(18), dp(16), dp(18), dp(16))
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#F20F172A"))
                cornerRadius = dp(20).toFloat()
                setStroke(dp(1), Color.parseColor("#4D2DD4BF"))
            }
            isClickable = true
        }

        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        val titleBox = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        titleBox.addView(TextView(this).apply {
            text = word
            setTextColor(Color.WHITE)
            textSize = 22f
            typeface = Typeface.DEFAULT_BOLD
        })
        if (!result?.ipa.isNullOrBlank()) {
            titleBox.addView(TextView(this).apply {
                text = result!!.ipa
                setTextColor(Color.parseColor("#2DD4BF"))
                textSize = 13f
            })
        }
        header.addView(titleBox)

        fun pill(label: String, bgHex: String, fgHex: String, onClick: () -> Unit): TextView {
            return TextView(this).apply {
                text = label
                setTextColor(Color.parseColor(fgHex))
                textSize = 12f
                typeface = Typeface.DEFAULT_BOLD
                setPadding(dp(10), dp(6), dp(10), dp(6))
                background = GradientDrawable().apply {
                    setColor(Color.parseColor(bgHex))
                    cornerRadius = dp(12).toFloat()
                }
                layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
                    marginStart = dp(6)
                }
                setOnClickListener { onClick() }
            }
        }

        header.addView(pill("🔊", "#1E293B", "#2DD4BF") {
            tts?.speak(word, TextToSpeech.QUEUE_FLUSH, null, "peek")
        })
        header.addView(pill("Copy", "#1E293B", "#E2E8F0") {
            val cm = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            cm.setPrimaryClip(ClipData.newPlainText("OpenLex", word))
        })
        header.addView(pill("✕", "#1E293B", "#94A3B8") { finish() })
        card.addView(header)

        val bodyContainer = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(0, dp(10), 0, dp(8))
        }

        fun populateSenses() {
            bodyContainer.removeAllViews()
            if (result == null) {
                bodyContainer.addView(TextView(this).apply {
                    text = "No offline definition found for \"$word\"."
                    setTextColor(Color.parseColor("#CBD5E1"))
                    textSize = 14f
                })
                return
            }
            for (s in result.senses) {
                if (s.pos.isNotBlank()) {
                    bodyContainer.addView(TextView(this).apply {
                        text = s.pos.uppercase()
                        setTextColor(Color.parseColor("#2DD4BF"))
                        textSize = 11f
                        typeface = Typeface.DEFAULT_BOLD
                        setPadding(0, dp(6), 0, dp(2))
                    })
                }
                bodyContainer.addView(TextView(this).apply {
                    text = if (isPlainMode) s.plain else s.scholar
                    setTextColor(Color.parseColor("#F1F5F9"))
                    textSize = 15f
                })
            }
        }
        populateSenses()

        val scroll = ScrollView(this).apply {
            layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            addView(bodyContainer)
        }
        card.addView(scroll)

        val footer = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(8), 0, 0)
        }
        val modeBtn = pill("Plain English", "#134E4A", "#2DD4BF") {}
        modeBtn.setOnClickListener {
            isPlainMode = !isPlainMode
            modeBtn.text = if (isPlainMode) "Plain English" else "Scholar"
            populateSenses()
        }
        footer.addView(modeBtn)
        footer.addView(pill("Open in OpenLex →", "#2DD4BF", "#0F172A") {
            startActivity(Intent(this, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                putExtra("open_word", word)
            })
            finish()
        })
        card.addView(footer)

        val lp = FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            gravity = Gravity.CENTER
            marginStart = dp(20)
            marginEnd = dp(20)
        }
        backdrop.addView(card, lp)
        setContentView(backdrop)
    }

    override fun onDestroy() {
        tts?.stop()
        tts?.shutdown()
        super.onDestroy()
    }
}
