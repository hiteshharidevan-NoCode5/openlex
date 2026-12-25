package com.example.openlex

import android.content.ClipboardManager
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import java.io.File

class DefineOnCopyHelper(
private val context: Context,
private val onDefinitionFound: (word: String) -> Unit
) {
private val allowedPackages = setOf(
    "com.google.android.gm", // Gmail
    "com.substack.app", // Substack
    "com.google.android.apps.bard", // Gemini
    "com.android.chrome" // Chrome
)

private val clipboard =
    context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager

private var lastHandledWord: String? = null
private var lastHandledAt: Long = 0L
private var currentPackage: String? = null

fun setCurrentPackage(pkg: String?) {
    currentPackage = pkg
}

private val listener = ClipboardManager.OnPrimaryClipChangedListener {
    val clip = clipboard.primaryClip ?: return@OnPrimaryClipChangedListener
    val raw = clip.getItemAt(0)?.coerceToText(context)?.toString()?.trim() ?: return@OnPrimaryClipChangedListener
    val word = normalizeCandidate(raw) ?: return@OnPrimaryClipChangedListener

    val now = System.currentTimeMillis()
    if (word == lastHandledWord && now - lastHandledAt < 1500L) return@OnPrimaryClipChangedListener

    if (hasDefinitionInDb(word)) {
        lastHandledWord = word
        lastHandledAt = now
        onDefinitionFound(word)
    }
}

fun start() {
    clipboard.addPrimaryClipChangedListener(listener)
}

fun stop() {
    clipboard.removePrimaryClipChangedListener(listener)
}

fun isAllowedPackage(pkg: String?): Boolean = pkg != null && pkg in allowedPackages

private fun normalizeCandidate(raw: String): String? {
    val cleaned = raw.replace(Regex("[^\\p{L}\\p{N}\\s'-]"), " ")
        .trim()
        .replace(Regex("\\s+"), " ")
    if (cleaned.isEmpty()) return null
    val words = cleaned.split(" ")
    if (words.size > 3) return null
    return cleaned.lowercase()
}

private fun hasDefinitionInDb(word: String): Boolean {
    val dbFile = findDictionaryDb() ?: return false
    var db: SQLiteDatabase? = null
    return try {
        db = SQLiteDatabase.openDatabase(
            dbFile.absolutePath,
            null,
            SQLiteDatabase.OPEN_READONLY or SQLiteDatabase.NO_LOCALIZED_COLLATORS
        )
        // Adjust table/column names if your OpenLex SQLite schema differs
        val cursor = db.rawQuery(
            "SELECT 1 FROM words WHERE lower(word) = ? LIMIT 1",
            arrayOf(word)
        )
cursor.use { it.moveToFirst() }
    } catch (_: Exception) {
        false
    } finally {
        db?.close()
    }
}

private fun findDictionaryDb(): File? {
    val candidates = listOf(
        File(context.filesDir, "core_advanced_v1.db"),
        File(context.getDatabasePath("core_advanced_v1.db").absolutePath),
        File(context.filesDir, "app_flutter/core_advanced_v1.db"),
        File(context.filesDir, "scholar_dict.db"),
        File(context.getDatabasePath("scholar_dict.db").absolutePath),
        File(context.filesDir, "app_flutter/scholar_dict.db")
    )
    return candidates.firstOrNull { it.exists() && it.length() > 0L }
}
}
