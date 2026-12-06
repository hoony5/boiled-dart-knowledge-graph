import 'package:dart_knowledge_graph/src/knowledge_source_manifest.dart';
import 'package:test/test.dart';

void main() {
  test('content hashing distinguishes changed sources across domains', () {
    KnowledgeSourceManifest manifest(String text) => KnowledgeSourceManifest(
      ownerKey: 'owner',
      workspaceId: 'workspace',
      sourceId: 'skill:notes',
      kind: KnowledgeSourceKind.skill,
      revision: '1',
      contentHash: KnowledgeSourceManifest.hashText(text),
    );
    expect(manifest('same').hasChangedFrom(manifest('same')), isFalse);
    expect(manifest('changed').hasChangedFrom(manifest('same')), isTrue);
  });

  test('assertions cannot be created without grounded evidence', () {
    expect(
      () => KnowledgeAssertion(
        subject: 'project',
        predicate: 'uses',
        object: 'SQLite',
        evidenceSourceId: 'doc-1',
        evidenceRevision: 'r1',
        evidenceHash: 'invalid',
      ),
      throwsArgumentError,
    );
    final assertion = KnowledgeAssertion(
      subject: 'project',
      predicate: 'uses',
      object: 'SQLite',
      evidenceSourceId: 'doc-1',
      evidenceRevision: 'r1',
      evidenceHash: KnowledgeSourceManifest.hashText('source text'),
    );
    expect(assertion.approved, isFalse);
  });
}
