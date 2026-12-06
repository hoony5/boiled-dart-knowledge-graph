import 'package:dart_knowledge_graph/src/knowledge_context.dart';
import 'package:dart_knowledge_graph/src/knowledge_corpus.dart';
import 'package:dart_knowledge_graph/src/knowledge_engine.dart';
import 'package:dart_knowledge_graph/src/knowledge_grounding.dart';
import 'package:dart_knowledge_graph/src/knowledge_source_manifest.dart';
import 'package:test/test.dart';

KnowledgeContextDocument _document(
  String id,
  String text, {
  String revision = 'r1',
  String owner = 'owner',
  String workspace = 'workspace',
}) => KnowledgeContextDocument(
  manifest: KnowledgeSourceManifest(
    ownerKey: owner,
    workspaceId: workspace,
    sourceId: id,
    kind: KnowledgeSourceKind.wiki,
    revision: revision,
    contentHash: KnowledgeSourceManifest.hashText(text),
  ),
  title: '인증 정책',
  text: text,
);

Future<KnowledgeContextResponse> _retrieve(
  List<KnowledgeContextDocument> documents,
) =>
    KnowledgeContextRetriever(source: InMemoryKnowledgeContextSource(documents))
        .retrieve(
          KnowledgeContextQuery(
            ownerKey: 'owner',
            workspaceId: 'workspace',
            question: '인증',
          ),
        );

KnowledgeClaimCandidate _claim(String statement, List<int> indices) =>
    KnowledgeClaimCandidate(statement: statement, evidenceIndices: indices);

KnowledgeGroundingReport _verify(
  Iterable<KnowledgeContextDocument> documents,
  KnowledgeContextResponse pack,
  List<KnowledgeClaimCandidate> claims,
) => KnowledgeGroundingGate.verify(
  ownerKey: 'owner',
  workspaceId: 'workspace',
  currentSources: documents,
  evidence: pack,
  claims: claims,
);

KnowledgeContextHit _spoof(
  KnowledgeContextHit hit, {
  String? revision,
  String? sha,
  int? schemaVersion,
  int? start,
  int? end,
  String? excerpt,
  String? owner,
}) => KnowledgeContextHit(
  ownerKey: owner ?? hit.ownerKey,
  workspaceId: hit.workspaceId,
  schemaVersion: schemaVersion ?? hit.schemaVersion,
  origin: hit.origin,
  license: hit.license,
  key: hit.key,
  title: hit.title,
  revision: revision ?? hit.revision,
  contentHash: sha ?? hit.contentHash,
  excerpt: excerpt ?? hit.excerpt,
  start: start ?? hit.start,
  end: end ?? hit.end,
  score: hit.score,
  graphRelated: hit.graphRelated,
);

KnowledgeContextResponse _packWith(KnowledgeContextHit hit) =>
    KnowledgeContextResponse(
      hits: [hit],
      usedExcerptChars: hit.excerpt.length,
      truncated: false,
    );

void main() {
  test('exact quotation is grounded only in current canonical bytes', () async {
    final docs = [_document('auth', '인증은 원본 정책을 따라야 한다.')];
    final evidence = await _retrieve(docs);
    final report = _verify(docs, evidence, [
      _claim('원본 정책을 따라야 한다.', [0]),
    ]);
    expect(report.status, KnowledgeAnswerGrounding.verifiedQuotes);
    expect(
      report.assessments.single.status,
      KnowledgeClaimGrounding.verifiedQuote,
    );
    expect(report.assessments.single.verifiedEvidenceIndices, [0]);
    expect(docs.single.text, '인증은 원본 정책을 따라야 한다.');
  });

  test(
    'paraphrases and negation are NOT certified by keyword overlap',
    () async {
      final docs = [_document('auth', '인증에는 OTP 확인이 필요하다.')];
      final evidence = await _retrieve(docs);
      for (final statement in ['인증에는 OTP가 필수다.', '인증에는 OTP 확인이 필요하지 않다.']) {
        final report = _verify(docs, evidence, [
          _claim(statement, [0]),
        ]);
        expect(report.status, KnowledgeAnswerGrounding.withheld);
        expect(
          report.assessments.single.status,
          KnowledgeClaimGrounding.needsSemanticReview,
        );
        expect(report.assessments.single.verifiedEvidenceIndices, isEmpty);
      }
    },
  );

  test(
    'missing or forged citation is withheld rather than silently repaired',
    () async {
      final docs = [_document('auth', '인증 관련 본문')];
      final evidence = await _retrieve(docs);
      final missing = _verify(docs, evidence, [_claim('인증', [])]);
      expect(
        missing.assessments.single.status,
        KnowledgeClaimGrounding.missingEvidence,
      );
      final forged = _verify(docs, evidence, [
        _claim('인증', [0, 1]),
      ]);
      expect(
        forged.assessments.single.status,
        KnowledgeClaimGrounding.invalidEvidence,
      );
      expect(forged.assessments.single.verifiedEvidenceIndices, isEmpty);
    },
  );

  test('a relevant citation cannot launder an unrelated citation', () async {
    final docs = [
      _document('auth-a', '인증은 승인 후 사용할 수 있다.'),
      _document('auth-b', '인증은 담당자에게 문의한다.'),
    ];
    final evidence = await _retrieve(docs);
    expect(evidence.hits, hasLength(2));
    final report = _verify(docs, evidence, [
      _claim('승인 후 사용할 수 있다.', [0, 1]),
    ]);
    expect(report.status, KnowledgeAnswerGrounding.withheld);
    expect(
      report.assessments.single.status,
      KnowledgeClaimGrounding.needsSemanticReview,
    );
  });

  test('revision, hash, raw span, and excerpt cannot be forged', () async {
    final docs = [_document('auth', '인증은 현재 정책')];
    final evidence = await _retrieve(docs);
    final hit = evidence.hits.single;
    for (final forged in [
      _spoof(hit, revision: 'r0'),
      _spoof(hit, sha: '0' * 64),
      _spoof(hit, schemaVersion: 99),
      _spoof(hit, start: 1),
      _spoof(hit, end: 999),
      _spoof(hit, excerpt: '인증은 위조 정책'),
      _spoof(hit, owner: 'another-owner'),
    ]) {
      final checked = _verify(docs, _packWith(forged), [
        _claim('인증', [0]),
      ]);
      expect(
        checked.assessments.single.status,
        KnowledgeClaimGrounding.invalidEvidence,
      );
    }
  });

  test(
    'stale title or same-body revision changes invalidate old packets',
    () async {
      final docs = [_document('auth', '인증 원문')];
      final evidence = await _retrieve(docs);
      final moved = [_document('auth', '인증 원문', revision: 'r2')];
      expect(
        _verify(moved, evidence, [
          _claim('인증', [0]),
        ]).assessments.single.status,
        KnowledgeClaimGrounding.invalidEvidence,
      );
      final removed = _verify(const [], evidence, [
        _claim('인증', [0]),
      ]);
      expect(removed.status, KnowledgeAnswerGrounding.withheld);
      expect(
        removed.assessments.single.status,
        KnowledgeClaimGrounding.invalidEvidence,
      );
    },
  );

  test(
    'cross-owner canonical input never joins the verification scope',
    () async {
      final docs = [_document('auth', '인증 원문')];
      final evidence = await _retrieve(docs);
      expect(
        () => _verify(
          [_document('auth', '인증 비밀', owner: 'foreign')],
          evidence,
          [
            _claim('인증', [0]),
          ],
        ),
        throwsStateError,
      );
    },
  );

  test('partial results do not approve unverified claims', () async {
    final docs = [_document('auth', '인증 검토가 필요하다.')];
    final evidence = await _retrieve(docs);
    final report = _verify(docs, evidence, [
      _claim('인증 검토가 필요하다.', [0]),
      _claim('검토가 완료됐다.', [0]),
      _claim('출처가 없는 문장', []),
    ]);
    expect(report.status, KnowledgeAnswerGrounding.partial);
    expect(report.assessments.map((e) => e.status), [
      KnowledgeClaimGrounding.verifiedQuote,
      KnowledgeClaimGrounding.needsSemanticReview,
      KnowledgeClaimGrounding.missingEvidence,
    ]);
    expect(report.assessments[1].verifiedEvidenceIndices, isEmpty);
  });

  test('candidate and report budgets fail closed', () async {
    final docs = [_document('auth', '인증')];
    final evidence = await _retrieve(docs);
    expect(() => _claim(' ', [0]), throwsArgumentError);
    expect(() => _claim('x' * 1025, [0]), throwsArgumentError);
    expect(() => _claim('인증', [0, 0]), throwsArgumentError);
    expect(() => _claim('인증', [-1]), throwsArgumentError);
    expect(
      () =>
          _verify(docs, evidence, List.generate(21, (_) => _claim('인증', [0]))),
      throwsArgumentError,
    );
  });

  test(
    'engine checks prior packets against a newer corpus and revokes on clear',
    () async {
      final original = _document('auth', '인증 원문');
      KnowledgeCanonicalText item(KnowledgeContextDocument doc) =>
          KnowledgeCanonicalText(
            manifest: doc.manifest,
            title: doc.title,
            text: doc.text,
          );
      KnowledgeCorpusSnapshot corpus(KnowledgeContextDocument doc) =>
          KnowledgeCorpusSnapshot(
            ownerKey: 'owner',
            workspaceId: 'workspace',
            sources: [item(doc)],
          );
      final engine = LocalKnowledgeEngine(
        ownerKey: 'owner',
        workspaceId: 'workspace',
      );
      addTearDown(engine.close);
      await engine.replace(corpus(original));
      final pack = await engine.retrieve(
        KnowledgeContextQuery(
          ownerKey: 'owner',
          workspaceId: 'workspace',
          question: '인증',
        ),
      );
      final claim = _claim('인증 원문', [0]);
      expect(
        engine.verifyClaims(evidence: pack, claims: [claim]).status,
        KnowledgeAnswerGrounding.verifiedQuotes,
      );
      await engine.replace(
        corpus(_document('auth', '인증 신규 원문', revision: 'r2')),
      );
      expect(
        engine
            .verifyClaims(evidence: pack, claims: [claim])
            .assessments
            .single
            .status,
        KnowledgeClaimGrounding.invalidEvidence,
      );
      engine.clear();
      expect(
        () => engine.verifyClaims(evidence: pack, claims: [claim]),
        throwsStateError,
      );
    },
  );
}
