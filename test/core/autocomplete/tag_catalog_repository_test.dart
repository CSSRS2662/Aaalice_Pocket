import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/core/autocomplete/completion_models.dart';
import 'package:nai_launcher/core/autocomplete/prompt_token_parser.dart';
import 'package:nai_launcher/core/autocomplete/tag_catalog_repository.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqlite3/sqlite3.dart' as native;

void main() {
  late Directory temp;
  late Database database;
  late TagCatalogRepository repository;

  setUp(() async {
    sqfliteFfiInit();
    temp = await Directory.systemTemp.createTemp(
      'tag_catalog_repository_test_',
    );
    final path = p.join(temp.path, 'catalog.db');
    final db = native.sqlite3.open(path);
    db.execute('''
      CREATE TABLE metadata(key TEXT PRIMARY KEY, value TEXT);
      CREATE TABLE tags(id INTEGER PRIMARY KEY, name TEXT COLLATE NOCASE UNIQUE, category INTEGER, post_count INTEGER);
      CREATE TABLE aliases(id INTEGER PRIMARY KEY, tag_id INTEGER, alias TEXT COLLATE NOCASE);
      CREATE INDEX idx_aliases_alias ON aliases(alias COLLATE NOCASE);
      CREATE VIRTUAL TABLE tag_search USING fts5(term, search_key, tag_id UNINDEXED, kind UNINDEXED);
      CREATE TABLE zh_translations(tag TEXT PRIMARY KEY, zh_cn TEXT, mode INTEGER);
      INSERT INTO tags VALUES (1, 'blue_eyes', 0, 1000);
      INSERT INTO tags VALUES (2, 'blue_hair', 0, 2000);
      INSERT INTO tags VALUES (3, 'artist_blue', 1, 500);
      INSERT INTO tags VALUES (4, 'anthro', 7, 3000);
      INSERT INTO tags VALUES (5, 'species_wolf', 12, 2500);
      INSERT INTO tags VALUES (6, 'story_contributor', 9, 100);
      INSERT INTO tags VALUES (7, 'world_lore', 15, 80);
      INSERT INTO tags VALUES (8, 'painter_blue', 8, 700);
      INSERT INTO tags VALUES (9, ':d', 0, 100);
      INSERT INTO tags VALUES (10, ':o', 0, 150);
      INSERT INTO tags VALUES (11, ':_%', 0, 80);
      INSERT INTO tags VALUES (12, ':ab', 0, 60);
      INSERT INTO tags VALUES (13, 'open_mouth', 0, 5000);
      INSERT INTO tags VALUES (14, 'dance', 0, 5000);
      INSERT INTO tags VALUES
        (15, 'o_o', 0, 100), (16, 'o_looking', 1, 50), (17, 'a-10', 0, 70),
        (18, 'a_10', 0, 90), (19, 'heart', 0, 200), (20, 'ಠ_ಠ', 0, 30);
      INSERT INTO aliases VALUES (1, 1, 'aqua_eyes');
      INSERT INTO aliases VALUES (2, 5, ':opens');
      INSERT INTO aliases VALUES (3, 9, ':dash');
      INSERT INTO aliases VALUES (4, 8, ':painter');
      INSERT INTO aliases VALUES (5, 13, 'm/m'), (6, 19, '<3');
      INSERT INTO tag_search VALUES ('blue_eyes', 'blue eyes', 1, 0);
      INSERT INTO tag_search VALUES ('aqua_eyes', 'aqua eyes', 1, 1);
      INSERT INTO tag_search VALUES ('blue_hair', 'blue hair', 2, 0);
      INSERT INTO tag_search VALUES ('artist_blue', 'artist blue', 3, 0);
      INSERT INTO tag_search VALUES ('anthro', 'anthro', 4, 0);
      INSERT INTO tag_search VALUES ('species_wolf', 'species wolf', 5, 0);
      INSERT INTO tag_search VALUES ('story_contributor', 'story contributor', 6, 0);
      INSERT INTO tag_search VALUES ('world_lore', 'world lore', 7, 0);
      INSERT INTO tag_search VALUES ('painter_blue', 'painter blue', 8, 0);
      INSERT INTO tag_search VALUES (':d', ':d', 9, 0);
      INSERT INTO tag_search VALUES (':o', ':o', 10, 0);
      INSERT INTO tag_search VALUES (':_%', ':_%', 11, 0);
      INSERT INTO tag_search VALUES (':ab', ':ab', 12, 0);
      INSERT INTO tag_search VALUES ('open_mouth', 'open mouth', 13, 0);
      INSERT INTO tag_search VALUES ('dance', 'dance', 14, 0);
      INSERT INTO tag_search VALUES (':opens', ':opens', 5, 1);
      INSERT INTO tag_search VALUES (':dash', ':dash', 9, 1);
      INSERT INTO tag_search VALUES (':painter', ':painter', 8, 1);
      INSERT INTO tag_search
      SELECT name, replace(name, '_', ' '), id, 0 FROM tags WHERE id BETWEEN 15 AND 20;
      INSERT INTO tag_search
      SELECT alias, alias, tag_id, 1 FROM aliases WHERE id IN (5, 6);
      INSERT INTO zh_translations VALUES ('extra', '额外', 1);
      INSERT INTO zh_translations VALUES ('worst_quality', '最差质量', 0);
      INSERT INTO zh_translations VALUES ('no_socks', '未穿袜', 0);
      INSERT INTO zh_translations VALUES ('socks', '袜子', 0);
      INSERT INTO zh_translations VALUES ('blue_eyes', '蓝色的眼睛', 0);
      INSERT INTO zh_translations VALUES ('blue_hair', '蓝色长发', 0);
      WITH RECURSIVE seq(i) AS (
        SELECT 1 UNION ALL SELECT i + 1 FROM seq WHERE i < 450
      )
      INSERT INTO tags
      SELECT 1000 + i, 'blue_archive_' || printf('%03d', i), 0, 500 - i
      FROM seq;
      INSERT INTO tag_search(term, search_key, tag_id, kind)
      SELECT name, replace(name, '_', ' '), id, 0 FROM tags WHERE id >= 1000;
    ''');
    db.dispose();
    database = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
    );
    repository = TagCatalogRepository(database: database);
  });

  tearDown(() async {
    await repository.dispose();
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  test(
    'searches canonical tags and aliases without loading the catalog',
    () async {
      final canonical = await repository.search(_query('blue'));
      final alias = await repository.search(_query('aqua'));

      expect(canonical.first.canonicalTag, 'blue_hair');
      expect(alias.single.canonicalTag, 'blue_eyes');
      expect(alias.single.matchedAlias, 'aqua_eyes');
      expect(alias.single.matchKind, CompletionMatchKind.aliasPrefix);
      expect(alias.single.aliases, ['aqua_eyes']);
    },
  );

  test('preserves punctuation in emoticons and their aliases', () async {
    final smile = await repository.search(
      _query(':D', limit: CompletionResultLimits.all),
    );
    expect(smile.single.canonicalTag, ':d');
    expect(smile.single.matchKind, CompletionMatchKind.englishExact);
    final surprise = await repository.search(_query(':o'));
    expect(surprise.map((row) => row.canonicalTag), [':o', 'species_wolf']);
    expect(surprise.last.matchKind, CompletionMatchKind.aliasPrefix);
    final quoted = await repository.search(_query('":D"":o"'));
    expect(quoted, isEmpty);
  });

  test('honors punctuation in the middle and at the end of a tag', () async {
    for (final (token, expected) in [
      ('o_o', 'o_o'),
      ('a-', 'a-10'),
      ('a_', 'a_10'),
      ('m/m', 'open_mouth'),
      ('<3', 'heart'),
      ('ಠ_ಠ', 'ಠ_ಠ'),
    ]) {
      final query = PromptTokenParser.parse(
        text: token,
        cursorPosition: token.length,
        limit: CompletionResultLimits.all,
        locale: 'en',
      );
      final matches = await repository.search(query);
      expect(matches.map((row) => row.canonicalTag), [expected], reason: token);
    }
    expect(await repository.typedCategoryCounts(_query('o_')), {
      TagCategory.general: 1,
      TagCategory.artist: 1,
    });
    final artists = await repository.search(
      _query('o_', categoryFilter: TagCategory.artist),
    );
    expect(artists.single.canonicalTag, 'o_looking');
    expect(await repository.search(_query('d:')), isEmpty);
  });

  test('spaces still match normal tag words in either order', () async {
    const text = 'hair blue';
    final query = PromptTokenParser.parse(
      text: text,
      cursorPosition: text.length,
      limit: 20,
      locale: 'en',
    );
    expect((await repository.search(query)).single.canonicalTag, 'blue_hair');
    expect(await repository.search(_query('hair_blue')), isEmpty);
  });

  test(
    'symbol prefix counts deduplicate aliases and keep category filtering',
    () async {
      final counts = await repository.typedCategoryCounts(_query(':'));
      expect(counts, {
        TagCategory.general: 4,
        TagCategory.artist: 1,
        TagCategory.species: 1,
      });
      final artist = await repository.search(
        _query(':', categoryFilter: TagCategory.artist),
      );
      expect(artist.single.canonicalTag, 'painter_blue');
      final wildcard = await repository.search(_query(':_%'));
      expect(wildcard.single.canonicalTag, ':_%');
    },
  );

  test(
    'bundled Chinese search expands garment negation without translating',
    () async {
      for (final token in ['不穿袜子', '没穿袜子']) {
        final results = await repository.searchTranslations(_query(token));
        expect(results.single.canonicalTag, 'no_socks');
        expect(results.single.translation, '未穿袜');
        expect(results.single.matchKind, CompletionMatchKind.fullText);
      }
      final literal = await repository.searchTranslations(_query('未穿袜'));
      expect(literal.single.matchKind, CompletionMatchKind.chineseExact);
    },
  );

  test('bundled keywords require all conditions regardless of order', () async {
    for (final token in ['蓝色 眼睛', '眼睛_蓝色']) {
      final results = await repository.searchTranslations(_query(token));
      expect(results.single.canonicalTag, 'blue_eyes');
      expect(results.single.translation, '蓝色的眼睛');
      expect(results.single.matchKind, CompletionMatchKind.fullText);
    }
    expect(await repository.searchTranslations(_query('蓝色 袜子')), isEmpty);
  });

  test('resolves canonical and alias metadata in one bounded query', () async {
    final records = await repository.resolveExactTags([
      'blue_hair',
      'aqua eyes',
      'missing',
      'BLUE_HAIR',
    ]);

    expect(records.keys, {'blue_hair', 'aqua_eyes'});
    expect(records['blue_hair']?.canonicalTag, 'blue_hair');
    expect(records['blue_hair']?.postCount, 2000);
    expect(records['aqua_eyes']?.canonicalTag, 'blue_eyes');
    expect(records['aqua_eyes']?.postCount, 1000);
  });

  test('maps e621 source categories without dropping their tags', () async {
    final general = await repository.search(_query('anthro'));
    final species = await repository.search(_query('species_wolf'));
    final contributor = await repository.search(_query('story_contributor'));
    final lore = await repository.search(_query('world_lore'));
    final counts = await repository.categoryCounts();

    expect(general.single.category, TagCategory.general);
    expect(species.single.category, TagCategory.species);
    expect(contributor.single.category, TagCategory.contributor);
    expect(lore.single.category, TagCategory.lore);
    expect(counts[TagCategory.general], 464);
    expect(counts[TagCategory.species], 1);
    expect(counts[TagCategory.contributor], 1);
    expect(counts[TagCategory.lore], 1);
  });

  test('escapes special input and respects the result limit', () async {
    final special = await repository.search(_query('blue" OR *', limit: 1));
    final limited = await repository.search(_query('blue', limit: 1));

    expect(special, isA<List<CompletionCandidate>>());
    expect(limited, hasLength(1));
    expect(limited.single.canonicalTag, 'blue_hair');
  });

  test('lists and searches only artist tags for an artist prefix', () async {
    final allArtists = await repository.search(
      _query('', categoryFilter: TagCategory.artist),
    );
    final matchingArtists = await repository.search(
      _query('blue', categoryFilter: TagCategory.artist),
    );

    expect(allArtists.map((candidate) => candidate.canonicalTag), [
      'painter_blue',
      'artist_blue',
      'o_looking',
    ]);
    expect(matchingArtists.map((candidate) => candidate.canonicalTag), [
      'painter_blue',
      'artist_blue',
    ]);
    expect(
      matchingArtists.every(
        (candidate) => candidate.category == TagCategory.artist,
      ),
      isTrue,
    );
  });

  test('returns exhaustive matches beyond the previous 300-row cap', () async {
    final results = await repository.search(
      _query('blue_archive', limit: CompletionResultLimits.all),
    );

    expect(results, hasLength(450));
    expect(results.first.canonicalTag, 'blue_archive_001');
    expect(results.last.canonicalTag, 'blue_archive_450');
  });

  test('按覆盖与补充模式分别查询内置翻译', () async {
    final overrides = await repository.resolveTranslations([
      'extra',
      'worst quality',
    ], mode: BundledTranslationMode.override);
    final missing = await repository.resolveTranslations([
      'extra',
      'worst quality',
    ], mode: BundledTranslationMode.missing);

    expect(overrides, {'extra': '额外'});
    expect(missing, {'worst_quality': '最差质量'});
  });
}

CompletionQuery _query(
  String token, {
  int limit = 20,
  TagCategory? categoryFilter,
}) => CompletionQuery(
  fullText: token,
  cursorPosition: token.length,
  token: token,
  replacementRange: TextReplacementRange(start: 0, end: token.length),
  existingTags: const {},
  limit: limit,
  locale: 'en',
  categoryFilter: categoryFilter,
);
