import 'knowledge_context.dart';
import 'knowledge_graph.dart';
import 'knowledge_source_manifest.dart';

/// A successful result proves *literal provenance*, not the truth of a source
/// or the logical validity of a paraphrase. Never use this as an ontology or
/// semantic entailment engine.
enum KnowledgeClaimGrounding {
  verifiedQuote,
  needsSemanticReview,
  missingEvidence,
  invalidEvidence,
}

enum KnowledgeAnswerGrounding { verifiedQuotes, partial, withheld }

/// A candidate assertion and indices into one previously retrieved context
/// packet. The candidate does not own or mutate its cited documents.
final class KnowledgeClaimCandidate {
  KnowledgeClaimCandidate({
    required this.statement,
    required Iterable<int> evidenceIndices,
  }) : evidenceIndices = List<int>.unmodifiable(evidenceIndices) {
    if (statement.trim().isEmpty ||
        statement.length > 1024 ||
        this.evidenceIndices.length > 10 ||
        this.evidenceIndices.toSet().length != this.evidenceIndices.length ||
        this.evidenceIndices.any((index) => index < 0)) {
      throw ArgumentError('Invalid grounding claim or citation indices');
    }
  }

  final String statement;
  final List<int> evidenceIndices;
}

final class KnowledgeClaimAssessment {
  KnowledgeClaimAssessment({
    required this.status,
    required Iterable<int> verifiedEvidenceIndices,
  }) : verifiedEvidenceIndices = List<int>.unmodifiable(
         verifiedEvidenceIndices,
       );

  final KnowledgeClaimGrounding status;

  /// Only citations verified against the CURRENT canonical source, not just
  /// the stale packet or a model-provided source ID.
  final List<int> verifiedEvidenceIndices;
}

final class KnowledgeGroundingReport {
  KnowledgeGroundingReport(Iterable<KnowledgeClaimAssessment> assessments)
    : assessments = List<KnowledgeClaimAssessment>.unmodifiable(assessments) {
    if (this.assessments.isEmpty) {
      throw ArgumentError('Grounding report cannot be empty');
    }
  }

  final List<KnowledgeClaimAssessment> assessments;

  KnowledgeAnswerGrounding get status {
    final valid = assessments
        .where((entry) => entry.status == KnowledgeClaimGrounding.verifiedQuote)
        .length;
    if (valid == assessments.length) {
      return KnowledgeAnswerGrounding.verifiedQuotes;
    }
    return valid == 0
        ? KnowledgeAnswerGrounding.withheld
        : KnowledgeAnswerGrounding.partial;
  }
}

/// Read-only gate over the authorized, CURRENT canonical source snapshot.
///
/// Stage 1 (grounding): every provided citation must match its exact owner,
/// workspace, ID/type, revision, SHA-256, metadata, raw range and excerpt.
/// Stage 2 (claim verification): every cited excerpt must contain the *exact*
/// asserted quote. Paraphrases/inferences require a separately authorized
/// semantic reviewer; lexical overlap must not be promoted to a fact.
abstract final class KnowledgeGroundingGate {
  static KnowledgeGroundingReport verify({
    required String ownerKey,
    required String workspaceId,
    required Iterable<KnowledgeContextDocument> currentSources,
    required KnowledgeContextResponse evidence,
    required List<KnowledgeClaimCandidate> claims,
  }) {
    if (ownerKey.isEmpty ||
        workspaceId.isEmpty ||
        claims.isEmpty ||
        claims.length > 20 ||
        evidence.hits.length > 50) {
      throw ArgumentError('Invalid grounding scope or evidence budget');
    }
    final canonical = <KnowledgeNodeKey, KnowledgeContextDocument>{};
    for (final document in currentSources) {
      if (document.manifest.ownerKey != ownerKey ||
          document.manifest.workspaceId != workspaceId ||
          canonical.containsKey(document.key)) {
        throw StateError('Invalid canonical grounding snapshot');
      }
      canonical[document.key] = document;
    }

    final validity = <int, bool>{};
    bool isCurrent(int index) => validity.putIfAbsent(index, () {
      if (index >= evidence.hits.length) return false;
      final hit = evidence.hits[index];
      final document = canonical[hit.key];
      if (document == null ||
          hit.ownerKey != ownerKey ||
          hit.workspaceId != workspaceId) {
        return false;
      }
      final manifest = document.manifest;
      return hit.key.kind == manifest.effectiveTypeId &&
          hit.key.sourceId == manifest.sourceId &&
          hit.title == document.title &&
          hit.revision == manifest.revision &&
          hit.schemaVersion == manifest.schemaVersion &&
          hit.origin == manifest.origin &&
          hit.license == manifest.license &&
          hit.contentHash == manifest.contentHash &&
          KnowledgeSourceManifest.hashText(document.text) ==
              manifest.contentHash &&
          hit.start >= 0 &&
          hit.end > hit.start &&
          hit.end <= document.text.length &&
          document.text.substring(hit.start, hit.end) == hit.excerpt;
    });

    return KnowledgeGroundingReport([
      for (final claim in claims)
        if (claim.evidenceIndices.isEmpty)
          KnowledgeClaimAssessment(
            status: KnowledgeClaimGrounding.missingEvidence,
            verifiedEvidenceIndices: const [],
          )
        else
          _assessClaim(claim, evidence.hits, isCurrent),
    ]);
  }

  static KnowledgeClaimAssessment _assessClaim(
    KnowledgeClaimCandidate claim,
    List<KnowledgeContextHit> hits,
    bool Function(int) isCurrent,
  ) {
    if (claim.evidenceIndices.any((index) => !isCurrent(index))) {
      // Reject the WHOLE claim if even one citation is stale or forged;
      // an unrelated valid citation must not launder an invalid one.
      return KnowledgeClaimAssessment(
        status: KnowledgeClaimGrounding.invalidEvidence,
        verifiedEvidenceIndices: const [],
      );
    }
    if (!claim.evidenceIndices.every(
      (index) => hits[index].excerpt.contains(claim.statement),
    )) {
      return KnowledgeClaimAssessment(
        status: KnowledgeClaimGrounding.needsSemanticReview,
        verifiedEvidenceIndices: const [],
      );
    }
    return KnowledgeClaimAssessment(
      status: KnowledgeClaimGrounding.verifiedQuote,
      verifiedEvidenceIndices: claim.evidenceIndices,
    );
  }
}
