package com.example.openlex

object SmartLookupFilter {
    fun extractGenuineLookupWord(raw: String): String? {
        val trimmed = raw.trim().trim('"', '\'', '.', ',', ';', ':', '!', '?', '(', ')', '[', ']', '“', '”', '‘', '’')
        if (trimmed.length < 3 || trimmed.length > 48) return null

        val lower = trimmed.lowercase()
        if (lower.contains("http://") || lower.contains("https://") || lower.contains("www.") ||
            lower.contains("@") || lower.contains("/") || lower.contains("\\")) {
            return null
        }
        if (trimmed.any { it.isDigit() }) return null

        val words = trimmed.split(Regex("\\s+")).filter { it.isNotEmpty() }
        if (words.isEmpty() || words.size > 3) return null

        val validToken = Regex("^[a-zA-Z]+([-'][a-zA-Z]+)*$")
        if (!words.all { validToken.matches(it) }) return null

        return words.joinToString(" ").lowercase()
    }
}
