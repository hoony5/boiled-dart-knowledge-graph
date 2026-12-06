import 'package:test/test.dart';
import 'package:dart_knowledge_graph/src/knowledge_evidence.dart';
import 'package:dart_knowledge_graph/src/knowledge_source_manifest.dart';

KnowledgeSourceManifest manifest(
  String data, {
  String revision = '1',
  String owner = 'o',
  int schemaVersion = 1,
}) => KnowledgeSourceManifest(
  ownerKey: owner,
  workspaceId: 'w',
  sourceId: 's',
  kind: KnowledgeSourceKind.wiki,
  revision: revision,
  schemaVersion: schemaVersion,
  contentHash: KnowledgeSourceManifest.hashText(data),
);

KnowledgeEvidenceFact fact(
  KnowledgeSourceManifest source, {
  String object = 'value',
}) => KnowledgeEvidenceFact(
  id: 'f',
  type: 'relation',
  assertion: KnowledgeAssertion(
    subject: 'subject',
    predicate: 'has',
    object: object,
    evidenceSourceId: source.sourceId,
    evidenceRevision: source.revision,
    evidenceHash: source.contentHash,
    approved: true,
  ),
);

void main() {
  test('explicit approval only; unchanged evidence keeps approval', () {
    final store = KnowledgeEvidenceStore(ownerKey: 'o', workspaceId: 'w');
    final m = manifest('body');
    store.rebuild(sources: [m], facts: [fact(m)]);
    expect(store.approvedFacts, isEmpty);
    store.approve('f');
    expect(store.approvedFacts.length, 1);
    store.rebuild(sources: [m], facts: [fact(m)]);
    expect(store.approvedFacts.length, 1);
    store.rebuild(
      sources: [m],
      facts: [fact(m, object: 'changed')],
    );
    expect(store.approvedFacts, isEmpty);
  });

  test('stale, missing or revoked evidence withdraws approval', () {
    final store = KnowledgeEvidenceStore(ownerKey: 'o', workspaceId: 'w');
    final m = manifest('body');
    store.rebuild(sources: [m], facts: [fact(m)]);
    store.approve('f');
    store.rebuild(
      sources: [manifest('new', revision: '2')],
      facts: [fact(m)],
    );
    expect(store.snapshot['f']!.status, KnowledgeEvidenceStatus.withdrawn);
    expect(() => store.approve('f'), throwsStateError);
    store.rebuild(sources: [m], facts: [fact(m)]);
    expect(store.approvedFacts, isEmpty);
    store.approve('f');
    store.revokeSource('s');
    expect(store.snapshot['f']!.status, KnowledgeEvidenceStatus.withdrawn);
    expect(store.approvedFacts, isEmpty);
  });

  test('schema bump invalidates stale approval despite same revision/hash', () {
    final store = KnowledgeEvidenceStore(ownerKey: 'o', workspaceId: 'w');
    final first = manifest('body');
    final upgraded = manifest('body', schemaVersion: 2);
    store.rebuild(sources: [first], facts: [fact(first)]);
    store.approve('f');
    store.rebuild(sources: [upgraded], facts: [fact(upgraded)]);
    expect(store.snapshot['f']!.status, KnowledgeEvidenceStatus.pending);
    expect(store.approvedFacts, isEmpty);
  });

  test('same revision with changed hash withdraws previous evidence', () {
    final store = KnowledgeEvidenceStore(ownerKey: 'o', workspaceId: 'w');
    final old = manifest('body');
    final changed = manifest('updated');
    store.rebuild(sources: [old], facts: [fact(old)]);
    store.approve('f');
    store.rebuild(sources: [changed], facts: [fact(old)]);
    expect(store.snapshot['f']!.status, KnowledgeEvidenceStatus.withdrawn);
    expect(store.approvedFacts, isEmpty);
    store.rebuild(sources: [changed], facts: [fact(changed)]);
    expect(store.snapshot['f']!.status, KnowledgeEvidenceStatus.pending);
  });

  test('cross-scope and duplicate snapshots fail atomically', () {
    final store = KnowledgeEvidenceStore(ownerKey: 'o', workspaceId: 'w');
    final m = manifest('body');
    store.rebuild(sources: [m], facts: [fact(m)]);
    store.approve('f');
    expect(
      () => store.rebuild(
        sources: [manifest('wrong', owner: 'x')],
        facts: [],
      ),
      throwsArgumentError,
    );
    expect(
      () => store.rebuild(sources: [m, m], facts: []),
      throwsArgumentError,
    );
    expect(
      () => store.rebuild(sources: [m], facts: [fact(m), fact(m)]),
      throwsArgumentError,
    );
    expect(store.approvedFacts.length, 1);
  });
}
