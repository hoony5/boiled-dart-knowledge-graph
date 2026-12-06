import 'package:dart_knowledge_graph/src/knowledge_context.dart';
import 'package:dart_knowledge_graph/src/knowledge_corpus.dart';
import 'package:dart_knowledge_graph/src/knowledge_engine.dart';
import 'package:dart_knowledge_graph/src/knowledge_evidence.dart';
import 'package:dart_knowledge_graph/src/knowledge_skillbook.dart';
import 'package:dart_knowledge_graph/src/knowledge_source_manifest.dart';
import 'package:test/test.dart';

KnowledgeCanonicalText article(
  String id,
  String title,
  String text, {
  String revision = 'r1',
  int schemaVersion = 1,
  KnowledgeSourceKind kind = KnowledgeSourceKind.wiki,
  String owner = 'owner',
  String workspace = 'personal',
  List<KnowledgeSourceLink> links = const [],
}) => KnowledgeCanonicalText(
  manifest: KnowledgeSourceManifest(
    ownerKey: owner,
    workspaceId: workspace,
    sourceId: id,
    kind: kind,
    revision: revision,
    schemaVersion: schemaVersion,
    contentHash: KnowledgeSourceManifest.hashText(text),
  ),
  title: title,
  text: text,
  outgoing: links,
);

KnowledgeCorpusSnapshot corpus(List<KnowledgeCanonicalText> sources) =>
    KnowledgeCorpusSnapshot(
      ownerKey: 'owner',
      workspaceId: 'personal',
      sources: sources,
    );

void main() {
  test(
    'mixed Wiki and Skillbook files become a scoped knowledge corpus',
    () async {
      final skill = KnowledgeSkillbookAdapter.importFiles({
        'SKILL.md': '''
---
name: account-guide
description: Describes account procedures.
metadata:
  skillbook-type: guide
---
# Account guide

See [Security](references/security.md) for the next stage.
''',
        'references/security.md': '# Security\n\n계정 정책 보안 요구 사항',
        'scripts/do-not-run.sh': 'exit 101',
      });
      final wiki = article(
        'wiki-a',
        '계정 정책',
        '로그인에는 OTP가 필요하다.',
        links: [
          KnowledgeSourceLink(
            targetKind: KnowledgeSourceKind.wiki,
            targetId: 'wiki-b',
            relation: 'wiki_link',
          ),
        ],
      );
      final evidence = article('wiki-b', '승인 근거', '보안팀이 OTP 사용을 승인했다.');
      final input = corpus([
        wiki,
        evidence,
        ...KnowledgeSkillbookSources.fromPackage(
          ownerKey: 'owner',
          workspaceId: 'personal',
          package: skill,
        ),
      ]);
      expect(input.documents.length, 4);
      expect(input.nodes.length, 4);
      expect(input.edges.length, 2);
      expect(
        input.documents
            .where(
              (document) => document.manifest.kind == KnowledgeSourceKind.skill,
            )
            .length,
        2,
      );

      final engine = LocalKnowledgeEngine(
        ownerKey: 'owner',
        workspaceId: 'personal',
        csrNodeThreshold: 2,
      );
      addTearDown(engine.close);
      final change = await engine.replace(input);
      expect(change, isNotNull);
      expect(change!.changed, hasLength(4));
      expect(engine.sourceCount, 4);
      expect(engine.usesCsr, isTrue);

      final response = await engine.retrieve(
        KnowledgeContextQuery(
          ownerKey: 'owner',
          workspaceId: 'personal',
          question: 'OTP',
          maxRelatedNodes: 4,
        ),
      );
      expect(response.hits.map((hit) => hit.key.sourceId), contains('wiki-a'));
      expect(response.hits.map((hit) => hit.key.sourceId), contains('wiki-b'));
      expect(response.toAgentContext(), contains('"sha256":'));
      expect(response.toAgentContext(), isNot(contains('exit 101')));

      final guide = await engine.retrieve(
        KnowledgeContextQuery(
          ownerKey: 'owner',
          workspaceId: 'personal',
          question: 'Account',
        ),
      );
      expect(
        guide.hits.any(
          (hit) => hit.key.sourceId.startsWith('skillbook:account-guide/'),
        ),
        isTrue,
      );
      expect(
        guide.hits.any((hit) => hit.graphRelated),
        isTrue,
        reason: 'SKILL.md TOC references should resolve to another source',
      );
    },
  );

  test(
    'source revisions and deletes withdraw approved claims, never originals',
    () async {
      final before = article('wiki-a', '인증', '기존 정책');
      final related = article('wiki-b', '증거', '원래 근거');
      final assertion = KnowledgeEvidenceFact(
        id: 'fact-1',
        type: 'uses',
        assertion: KnowledgeAssertion(
          subject: 'auth',
          predicate: 'uses',
          object: 'OTP',
          evidenceSourceId: before.manifest.sourceId,
          evidenceRevision: before.manifest.revision,
          evidenceHash: before.manifest.contentHash,
        ),
      );
      final engine = LocalKnowledgeEngine(
        ownerKey: 'owner',
        workspaceId: 'personal',
      );
      addTearDown(engine.close);
      final first = await engine.replace(
        corpus([before, related]),
        facts: [assertion],
      );
      expect(first!.changed, ['wiki-a', 'wiki-b']);
      expect(engine.graphBuildCount, 1);
      expect(engine.approvedFacts, isEmpty);
      engine.approveFact('fact-1');
      expect(engine.approvedFacts.map((f) => f.id), ['fact-1']);
      final unchanged = await engine.replace(
        corpus([related, before]),
        facts: [assertion],
      );
      expect(unchanged!.changed, isEmpty);
      expect(unchanged.unchanged, ['wiki-a', 'wiki-b']);
      expect(engine.graphBuildCount, 1);
      expect(engine.approvedFacts, hasLength(1));
      final revised = article('wiki-a', '인증', '변경된 정책', revision: 'r2');
      final changed = await engine.replace(
        corpus([revised]),
        facts: [assertion],
      );
      expect(changed!.changed, ['wiki-a']);
      expect(engine.graphBuildCount, 2);
      expect(changed.deleted, ['wiki-b']);
      expect(engine.approvedFacts, isEmpty);
      expect(before.text, '기존 정책');
      final context = await engine.retrieve(
        KnowledgeContextQuery(
          ownerKey: 'owner',
          workspaceId: 'personal',
          question: '변경된',
        ),
      );
      expect(context.hits.single.excerpt, '변경된 정책');
      expect(context.hits.single.contentHash, revised.manifest.contentHash);
    },
  );

  test(
    'unsafe missing links are discarded and cross-scope inputs rejected',
    () {
      final entry = article(
        'wiki-a',
        'Wiki',
        'No links created from missing references.',
        links: [
          KnowledgeSourceLink(
            targetKind: KnowledgeSourceKind.wiki,
            targetId: 'missing',
            relation: 'references',
          ),
        ],
      );
      expect(corpus([entry]).edges, isEmpty);
      expect(() => corpus([entry, entry]), throwsArgumentError);
      expect(
        () => corpus([
          entry,
          article('foreign', 'Other owner', 'Private', owner: 'other'),
        ]),
        throwsArgumentError,
      );
      expect(
        () => corpus([
          entry,
          article(
            'wiki-a',
            'Same source ID different type',
            'Collision',
            kind: KnowledgeSourceKind.document,
          ),
        ]),
        throwsArgumentError,
      );
    },
  );

  test(
    'logout fences an in-flight CSR build and erases stored context',
    () async {
      final engine = LocalKnowledgeEngine(
        ownerKey: 'owner',
        workspaceId: 'personal',
        csrNodeThreshold: 1,
      );
      addTearDown(engine.close);
      final docs = [
        for (var i = 0; i < 1000; i++)
          article('page-$i', 'Document', 'Original $i'),
      ];
      final pending = engine.replace(corpus(docs));
      engine.clear();
      expect(await pending, isNull);
      expect(engine.isReady, isFalse);
      expect(engine.sourceCount, 0);
      final after = await engine.retrieve(
        KnowledgeContextQuery(
          ownerKey: 'owner',
          workspaceId: 'personal',
          question: 'Original',
        ),
      );
      expect(after.hits, isEmpty);
      await engine.replace(corpus([docs.first]));
      expect(engine.isReady, isTrue);
      engine.close();
      expect(engine.isClosed, isTrue);
      await expectLater(engine.replace(corpus([docs.first])), throwsStateError);
    },
  );
}
