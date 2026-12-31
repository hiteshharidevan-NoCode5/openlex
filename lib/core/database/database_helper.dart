import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io' show Directory, File, gzip;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';
import '../../models/word_entry.dart';

class DatabaseHelper {
  static final DatabaseHelper instance = DatabaseHelper._init();

  static Database? _simpleDb;
  static Database? _advancedDb;
  static Database? _thesaurusDb;
  static DatabaseFactory? _dbFactory;

  static const String _scholarDbUrl =
      'https://github.com/hiteshharidevan-NoCode5/openlex/releases/download/v1.0.1/lexicon_700k.db.gz';
  static const String _thesaurusDbUrl =
      'https://github.com/hiteshharidevan-NoCode5/openlex/releases/download/packs-v1/thesaurus.db.gz';

  DatabaseHelper._init();

  DatabaseFactory get factory {
    if (kIsWeb) {
      _dbFactory ??= databaseFactoryFfiWeb;
      return _dbFactory!;
    }
    return databaseFactory;
  }

  Future<String> _getDbFilePath(String fileName) async {
    if (kIsWeb) {
      return fileName;
    }
    final dbDir = await getDatabasesPath();
    final path = join(dbDir, fileName);
    await Directory(dirname(path)).create(recursive: true);
    return path;
  }

  Future<bool> isThesaurusDownloaded() async {
    if (kIsWeb) return false;
    final path = await _getDbFilePath('thesaurus.db');
    final file = File(path);
    return await file.exists() && (await file.length()) > 100 * 1024;
  }

  Stream<double> downloadThesaurusDatabase() async* {
    if (kIsWeb) {
      throw UnsupportedError('Thesaurus pack is only supported on native Android.');
    }
    final client = http.Client();
    try {
      final request = http.Request('GET', Uri.parse(_thesaurusDbUrl));
      final response = await client.send(request);
      if (response.statusCode != 200) {
        throw Exception('Failed to download thesaurus: HTTP ${response.statusCode}');
      }
      final contentLength = response.contentLength ?? (3 * 1024 * 1024);
      int bytesReceived = 0;

      final path = await _getDbFilePath('thesaurus.db');
      final tempFile = File('$path.tmp');
      final sink = tempFile.openWrite();

      final progressStream = response.stream.map((chunk) {
        bytesReceived += chunk.length;
        return chunk;
      });

      final decompressionFuture = progressStream
          .transform(gzip.decoder)
          .pipe(sink);

      while (bytesReceived < contentLength) {
        await Future.delayed(const Duration(milliseconds: 200));
        if (contentLength > 0) {
          yield (bytesReceived / contentLength).clamp(0.0, 0.95);
        }
        if (bytesReceived >= contentLength) break;
      }

      await decompressionFuture;
      yield 0.98;
      if (await File(path).exists()) {
        await File(path).delete();
      }
      await tempFile.rename(path);
      _thesaurusDb = null;
      yield 1.0;
    } finally {
      client.close();
    }
  }

  Future<void> deleteThesaurusDatabase() async {
    if (_thesaurusDb != null && _thesaurusDb!.isOpen) {
      await _thesaurusDb!.close();
      _thesaurusDb = null;
    }
    final path = await _getDbFilePath('thesaurus.db');
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    }
  }

  Future<Map<String, List<String>>> getThesaurusForWord(String word) async {
    if (kIsWeb || !await isThesaurusDownloaded()) {
      return {'synonyms': [], 'antonyms': []};
    }
    try {
      if (_thesaurusDb == null || !_thesaurusDb!.isOpen) {
        final path = await _getDbFilePath('thesaurus.db');
        _thesaurusDb = await factory.openDatabase(path, options: OpenDatabaseOptions(readOnly: true));
      }
      final rows = await _thesaurusDb!.query(
        'thesaurus',
        where: 'word_lower = ?',
        whereArgs: [word.trim().toLowerCase()],
        limit: 1,
      );
      if (rows.isEmpty) return {'synonyms': [], 'antonyms': []};
      final synStr = (rows.first['synonyms'] as String?) ?? '';
      final antStr = (rows.first['antonyms'] as String?) ?? '';
      return {
        'synonyms': synStr.isEmpty ? <String>[] : synStr.split(', ').where((e) => e.isNotEmpty).toList(),
        'antonyms': antStr.isEmpty ? <String>[] : antStr.split(', ').where((e) => e.isNotEmpty).toList(),
      };
    } catch (e) {
      debugPrint('[OpenLex DB] Thesaurus lookup error: $e');
      return {'synonyms': [], 'antonyms': []};
    }
  }

  Future<bool> isAdvancedDownloaded() async {
    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool('scholar_db_downloaded') ?? false;
    }
    final path = await _getDbFilePath('scholar_dict.db');
    final file = File(path);
    return await file.exists() && (await file.length()) > 1024 * 1024;
  }

  Stream<double> downloadAdvancedDatabase() async* {
    if (kIsWeb) {
      throw UnsupportedError('Scholar 700k database is only supported on native Android.');
    }
    final client = http.Client();
    try {
      final request = http.Request('GET', Uri.parse(_scholarDbUrl));
      final response = await client.send(request);

      if (response.statusCode != 200) {
        throw Exception('Failed to download database: HTTP ${response.statusCode}');
      }

      final contentLength = response.contentLength ?? (70 * 1024 * 1024);
      int bytesReceived = 0;

      final path = await _getDbFilePath('scholar_dict.db');
      final tempFile = File('$path.tmp');
      final sink = tempFile.openWrite();

      // Measure compressed download progress while piping directly through gzip.decoder to disk
      final progressStream = response.stream.map((chunk) {
        bytesReceived += chunk.length;
        return chunk;
      });

      final decompressionFuture = progressStream
          .transform(gzip.decoder)
          .pipe(sink);

      while (bytesReceived < contentLength) {
        await Future.delayed(const Duration(milliseconds: 250));
        if (contentLength > 0) {
          yield (bytesReceived / contentLength).clamp(0.0, 0.95);
        }
        if (bytesReceived >= contentLength) break;
      }

      await decompressionFuture;
      yield 0.98;

      if (await File(path).exists()) {
        await File(path).delete();
      }
      await tempFile.rename(path);

      final prefs = await SharedPreferences.getInstance();
      final remoteVer = await fetchRemoteScholarVersion() ?? 1;
      await prefs.setInt(_scholarVersionKey, remoteVer);
      _advancedDb = null;

      yield 1.0;
      debugPrint('[OpenLex DB] Scholar database streamed to disk successfully.');
    } finally {
      client.close();
    }
  }

  static const String _scholarVersionKey = 'scholar_db_version';

  Future<int> getLocalScholarVersion() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_scholarVersionKey) ?? 0;
  }

  Future<int?> fetchRemoteScholarVersion() async {
    try {
      final uri = kIsWeb
          ? Uri.base.resolve('assets/db/version.json')
          : Uri.parse('https://raw.githubusercontent.com/hiteshharidevan-NoCode5/openlex/main/assets/db/version.json');
      final response = await http.get(uri).timeout(const Duration(seconds: 5));
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        return data['version'] as int?;
      }
    } catch (e) {
      debugPrint('[OpenLex DB] Unable to check remote version: $e');
    }
    return null;
  }

  Future<bool> checkScholarUpdateAvailable() async {
    if (!await isAdvancedDownloaded()) return false;
    final remoteVersion = await fetchRemoteScholarVersion();
    if (remoteVersion == null) return false;
    final localVersion = await getLocalScholarVersion();
    return remoteVersion > localVersion;
  }

  Future<void> deleteAdvancedDatabase() async {
    if (_advancedDb != null && _advancedDb!.isOpen) {
      await _advancedDb!.close();
      _advancedDb = null;
    }
    final path = await _getDbFilePath('scholar_dict.db');
    if (kIsWeb) {
      await factory.deleteDatabase(path);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('scholar_db_downloaded', false);
      await prefs.remove(_scholarVersionKey);
    } else {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    }
  }

  Future<Database> _getDatabase({required bool isAdvanced}) async {
    if (isAdvanced) {
      if (_advancedDb != null && _advancedDb!.isOpen) return _advancedDb!;
      final path = await _getDbFilePath('scholar_dict.db');
      if (!await isAdvancedDownloaded()) {
        throw StateError('Scholar database not downloaded.');
      }
      _advancedDb = await factory.openDatabase(path);
      return _advancedDb!;
    } else {
      if (_simpleDb != null && _simpleDb!.isOpen) return _simpleDb!;
      _simpleDb = await _initSimpleDB();
      return _simpleDb!;
    }
  }

  static const int _bundledCoreDbVersion = 2;
  static const String _coreDbVersionKey = 'core_db_asset_version';

  Future<Database> _initSimpleDB() async {
    final path = await _getDbFilePath('core_advanced_v1.db');
    final prefs = await SharedPreferences.getInstance();
    final installedVersion = prefs.getInt(_coreDbVersionKey) ?? 1;

    final exists = await factory.databaseExists(path);
    if (!exists || installedVersion < _bundledCoreDbVersion) {
      debugPrint('[OpenLex DB] Refreshing assets/db/advanced_dict.db (v$_bundledCoreDbVersion)...');
      ByteData data = await rootBundle.load('assets/db/advanced_dict.db');
      Uint8List bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);

      if (kIsWeb) {
        await factory.writeDatabaseBytes(path, bytes);
      } else {
        await File(path).writeAsBytes(bytes, flush: true);
      }
      await prefs.setInt(_coreDbVersionKey, _bundledCoreDbVersion);
      debugPrint('[OpenLex DB] Core database updated to v$_bundledCoreDbVersion.');
    }

    return await factory.openDatabase(path);
  }  Future<List<Map<String, dynamic>>> _queryWordsFromDb(
    Database db,
    String cleanQuery,
    String strippedQuery,
    int limit,
    bool isAdv,
  ) async {
    final rawResults = await db.rawQuery('''
      SELECT id, word, ipa 
      FROM words 
      WHERE word_lower LIKE ? 
      ORDER BY word_lower ASC 
      LIMIT ?
    ''', ['$cleanQuery%', limit]);

    List<Map<String, dynamic>> results = rawResults.map((r) => {
      ...r,
      'isAdvanced': isAdv,
    }).toList();

    if (results.length < limit && strippedQuery.isNotEmpty && strippedQuery != cleanQuery) {
      final secondary = await db.rawQuery('''
        SELECT id, word, ipa 
        FROM words 
        WHERE word_lower LIKE ? 
        ORDER BY word_lower ASC 
        LIMIT ?
      ''', ['$strippedQuery%', limit - results.length]);

      final seenIds = results.map((r) => r["id"]).toSet();
      for (final row in secondary) {
        if (!seenIds.contains(row["id"])) {
          results.add({
            ...row,
            'isAdvanced': isAdv,
          });
        }
      }
    }
    return results;
  }

  String _phoneticKey(String s) {
    var k = s.toLowerCase().replaceAll(RegExp(r"[^a-z]"), "");
    k = k.replaceAll(RegExp(r"(sh|ti|ci|ch)"), "x");
    k = k.replaceAll(RegExp(r"(ph)"), "f");
    k = k.replaceAll(RegExp(r"(ck|c|q)"), "k");
    k = k.replaceAll(RegExp(r"[aeiouy]+"), "a");
    k = k.replaceAllMapped(RegExp(r"(.)\1+"), (m) => m.group(1)!);
    return k;
  }

  int _levenshtein(String a, String b) {
    if (a == b) return 0;
    if (a.isEmpty) return b.length;
    if (b.isEmpty) return a.length;
    var prev = List<int>.generate(b.length + 1, (i) => i);
    for (var i = 0; i < a.length; i++) {
      final curr = List<int>.filled(b.length + 1, 0);
      curr[0] = i + 1;
      for (var j = 0; j < b.length; j++) {
        final cost = a[i] == b[j] ? 0 : 1;
        final del = prev[j + 1] + 1;
        final ins = curr[j] + 1;
        final sub = prev[j] + cost;
        curr[j + 1] = del < ins ? (del < sub ? del : sub) : (ins < sub ? ins : sub);
      }
      prev = curr;
    }
    return prev[b.length];
  }

  Future<List<Map<String, dynamic>>> suggestSimilarWords(
    String query, {
    int limit = 8,
  }) async {
    final clean = query.trim().toLowerCase();
    if (clean.length < 3) return [];
    final prefix = clean.substring(0, clean.length >= 4 ? 2 : 1);
    final minLen = clean.length > 3 ? clean.length - 3 : 1;
    final maxLen = clean.length + 4;
    final qKey = _phoneticKey(clean);
    final candidates = <Map<String, dynamic>>[];
    final seen = <String>{};

    Future<void> pullFrom(bool isAdv) async {
      final db = await _getDatabase(isAdvanced: isAdv);
      final rows = await db.rawQuery(
        "SELECT id, word, ipa FROM words WHERE word_lower LIKE ? AND LENGTH(word_lower) BETWEEN ? AND ? LIMIT 300",
        ["$prefix%", minLen, maxLen],
      );
      for (final r in rows) {
        final w = (r["word"] as String).toLowerCase();
        if (seen.contains(w)) continue;
        seen.add(w);
        final dist = _levenshtein(clean, w);
        final pDist = _levenshtein(qKey, _phoneticKey(w));
        final score = dist + (pDist * 0.7);
        if (dist <= 4 || pDist <= 2) {
          candidates.add({
            "id": r["id"],
            "word": r["word"],
            "ipa": r["ipa"],
            "isAdvanced": isAdv,
            "_score": score,
          });
        }
      }
    }

    try {
      await pullFrom(false);
      if (await isAdvancedDownloaded()) {
        await pullFrom(true);
      }
    } catch (_) {}

    candidates.sort((a, b) => (a["_score"] as double).compareTo(b["_score"] as double));
    return candidates.take(limit).toList();
  }

  Future<List<Map<String, dynamic>>> searchPrefix(
    String query, {
    int limit = 15,
    bool? isAdvanced,
  }) async {
    final cleanQuery = query.trim().toLowerCase();
    if (cleanQuery.isEmpty) return [];
    final strippedQuery = cleanQuery.replaceAll(RegExp(r"['\.\-_ ]"), "");

    try {
      if (isAdvanced != null) {
        final db = await _getDatabase(isAdvanced: isAdvanced);
        return await _queryWordsFromDb(db, cleanQuery, strippedQuery, limit, isAdvanced);
      }

      final coreDb = await _getDatabase(isAdvanced: false);
      final coreResults = await _queryWordsFromDb(coreDb, cleanQuery, strippedQuery, limit, false);

      final hasScholar = await isAdvancedDownloaded();
      if (!hasScholar || coreResults.length >= limit) {
        return coreResults;
      }

      final scholarDb = await _getDatabase(isAdvanced: true);
      final scholarResults = await _queryWordsFromDb(
        scholarDb,
        cleanQuery,
        strippedQuery,
        limit,
        true,
      );

      final seenWords = coreResults.map((r) => (r["word"] as String).toLowerCase()).toSet();
      final combined = List<Map<String, dynamic>>.from(coreResults);

      for (final row in scholarResults) {
        final w = (row["word"] as String).toLowerCase();
        if (!seenWords.contains(w)) {
          seenWords.add(w);
          combined.add(row);
          if (combined.length >= limit) break;
        }
      }
      return combined;
    } catch (e, stack) {
      debugPrint('[OpenLex ERROR] Failed search: $e');
      debugPrint(stack.toString());
      return [];
    }
  }

  static String _fixArticle(String t) => t.replaceAllMapped(RegExp(r"\b([Aa])\s+([aeiouAEIOU][a-zA-Z]*)"), (m) => RegExp(r"^(uni|use|eu|one$)", caseSensitive: false).hasMatch(m[2]!) ? "${m[1]} ${m[2]}" : "${m[1] == 'A' ? 'An' : 'an'} ${m[2]}");

  Future<WordEntry?> getWordDetails(int wordId, {bool isAdvanced = false}) async {
    final db = await _getDatabase(isAdvanced: isAdvanced);
    final wordRows = await db.query(
      'words',
      where: 'id = ?',
      whereArgs: [wordId],
      limit: 1,
    );

    if (wordRows.isEmpty) return null;

    final defRows = await db.query(
      'definitions',
      where: 'word_id = ?',
      whereArgs: [wordId],
    );

    final seenNorm = <String>{};
    final rawSenses = <SenseItem>[];
    for (final row in defRows) {
      final hasSimple = row.containsKey("simple_definition");
      final defText = _fixArticle(row['definition'] as String);
      final simpText = (hasSimple && row['simple_definition'] != null) ? _fixArticle(row['simple_definition'] as String) : null;
      final norm = (simpText ?? defText).toLowerCase().replaceAll(RegExp(r"[^a-z0-9 ]"), "").trim();
      if (norm.isEmpty || seenNorm.contains(norm)) continue;
      seenNorm.add(norm);
      rawSenses.add(SenseItem(
        partOfSpeech: row['part_of_speech'] as String,
        definition: defText,
        simpleDefinition: simpText,
        example: row['example'] as String?,
      ));
    }
    final triviaRe = RegExp(r"\b(thoroughbred|racehorse|triple crown|battle of|operation |river in|town in|city in|genus of)\b", caseSensitive: false);
    final nonTrivia = rawSenses.where((item) => !triviaRe.hasMatch(item.definition) && !triviaRe.hasMatch(item.simpleDefinition ?? "")).toList();
    final List<SenseItem> senses = nonTrivia.isNotEmpty ? nonTrivia : rawSenses;

    final wordText = wordRows.first['word'] as String;
    final thesaurus = await getThesaurusForWord(wordText);

    return WordEntry(
      id: wordRows.first['id'] as int,
      word: wordText,
      ipa: wordRows.first['ipa'] as String?,
      senses: senses,
      synonyms: thesaurus['synonyms'] ?? const [],
      antonyms: thesaurus['antonyms'] ?? const [],
    );
  }

  Future<WordEntry?> getWordOfTheDay({int offset = 0}) async {
    try {
      final db = await _getDatabase(isAdvanced: false);
      final r = await db.rawQuery("SELECT COUNT(*) AS c FROM words WHERE LENGTH(word)>=5 AND word GLOB '[A-Za-z]*'");
      final t = (r.first['c'] as int?) ?? 0;
      if (t == 0) return null;
      final n = DateTime.now();
      final s = n.year * 10000 + n.month * 100 + n.day;
      final o = ((s * 2654435761) + offset).abs() % t;
      final rows = await db.rawQuery("SELECT id FROM words WHERE LENGTH(word)>=5 AND word GLOB '[A-Za-z]*' LIMIT 1 OFFSET ?", [o]);
      return rows.isEmpty ? null : await getWordDetails(rows.first['id'] as int, isAdvanced: false);
    } catch (_) { return null; }
  }
}
