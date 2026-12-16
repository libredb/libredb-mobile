import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:libredb_mobile/features/object_browser/domain/preview_statement_generator.dart';
import 'package:libredb_mobile/infrastructure/studio/provider_meta_json.dart';
import 'package:libredb_mobile/shared/models/provider_meta.dart';

/// `POST /api/db/provider-meta` as Studio 2.3.0 answers it (docs/studio.md, "Studio 2.x declarations"): no default
/// port, the object model beside the capabilities, and a query dialect for MongoDB.
ProviderMeta _recorded(String engine) =>
    ProviderMetaJson.read(File('test/fixtures/studio/v2/meta_$engine.json').readAsStringSync());

void main() {
  const generator = PreviewStatementGenerator();

  ObjectKind relation(ProviderMeta meta) => meta.objectKinds.firstWhere((kind) => kind.role == 'relation');

  test('MongoDB, which declares its dialect, keeps its find and count commands', () {
    final meta = _recorded('mongodb');
    expect(meta.queryDialect, 'mongodb');
    // The text Studio 2.3.0 answers itself from POST /api/db/objects/request for the same collection.
    expect(
      generator.preview(meta, relation(meta), ['shop', 'people']),
      const PreviewStatement(
        statement:
            '{\n  "database": "shop",\n  "collection": "people",\n  "operation": "find",\n  "filter": {},\n'
            '  "options": {\n    "limit": 50\n  }\n}',
      ),
    );
    expect(
      generator.count(meta, relation(meta), ['shop', 'people']),
      const PreviewStatement(
        statement: '{\n  "database": "shop",\n  "collection": "people",\n  "operation": "count",\n  "filter": {}\n}',
      ),
    );
  });

  test('SQL Server counts with the expression it declares', () {
    final meta = _recorded('mssql');
    expect(meta.defaultPort, isNull);
    expect(
      generator.count(meta, relation(meta), ['app', 'dbo', 'Orders']),
      isA<PreviewStatement>().having(
        (answer) => answer.statement,
        'statement',
        'SELECT COUNT_BIG(*) AS row_count\nFROM app.dbo."Orders";',
      ),
    );
  });

  for (final engine in ['couchbase', 'db2']) {
    test('$engine, whose preview Studio writes on its server, gets no preview and no count', () {
      final meta = _recorded(engine);
      final path = [for (final level in meta.containerLevels) level.id, 'orders'];
      expect(generator.preview(meta, relation(meta), path), isA<PreviewUnavailable>());
      expect(generator.count(meta, relation(meta), path), isA<PreviewUnavailable>());
    });
  }

  test('Spark spells a namespace as the engine does, so the app quotes none', () {
    final meta = _recorded('spark');
    expect(meta.spellsContainerNamesAsEngine, isTrue);
    expect(generator.preview(meta, relation(meta), ['a.b', 'orders']), isA<PreviewUnavailable>());
  });

  test('the object model beside the capabilities is read', () {
    expect(_recorded('mssql').containerPathShapes, 'prefixes');
    expect(
      ProviderMetaJson.read(
        '{"capabilities":{"queryLanguage":"sql","schemaRefreshPattern":"x"},'
        '"objectModel":{"tablesAreDerivedGroupings":true}}',
      ).tablesAreDerivedGroupings,
      isTrue,
    );
  });

  test('the engine is named', () => expect(_recorded('postgres').engineId, 'postgres'));
}
