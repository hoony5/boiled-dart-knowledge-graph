import 'package:test/test.dart';
import 'package:dart_knowledge_graph/src/knowledge_incremental.dart';
import 'package:dart_knowledge_graph/src/knowledge_source_manifest.dart';

KnowledgeSourceInput source(
  String id,
  String content, {
  String revision = '1',
  String owner = 'o',
  String workspace = 'w',
  int schemaVersion = 1,
}) {
  return KnowledgeSourceInput(
    KnowledgeSourceManifest(
      ownerKey: owner,
      workspaceId: workspace,
      sourceId: id,
      kind: KnowledgeSourceKind.skill,
      revision: revision,
      schemaVersion: schemaVersion,
      contentHash: KnowledgeSourceManifest.hashText(content),
    ),
    content,
  );
}

void main() {
  test('complete snapshots produce changed, unchanged and deleted', () {
    final index = KnowledgeIncrementalIndex(ownerKey: 'o', workspaceId: 'w');
    expect(index.rebuild([source('a', 'A'), source('b', 'B')]).changed, [
      'a',
      'b',
    ]);
    final plan = index.plan([source('a', 'A'), source('c', 'C')]);
    expect(plan.unchanged, ['a']);
    expect(plan.changed, ['c']);
    expect(plan.deleted, ['b']);
    index.apply(plan);
    expect(index.snapshot.keys.toSet(), {'a', 'c'});
    expect(() => index.apply(plan), throwsStateError);
  });

  test('revision change is material even with identical content', () {
    final index = KnowledgeIncrementalIndex(ownerKey: 'o', workspaceId: 'w');
    index.rebuild([source('a', 'same')]);
    expect(index.plan([source('a', 'same', revision: '2')]).changed, ['a']);
  });

  test('schema bump and changed bytes with same revision are changed', () {
    final index = KnowledgeIncrementalIndex(ownerKey: 'o', workspaceId: 'w');
    index.rebuild([source('a', 'same')]);
    expect(index.plan([source('a', 'same', schemaVersion: 2)]).changed, ['a']);
    expect(index.plan([source('a', 'different')]).changed, ['a']);
  });

  test(
    'plan cannot be replayed or applied on a different same-scope index',
    () {
      final index = KnowledgeIncrementalIndex(ownerKey: 'o', workspaceId: 'w');
      final other = KnowledgeIncrementalIndex(ownerKey: 'o', workspaceId: 'w');
      final plan = index.plan([source('a', 'A')]);
      expect(() => plan.next.clear(), throwsUnsupportedError);
      expect(() => other.apply(plan), throwsStateError);
      expect(other.snapshot, isEmpty);
      index.apply(plan);
      expect(() => index.apply(plan), throwsStateError);
      expect(index.snapshot.keys, ['a']);
    },
  );

  test(
    'hash tampering, duplicate identity and scope never partially apply',
    () {
      final index = KnowledgeIncrementalIndex(ownerKey: 'o', workspaceId: 'w');
      index.rebuild([source('a', 'original')]);
      final before = index.generation;
      expect(
        () => index.rebuild([
          source('x', 'X'),
          KnowledgeSourceInput(source('a', 'A').manifest, 'tampered'),
        ]),
        throwsStateError,
      );
      expect(
        () => index.rebuild([source('x', 'X'), source('x', 'X')]),
        throwsArgumentError,
      );
      expect(
        () => index.rebuild([source('x', 'X', owner: 'other')]),
        throwsArgumentError,
      );
      expect(index.generation, before);
      expect(index.snapshot.keys, ['a']);
    },
  );
}
