import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../utils/app_logger.dart';
import '../completion_models.dart';
import 'chinese_fuzzy_match.dart';
import 'english_words.dart';
import 'lexical_index_builder.dart';
import 'search_lexicon.dart';

/// Where the index inputs live right now. The fingerprint changes when any of
/// them does (bundled data, catalog version, installed ffdkj dictionary).
class LexicalIndexSources {
  const LexicalIndexSources({
    required this.indexPath,
    required this.catalogPath,
    required this.catalogVersion,
    required this.ameLexiconGz,
    required this.pinyinGz,
    required this.crossLingualGz,
    this.pocketLexiconGz,
    this.zhDictionaryPath,
    this.zhDictionaryVersion,
  });

  final String indexPath;
  final String catalogPath;
  final String catalogVersion;
  final Uint8List ameLexiconGz;
  final Uint8List pinyinGz;
  final Uint8List crossLingualGz;
  final Uint8List? pocketLexiconGz;
  final String? zhDictionaryPath;
  final String? zhDictionaryVersion;

  static final Expando<String> _assetDigestCache = Expando<String>(
    'lexicalAssetDigest',
  );

  static String _cachedDigest(Uint8List bytes) =>
      _assetDigestCache[bytes] ??= shortDigest(bytes);

  String get fingerprint => [
    'v${LexicalIndexSchema.version}',
    catalogVersion,
    _cachedDigest(ameLexiconGz),
    _cachedDigest(pinyinGz),
    _cachedDigest(crossLingualGz),
    if (pocketLexiconGz case final pocket?) 'pocket:${_cachedDigest(pocket)}',
    zhDictionaryPath == null ? 'nozh' : 'zh:${zhDictionaryVersion ?? '?'}',
  ].join('|');
}

/// A Chinese label row matched through pinyin or characters.
class LexicalLabelMatch {
  const LexicalLabelMatch({
    required this.tag,
    required this.label,
    required this.postCount,
    required this.category,
    required this.pinyin,
  });

  final String tag;
  final String label;
  final int postCount;
  final int category;

  /// Space-separated syllables of the matched reading (empty for character
  /// matches).
  final String pinyin;
}

class SpellSuggestion {
  const SpellSuggestion(this.word, this.distance, this.weight);

  final String word;
  final int distance;
  final int weight;
}

typedef LexicalConceptMatch = ({String tag, String tokens, int postCount});

/// The device-local index for pinyin, character and spelling lookups. It is a
/// cache: built in the background from bundled and installed data, rebuilt
/// when its inputs change, never synced.
class LexicalSearchIndex {
  LexicalSearchIndex({
    required Future<LexicalIndexSources?> Function() resolveSources,
    DatabaseFactory? databaseFactory,
    Future<Map<String, int>> Function(LexicalIndexBuildInput input)? build,
  }) : _resolveSources = resolveSources,
       _factory = databaseFactory ?? databaseFactoryFfi,
       _build = build ?? _buildInIsolate;

  final Future<LexicalIndexSources?> Function() _resolveSources;
  final DatabaseFactory _factory;
  final Future<Map<String, int>> Function(LexicalIndexBuildInput input) _build;

  Database? _database;
  String? _openFingerprint;
  Future<void>? _building;
  DateTime? _lastCheck;
  String? _failedFingerprint;
  DateTime? _retryAfter;

  /// A failed build is not retried for the same inputs before this; a build
  /// reads the whole catalog, so retrying on every keystroke would drain a
  /// phone.
  static const Duration retryDelay = Duration(minutes: 10);

  static Future<Map<String, int>> _buildInIsolate(
    LexicalIndexBuildInput input,
  ) => Isolate.run(() => buildLexicalIndex(input));

  /// The open index, or null while it is missing or being (re)built; a build
  /// starts in the background and later calls get the result.
  Future<Database?> database() async {
    final current = _database;
    final now = DateTime.now();
    // Inputs rarely change; re-check them infrequently once open.
    if (current != null &&
        _lastCheck != null &&
        now.difference(_lastCheck!) < const Duration(seconds: 30)) {
      return current;
    }
    _lastCheck = now;
    final sources = await _resolveSources();
    if (sources == null) return null;
    final fingerprint = sources.fingerprint;
    if (current != null && _openFingerprint == fingerprint) return current;
    if (_building != null) return current;
    if (fingerprint == _failedFingerprint && now.isBefore(_retryAfter!)) {
      return current;
    }

    final existing = await _openIfCurrent(sources.indexPath, fingerprint);
    if (existing != null) return existing;
    if (_building != null) return _database;
    _building = _rebuild(sources, fingerprint).whenComplete(() {
      _building = null;
      _lastCheck = null;
    });
    return current;
  }

  /// Waits for any running build; for tests and the evaluation tool.
  Future<Database?> ready() async {
    await database();
    await _building;
    return database();
  }

  Future<Database?> _openIfCurrent(String path, String fingerprint) async {
    try {
      if (!await _factory.databaseExists(path)) return null;
      final db = await _factory.openDatabase(
        path,
        options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
      );
      final rows = await db.rawQuery(
        "SELECT value FROM metadata WHERE key = 'fingerprint'",
      );
      if (rows.isEmpty || rows.first['value'] != fingerprint) {
        await db.close();
        return null;
      }
      await _database?.close();
      _database = db;
      _openFingerprint = fingerprint;
      return db;
    } catch (error) {
      AppLogger.w('Lexical index unreadable: $error', 'LexicalSearchIndex');
      return null;
    }
  }

  Future<void> _rebuild(LexicalIndexSources sources, String fingerprint) async {
    final stopwatch = Stopwatch()..start();
    try {
      final previous = _database;
      _database = null;
      _openFingerprint = null;
      await previous?.close();
      final stats = await _build(
        LexicalIndexBuildInput(
          outputPath: sources.indexPath,
          fingerprint: fingerprint,
          catalogPath: sources.catalogPath,
          zhDictionaryPath: sources.zhDictionaryPath,
          ameLexiconGz: sources.ameLexiconGz,
          pocketLexiconGz: sources.pocketLexiconGz,
          pinyinGz: sources.pinyinGz,
          crossLingualGz: sources.crossLingualGz,
        ),
      );
      AppLogger.i(
        'Lexical index built in ${stopwatch.elapsedMilliseconds} ms: $stats',
        'LexicalSearchIndex',
      );
      _failedFingerprint = null;
      await _openIfCurrent(sources.indexPath, fingerprint);
    } catch (error, stack) {
      _failedFingerprint = fingerprint;
      _retryAfter = DateTime.now().add(retryDelay);
      AppLogger.e(
        'Lexical index build failed',
        error,
        stack,
        'LexicalSearchIndex',
      );
    }
  }

  /// Labels whose pinyin matches an FTS5 expression over `py` or `pyf`.
  Future<List<LexicalLabelMatch>> pinyinMatches(
    String expression, {
    int limit = 200,
    Set<TagCategory>? scope,
  }) async {
    final db = await database();
    if (db == null || expression.isEmpty || scope?.isEmpty == true) {
      return const [];
    }
    final categories = _categoryClause(scope);
    final rows = await db.rawQuery(
      '''
      SELECT e.tag, e.label, e.post_count, e.category, f.py
      FROM label_py f JOIN entries e ON e.id = f.entry
      WHERE label_py MATCH ? $categories
      ORDER BY e.syllables, e.post_count DESC, e.id
      LIMIT ?
      ''',
      [expression, ...?scope?.map((category) => category.value), limit],
    );
    return rows.map(_labelMatch).toList(growable: false);
  }

  /// Character and adjacent-pair postings, narrowed before the candidate cap.
  Future<List<LexicalLabelMatch>> characterMatches(
    String query, {
    int limit = 300,
    Set<TagCategory>? scope,
  }) async {
    final db = await database();
    if (db == null || query.length < 2 || scope?.isEmpty == true) {
      return const [];
    }
    final chars = query.split('').toSet().map((term) => '"$term"').join(' OR ');
    final grams = chineseBigrams(
      query,
    ).toSet().map((term) => '"$term"').join(' OR ');
    final length = query.length;
    final radius = chineseEditBudget(length) + (length >= 4 ? 1 : 0);
    final categories = _categoryClause(scope);
    final rows = await db.rawQuery(
      '''
      SELECT e.tag, e.label, e.post_count, e.category, '' AS py
      FROM label_chars f JOIN entries e ON e.id = f.entry
      WHERE label_chars MATCH ? AND e.key_length BETWEEN ? AND ? $categories
      ORDER BY bm25(label_chars, 1.0, 2.5), abs(e.key_length - ?), e.id
      LIMIT ?
      ''',
      [
        'chars : ($chars) OR grams : ($grams)',
        length - radius,
        length + radius,
        ...?scope?.map((category) => category.value),
        length,
        limit,
      ],
    );
    return rows.map(_labelMatch).toList(growable: false);
  }

  static String _categoryClause(Set<TagCategory>? scope) => scope == null
      ? ''
      : "AND e.category IN (${List.filled(scope.length, '?').join(',')})";

  Future<List<LexicalConceptMatch>> conceptMatches(
    List<List<String>> groups, {
    int limit = 140,
  }) async {
    final db = await database();
    if (db == null || groups.isEmpty) return const [];
    final expression = groups
        .map((group) {
          return '(${group.map((term) => '"$term"').join(' OR ')})';
        })
        .join(' AND ');
    final rows = await db.rawQuery(
      '''
      SELECT tag, tokens, post_count
      FROM tag_concepts
      WHERE tag_concepts MATCH ?
      ORDER BY rank, length(tokens), rowid
      LIMIT ?
      ''',
      [expression, limit],
    );
    return [
      for (final row in rows)
        (
          tag: row['tag'] as String,
          tokens: row['tokens'] as String,
          postCount: row['post_count'] as int,
        ),
    ];
  }

  /// Post-count weight of English tag tokens; missing tokens are
  /// not in any tag name.
  Future<Map<String, int>> vocabularyWeights(Iterable<String> tokens) async {
    final db = await database();
    final unique = tokens.toSet().toList(growable: false);
    if (db == null || unique.isEmpty) return const {};
    final rows = await db.rawQuery(
      'SELECT token, weight FROM en_vocab '
      'WHERE token IN (${List.filled(unique.length, '?').join(',')})',
      unique,
    );
    return {
      for (final row in rows) row['token'] as String: row['weight'] as int,
    };
  }

  /// Tag-name words close to [token], nearest and most used first.
  Future<List<SpellSuggestion>> spellingSuggestions(
    String token, {
    int limit = 3,
  }) async {
    final word = token.toLowerCase();
    if (word.length < 3 || word.length > 24) return const [];
    final db = await database();
    if (db == null) return const [];
    final maxDistance = EnglishWords.allowedDistance(word.length);
    final probes = EnglishWords.deleteNeighbourhood(
      word,
      depth: maxDistance,
    ).toList(growable: false);
    final rows = <Map<String, Object?>>[];
    for (var offset = 0; offset < probes.length; offset += 400) {
      final chunk = probes.skip(offset).take(400).toList(growable: false);
      final parameters = List.filled(chunk.length, '?').join(',');
      rows.addAll(
        await db.rawQuery(
          'SELECT v.token, v.weight FROM en_deletes d '
          'JOIN en_vocab v ON v.id = d.word_id '
          'WHERE d.signature IN ($parameters) '
          'UNION SELECT token, weight FROM en_vocab WHERE token IN ($parameters)',
          [...chunk.map(EnglishWords.deletionKey), ...chunk],
        ),
      );
    }
    final suggestions = <String, SpellSuggestion>{};
    for (final row in rows) {
      final candidate = row['token'] as String;
      if (candidate == word ||
          suggestions.containsKey(candidate) ||
          (candidate.length - word.length).abs() > maxDistance) {
        continue;
      }
      final distance = EnglishWords.distance(word, candidate);
      if (distance > maxDistance) continue;
      suggestions[candidate] = SpellSuggestion(
        candidate,
        distance,
        row['weight'] as int,
      );
    }
    final ordered = suggestions.values.toList()
      ..sort((a, b) {
        final byDistance = a.distance.compareTo(b.distance);
        if (byDistance != 0) return byDistance;
        final byWeight = b.weight.compareTo(a.weight);
        return byWeight != 0 ? byWeight : a.word.compareTo(b.word);
      });
    return ordered.take(limit).toList(growable: false);
  }

  Future<void> dispose() async {
    await _building;
    await _database?.close();
    _database = null;
  }

  static LexicalLabelMatch _labelMatch(Map<String, Object?> row) =>
      LexicalLabelMatch(
        tag: row['tag'] as String,
        label: row['label'] as String,
        postCount: (row['post_count'] as int?) ?? 0,
        category: (row['category'] as int?) ?? 0,
        pinyin: (row['py'] as String?) ?? '',
      );
}
