import 'dart:collection';

import 'knowledge_source_manifest.dart';

enum KnowledgeEvidenceStatus { pending, approved, withdrawn }

/// Typed assertion with immutable evidence reference. Values are opaque; the
/// caller is responsible for schema validation and canonical data resolution.
final class KnowledgeEvidenceFact {
  KnowledgeEvidenceFact({
    required this.id,
    required this.type,
    required this.assertion,
  }) {
    if (id.trim().isEmpty || type.trim().isEmpty) {
      throw ArgumentError('Evidence fact requires an ID and type');
    }
  }

  final String id;
  final String type;
  final KnowledgeAssertion assertion;
}

final class KnowledgeEvidenceRecord {
  const KnowledgeEvidenceRecord(this.fact, this.status);
  final KnowledgeEvidenceFact fact;
  final KnowledgeEvidenceStatus status;
}

/// Scoped in-memory evidence projection. Never promotes extraction to approval.
/// An approved fact is withdrawn when its exact evidence revision disappears.
final class KnowledgeEvidenceStore {
  KnowledgeEvidenceStore({required this.ownerKey, required this.workspaceId}) {
    if (ownerKey.isEmpty || workspaceId.isEmpty) {
      throw ArgumentError('Evidence store requires a scope');
    }
  }

  final String ownerKey;
  final String workspaceId;
  Map<String, KnowledgeSourceManifest> _sources = {};
  Map<String, KnowledgeEvidenceRecord> _records = {};

  Map<String, KnowledgeEvidenceRecord> get snapshot =>
      UnmodifiableMapView(_records);

  bool _validEvidence(
    KnowledgeAssertion a,
    Map<String, KnowledgeSourceManifest> sources,
  ) {
    final source = sources[a.evidenceSourceId];
    return source != null &&
        source.ownerKey == ownerKey &&
        source.workspaceId == workspaceId &&
        source.revision == a.evidenceRevision &&
        source.contentHash == a.evidenceHash;
  }

  /// Entire source snapshot and fact set are validated before one commit.
  /// The same fact ID with different provenance loses prior approval.
  void rebuild({
    required Iterable<KnowledgeSourceManifest> sources,
    required Iterable<KnowledgeEvidenceFact> facts,
  }) {
    final nextSources = <String, KnowledgeSourceManifest>{};
    for (final source in sources) {
      if (source.ownerKey != ownerKey ||
          source.workspaceId != workspaceId ||
          nextSources.containsKey(source.sourceId)) {
        throw ArgumentError(
          'Invalid, duplicate or cross-scope evidence source',
        );
      }
      nextSources[source.sourceId] = source;
    }
    final nextRecords = <String, KnowledgeEvidenceRecord>{};
    for (final fact in facts) {
      if (nextRecords.containsKey(fact.id)) {
        throw ArgumentError('Duplicate evidence fact ID');
      }
      final old = _records[fact.id];
      final a = fact.assertion;
      final previous = old?.fact.assertion;
      final oldSource = _sources[a.evidenceSourceId];
      final newSource = nextSources[a.evidenceSourceId];
      final sameSource =
          oldSource != null &&
          newSource != null &&
          !newSource.hasChangedFrom(oldSource);
      final same =
          old != null &&
          sameSource &&
          old.fact.type == fact.type &&
          previous!.subject == a.subject &&
          previous.predicate == a.predicate &&
          previous.object == a.object &&
          previous.evidenceSourceId == a.evidenceSourceId &&
          previous.evidenceRevision == a.evidenceRevision &&
          previous.evidenceHash == a.evidenceHash;
      final status = !_validEvidence(a, nextSources)
          ? KnowledgeEvidenceStatus.withdrawn
          : same && old.status == KnowledgeEvidenceStatus.approved
          ? KnowledgeEvidenceStatus.approved
          : KnowledgeEvidenceStatus.pending;
      nextRecords[fact.id] = KnowledgeEvidenceRecord(fact, status);
    }
    _sources = nextSources;
    _records = nextRecords;
  }

  void approve(String id) {
    final record = _records[id];
    if (record == null || !_validEvidence(record.fact.assertion, _sources)) {
      throw StateError('No current evidence to approve');
    }
    _records = Map.of(_records)
      ..[id] = KnowledgeEvidenceRecord(
        record.fact,
        KnowledgeEvidenceStatus.approved,
      );
  }

  /// Explicit revocation never leaves an approved assertion visible.
  void revokeSource(String sourceId) {
    _sources = Map.of(_sources)..remove(sourceId);
    _records = {
      for (final entry in _records.entries)
        entry.key: entry.value.fact.assertion.evidenceSourceId == sourceId
            ? KnowledgeEvidenceRecord(
                entry.value.fact,
                KnowledgeEvidenceStatus.withdrawn,
              )
            : entry.value,
    };
  }

  List<KnowledgeEvidenceFact> get approvedFacts => List.unmodifiable(
    _records.values
        .where(
          (r) =>
              r.status == KnowledgeEvidenceStatus.approved &&
              _validEvidence(r.fact.assertion, _sources),
        )
        .map((r) => r.fact),
  );
}
