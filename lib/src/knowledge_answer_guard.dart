import 'knowledge_context.dart';
import 'knowledge_engine.dart';
import 'knowledge_graph.dart';
import 'knowledge_grounding.dart';

/// Provenance from a retrieved source, NOT a model-generated citation index.
/// The caller must retain these exact values alongside each generated quote.
final class KnowledgeAnswerSourceRef {
  KnowledgeAnswerSourceRef({
    required this.key,
    required this.revision,
    required this.sha256,
  }) {
    if (key.kind.isEmpty ||
        key.kind.length > 64 ||
        key.sourceId.trim().isEmpty ||
        key.sourceId.length > 512 ||
        revision.trim().isEmpty ||
        revision.length > 256 ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(sha256)) {
      throw ArgumentError('A claim requires an exact source revision and hash');
    }
  }

  final KnowledgeNodeKey key;
  final String revision;
  final String sha256;

  factory KnowledgeAnswerSourceRef.fromHit(KnowledgeContextHit hit) =>
      KnowledgeAnswerSourceRef(
        key: hit.key,
        revision: hit.revision,
        sha256: hit.contentHash,
      );
}

/// One factual line emitted by a generator. Never pass an unchecked narrative
/// body: a UI may only render [KnowledgeAnswerReview.acceptedText] as verified.
final class KnowledgeAnswerDraftClaim {
  KnowledgeAnswerDraftClaim({required this.statement, required this.source}) {
    if (statement.trim().isEmpty || statement.length > 1024) {
      throw ArgumentError('Invalid answer claim length');
    }
  }

  final String statement;
  final KnowledgeAnswerSourceRef source;
}

/// Verified UTF-16 source offsets, as used by the current Dart Wiki corpus.
final class KnowledgeAnswerCitation {
  const KnowledgeAnswerCitation({
    required this.source,
    required this.start,
    required this.end,
  });

  final KnowledgeAnswerSourceRef source;
  final int start;
  final int end;
}

final class KnowledgeAnswerClaimReview {
  const KnowledgeAnswerClaimReview({required this.status, this.citation});

  final KnowledgeClaimGrounding status;
  final KnowledgeAnswerCitation? citation;
}

final class KnowledgeAnswerReview {
  KnowledgeAnswerReview({
    required List<KnowledgeAnswerDraftClaim> claims,
    required List<KnowledgeAnswerClaimReview> reviews,
    required this.retrievalCount,
  }) : claims = List.unmodifiable(claims),
       reviews = List.unmodifiable(reviews) {
    if (claims.isEmpty ||
        claims.length != reviews.length ||
        retrievalCount < 1) {
      throw ArgumentError('Invalid answer verification receipt');
    }
  }

  final List<KnowledgeAnswerDraftClaim> claims;
  final List<KnowledgeAnswerClaimReview> reviews;
  final int retrievalCount;

  /// Literal matching NEVER certifies semantics or resolves contradictory
  /// documents. The server-side semantic/conflict reviewer is not installed.
  String get semanticVerification => 'not_available';
  String get conflictVerification => 'not_checked';

  KnowledgeAnswerGrounding get status {
    final accepted = reviews
        .where((entry) => entry.status == KnowledgeClaimGrounding.verifiedQuote)
        .length;
    if (accepted == reviews.length) {
      return KnowledgeAnswerGrounding.verifiedQuotes;
    }
    return accepted == 0
        ? KnowledgeAnswerGrounding.withheld
        : KnowledgeAnswerGrounding.partial;
  }

  /// Never export incomplete generated prose as an accepted answer. Partial
  /// receipts expose per-claim diagnostics only, for review/rewrite.
  String get acceptedText => status == KnowledgeAnswerGrounding.verifiedQuotes
      ? claims.map((claim) => claim.statement).join('\n')
      : '';
}

/// Bounded, read-only answer validator over the already existing Wiki engine.
///
/// Retrieval strategy: one query for the request and up to two distinct
/// targeted quote queries. All attempts share ONE global search budget, not
/// N retries per generated sentence. No LLM retry, DB write or local ontology
/// inference. Missing, stale, paraphrased or contradictory *semantics* never
/// become verified factual claims by searching for similar words.
abstract final class KnowledgeAnswerGuard {
  static Future<KnowledgeAnswerReview> verify({
    required LocalKnowledgeEngine engine,
    required String question,
    required List<KnowledgeAnswerDraftClaim> claims,
    required bool Function() isAuthorized,
    int maxRetrievals = 3,
  }) async {
    if (question.trim().isEmpty ||
        question.length > 256 ||
        claims.isEmpty ||
        claims.length > 8 ||
        maxRetrievals < 1 ||
        maxRetrievals > 3) {
      throw ArgumentError('Invalid answer request or retrieval budget');
    }

    void assertAuthorized() {
      if (!isAuthorized() || !engine.isReady || engine.isClosed) {
        throw StateError('Knowledge answer authorization changed');
      }
    }

    final packets = <KnowledgeContextResponse>[];
    final attempted = <String>{};
    Future<void> retrieve(String query) async {
      assertAuthorized();
      attempted.add(query);
      final packet = await engine.retrieve(
        KnowledgeContextQuery(
          ownerKey: engine.ownerKey,
          workspaceId: engine.workspaceId,
          question: query,
          maxSources: 8,
          maxCandidates: 128,
          maxExcerptChars: 1280,
          maxTotalExcerptChars: 8192,
          maxRelatedNodes: 0,
        ),
      );
      assertAuthorized();
      packets.add(packet);
    }

    await retrieve(question);
    // Retry only missing/trimmed literal quotations. A stale revision/hash is
    // never "repaired" by silently assigning a newer source to the claim.
    while (packets.length < maxRetrievals) {
      final remaining = <KnowledgeAnswerDraftClaim>[];
      for (final claim in claims) {
        final status = _evaluate(engine, packets, claim).status;
        if (status != KnowledgeClaimGrounding.verifiedQuote &&
            status != KnowledgeClaimGrounding.invalidEvidence) {
          remaining.add(claim);
        }
      }
      String? nextQuery;
      for (final claim in remaining) {
        final query = claim.statement
            .substring(0, claim.statement.length.clamp(0, 256))
            .trim();
        if (query.isNotEmpty && !attempted.contains(query)) {
          nextQuery = query;
          break;
        }
      }
      if (nextQuery == null) break;
      await retrieve(nextQuery);
    }

    // A source may have changed between awaits. Validate ALL claims again
    // against the current engine in one synchronous, post-retrieval pass.
    assertAuthorized();
    final reviews = [
      for (final claim in claims) _evaluate(engine, packets, claim),
    ];
    assertAuthorized();
    return KnowledgeAnswerReview(
      claims: claims,
      reviews: reviews,
      retrievalCount: packets.length,
    );
  }

  static KnowledgeAnswerClaimReview _evaluate(
    LocalKnowledgeEngine engine,
    List<KnowledgeContextResponse> packets,
    KnowledgeAnswerDraftClaim claim,
  ) {
    var foundSource = false;
    var staleSource = false;
    KnowledgeAnswerCitation? verified;
    for (final packet in packets) {
      for (var i = 0; i < packet.hits.length; i++) {
        final hit = packet.hits[i];
        if (hit.key != claim.source.key) continue;
        foundSource = true;
        if (hit.revision != claim.source.revision ||
            hit.contentHash != claim.source.sha256) {
          staleSource = true;
          continue;
        }
        final quoteOffset = hit.excerpt.indexOf(claim.statement);
        if (quoteOffset < 0) continue;
        final assessment = engine
            .verifyClaims(
              evidence: packet,
              claims: [
                KnowledgeClaimCandidate(
                  statement: claim.statement,
                  evidenceIndices: [i],
                ),
              ],
            )
            .assessments
            .single;
        if (assessment.status == KnowledgeClaimGrounding.invalidEvidence) {
          staleSource = true;
        } else if (assessment.status == KnowledgeClaimGrounding.verifiedQuote) {
          verified = KnowledgeAnswerCitation(
            source: claim.source,
            start: hit.start + quoteOffset,
            end: hit.start + quoteOffset + claim.statement.length,
          );
        }
      }
    }
    // An obsolete packet cannot be rescued by another ambiguous citation.
    if (staleSource) {
      return const KnowledgeAnswerClaimReview(
        status: KnowledgeClaimGrounding.invalidEvidence,
      );
    }
    if (verified != null) {
      return KnowledgeAnswerClaimReview(
        status: KnowledgeClaimGrounding.verifiedQuote,
        citation: verified,
      );
    }
    return KnowledgeAnswerClaimReview(
      status: foundSource
          ? KnowledgeClaimGrounding.needsSemanticReview
          : KnowledgeClaimGrounding.missingEvidence,
    );
  }
}
