import 'package:dart_knowledge_graph/src/knowledge_answer_guard.dart';
import 'package:dart_knowledge_graph/src/knowledge_corpus.dart';
import 'package:dart_knowledge_graph/src/knowledge_engine.dart';
import 'package:dart_knowledge_graph/src/knowledge_graph.dart';
import 'package:dart_knowledge_graph/src/knowledge_grounding.dart';
import 'package:dart_knowledge_graph/src/knowledge_source_manifest.dart';
import 'package:test/test.dart';

KnowledgeCanonicalText _source(
  String id,
  String body, {
  String revision = 'r1',
  String title = '인증 지침',
}) => KnowledgeCanonicalText(
  manifest: KnowledgeSourceManifest(
    ownerKey: 'owner',
    workspaceId: 'workspace',
    sourceId: id,
    kind: KnowledgeSourceKind.wiki,
    revision: revision,
    contentHash: KnowledgeSourceManifest.hashText(body),
  ),
  title: title,
  text: body,
);

KnowledgeCorpusSnapshot _corpus(List<KnowledgeCanonicalText> items) =>
    KnowledgeCorpusSnapshot(
      ownerKey: 'owner',
      workspaceId: 'workspace',
      sources: items,
    );

KnowledgeAnswerDraftClaim _draft(
  KnowledgeCanonicalText source,
  String statement,
) => KnowledgeAnswerDraftClaim(
  statement: statement,
  source: KnowledgeAnswerSourceRef(
    key: source.key,
    revision: source.manifest.revision,
    sha256: source.manifest.contentHash,
  ),
);

void main() {
  late LocalKnowledgeEngine engine;
  setUp(() {
    engine = LocalKnowledgeEngine(ownerKey: 'owner', workspaceId: 'workspace');
  });
  tearDown(() => engine.close());

  test(
    'all structured quotes pass with bounded current-source citations',
    () async {
      final source = _source('wiki-1', '🙂 인증에는 OTP 확인이 필요하다.');
      await engine.replace(_corpus([source]));
      const quote = '인증에는 OTP 확인이 필요하다.';
      final report = await KnowledgeAnswerGuard.verify(
        engine: engine,
        question: '인증 정책',
        claims: [_draft(source, quote)],
        isAuthorized: () => true,
      );
      expect(report.status, KnowledgeAnswerGrounding.verifiedQuotes);
      expect(report.acceptedText, quote);
      expect(report.retrievalCount, 1);
      final citation = report.reviews.single.citation!;
      expect(citation.start, source.text.indexOf(quote));
      expect(citation.end, citation.start + quote.length);
      expect(source.text.substring(citation.start, citation.end), quote);
      expect(report.semanticVerification, 'not_available');
      expect(report.conflictVerification, 'not_checked');
    },
  );

  test('one unsupported sentence withholds entire generated answer', () async {
    final source = _source('wiki-1', '인증에는 OTP 확인이 필요하다.');
    await engine.replace(_corpus([source]));
    final report = await KnowledgeAnswerGuard.verify(
      engine: engine,
      question: '인증',
      claims: [
        _draft(source, '인증에는 OTP 확인이 필요하다.'),
        _draft(source, '인증에는 OTP가 전혀 필요하지 않다.'),
      ],
      maxRetrievals: 1,
      isAuthorized: () => true,
    );
    expect(report.status, KnowledgeAnswerGrounding.partial);
    expect(report.acceptedText, isEmpty);
    expect(report.retrievalCount, 1);
    expect(report.reviews[0].status, KnowledgeClaimGrounding.verifiedQuote);
    expect(
      report.reviews[1].status,
      KnowledgeClaimGrounding.needsSemanticReview,
    );
    expect(report.reviews[1].citation, isNull);
  });

  test(
    'one targeted retrieval finds quote clipped from original excerpt',
    () async {
      final body = '인증 관련 문서 ${'가' * 2600} 진짜 확인된 약관 문장입니다.';
      final source = _source('wiki-1', body);
      await engine.replace(_corpus([source]));
      const quote = '진짜 확인된 약관 문장입니다.';
      final report = await KnowledgeAnswerGuard.verify(
        engine: engine,
        question: '인증',
        claims: [_draft(source, quote)],
        isAuthorized: () => true,
        maxRetrievals: 2,
      );
      expect(report.status, KnowledgeAnswerGrounding.verifiedQuotes);
      expect(report.retrievalCount, 2);
      expect(report.acceptedText, quote);
      expect(report.reviews.single.citation!.start, body.indexOf(quote));
    },
  );

  test(
    'global retrieval limit is not per-claim and forgery cannot be rescued',
    () async {
      final source = _source('wiki-1', '인증 지침은 승인된 사용자만 사용한다.');
      await engine.replace(_corpus([source]));
      final forged = KnowledgeAnswerDraftClaim(
        statement: '승인된 사용자만 사용한다.',
        source: KnowledgeAnswerSourceRef(
          key: const KnowledgeNodeKey('wiki', 'made-up-id'),
          revision: source.manifest.revision,
          sha256: source.manifest.contentHash,
        ),
      );
      final report = await KnowledgeAnswerGuard.verify(
        engine: engine,
        question: '인증',
        claims: [
          forged,
          _draft(source, '알려지지 않은 근거 첫 문장'),
          _draft(source, '알려지지 않은 근거 둘째 문장'),
          _draft(source, '알려지지 않은 근거 셋째 문장'),
        ],
        isAuthorized: () => true,
      );
      expect(report.retrievalCount, lessThanOrEqualTo(3));
      expect(report.status, KnowledgeAnswerGrounding.withheld);
      expect(report.acceptedText, isEmpty);
      expect(
        report.reviews.first.status,
        KnowledgeClaimGrounding.missingEvidence,
      );
    },
  );

  test(
    'stale hash/revision is invalid, never auto-reassigned after retry',
    () async {
      final before = _source('wiki-1', '인증은 추가 승인 후 가능하다.');
      final updated = _source('wiki-1', before.text, revision: 'r2');
      await engine.replace(_corpus([updated]));
      final report = await KnowledgeAnswerGuard.verify(
        engine: engine,
        question: '인증',
        claims: [_draft(before, '추가 승인 후 가능하다.')],
        isAuthorized: () => true,
      );
      expect(report.status, KnowledgeAnswerGrounding.withheld);
      expect(report.acceptedText, isEmpty);
      expect(
        report.reviews.single.status,
        KnowledgeClaimGrounding.invalidEvidence,
      );
      expect(report.retrievalCount, 1);
    },
  );

  test(
    'newer source between asynchronous reads cannot approve stale quote',
    () async {
      final original = _source('wiki-1', '인증은 승인되어 있다.');
      await engine.replace(_corpus([original]));
      final pending = KnowledgeAnswerGuard.verify(
        engine: engine,
        question: '인증',
        claims: [_draft(original, '인증은 승인되어 있다.')],
        isAuthorized: () => true,
        maxRetrievals: 2,
      );
      await engine.replace(
        _corpus([_source('wiki-1', '인증이 철회되었다.', revision: 'r2')]),
      );
      final report = await pending;
      expect(report.status, KnowledgeAnswerGrounding.withheld);
      expect(report.acceptedText, isEmpty);
    },
  );

  test('logout, scope loss and invalid budgets fail closed', () async {
    final source = _source('wiki-1', '인증 정책을 설명한다.');
    await engine.replace(_corpus([source]));
    final claim = _draft(source, '인증 정책을 설명한다.');
    await expectLater(
      KnowledgeAnswerGuard.verify(
        engine: engine,
        question: '인증',
        claims: [claim],
        isAuthorized: () => false,
      ),
      throwsStateError,
    );
    await expectLater(
      KnowledgeAnswerGuard.verify(
        engine: engine,
        question: '인증',
        claims: [claim],
        maxRetrievals: 4,
        isAuthorized: () => true,
      ),
      throwsArgumentError,
    );
    await expectLater(
      KnowledgeAnswerGuard.verify(
        engine: engine,
        question: '인증',
        claims: List.filled(9, claim),
        isAuthorized: () => true,
      ),
      throwsArgumentError,
    );
    engine.clear();
    await expectLater(
      KnowledgeAnswerGuard.verify(
        engine: engine,
        question: '인증',
        claims: [claim],
        isAuthorized: () => true,
      ),
      throwsStateError,
    );
  });

  test('source ref cannot omit SHA or use foreign IDs', () {
    expect(
      () => KnowledgeAnswerSourceRef(
        key: const KnowledgeNodeKey('wiki', 'ref'),
        revision: 'r1',
        sha256: 'unverified',
      ),
      throwsArgumentError,
    );
    expect(
      () => KnowledgeAnswerDraftClaim(
        statement: '  ',
        source: KnowledgeAnswerSourceRef(
          key: const KnowledgeNodeKey('wiki', 'ref'),
          revision: 'r1',
          sha256: KnowledgeSourceManifest.hashText('test'),
        ),
      ),
      throwsArgumentError,
    );
  });
}
