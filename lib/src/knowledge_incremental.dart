import 'dart:collection';

import 'knowledge_source_manifest.dart';

/// Canonical adapters supply the complete, deterministic content used for SHA.
/// No knowledge extraction, filesystem access or inferred source IDs occur here.
abstract interface class KnowledgeContentSource {
  KnowledgeSourceManifest get manifest;
  String get canonicalContent;
}

final class KnowledgeSourceInput implements KnowledgeContentSource {
  const KnowledgeSourceInput(this.manifest, this.canonicalContent);
  @override
  final KnowledgeSourceManifest manifest;
  @override
  final String canonicalContent;
}

/// A revision binds source identity, revision token, and exact content digest.
final class KnowledgeSourceRevision {
  const KnowledgeSourceRevision(this.manifest);
  final KnowledgeSourceManifest manifest;
  String get sourceId => manifest.sourceId;
  String get revision => manifest.revision;
  String get contentHash => manifest.contentHash;
}

final class KnowledgeChangePlan {
  KnowledgeChangePlan._({
    required this.indexIdentity,
    required this.ownerKey,
    required this.workspaceId,
    required this.baseGeneration,
    required Map<String, KnowledgeSourceManifest> next,
    required Iterable<String> changed,
    required Iterable<String> unchanged,
    required Iterable<String> deleted,
  }) : next = UnmodifiableMapView(next),
       changed = List.unmodifiable(changed),
       unchanged = List.unmodifiable(unchanged),
       deleted = List.unmodifiable(deleted);

  final String ownerKey;
  final Object indexIdentity;
  final String workspaceId;
  final int baseGeneration;
  final Map<String, KnowledgeSourceManifest> next;
  final List<String> changed;
  final List<String> unchanged;
  final List<String> deleted;
}

/// Transactional in-memory projection. Every plan is a *complete* source list.
/// Missing sources are removed. A failed validation leaves the old snapshot.
final class KnowledgeIncrementalIndex {
  KnowledgeIncrementalIndex({
    required this.ownerKey,
    required this.workspaceId,
  }) {
    if (ownerKey.isEmpty || workspaceId.isEmpty) {
      throw ArgumentError('A knowledge index requires a scope');
    }
  }

  final String ownerKey;
  final String workspaceId;
  Map<String, KnowledgeSourceManifest> _sources = {};
  final Object _identity = Object();
  int _generation = 0;
  int get generation => _generation;
  Map<String, KnowledgeSourceManifest> get snapshot =>
      UnmodifiableMapView(_sources);

  KnowledgeChangePlan plan(Iterable<KnowledgeContentSource> contents) {
    final next = <String, KnowledgeSourceManifest>{};
    for (final source in contents) {
      final m = source.manifest;
      if (m.ownerKey != ownerKey || m.workspaceId != workspaceId) {
        throw ArgumentError('Source crosses knowledge scope');
      }
      if (KnowledgeSourceManifest.hashText(source.canonicalContent) !=
          m.contentHash) {
        throw StateError(
          'Canonical source content hash mismatch: ${m.sourceId}',
        );
      }
      if (next.containsKey(m.sourceId)) {
        throw ArgumentError('Duplicate source identity: ${m.sourceId}');
      }
      next[m.sourceId] = m;
    }
    final changed = <String>[];
    final unchanged = <String>[];
    for (final entry in next.entries) {
      final old = _sources[entry.key];
      // Revision is part of immutable identity even if the bytes are identical.
      if (old != null &&
          old.revision == entry.value.revision &&
          old.contentHash == entry.value.contentHash &&
          old.schemaVersion == entry.value.schemaVersion &&
          old.origin == entry.value.origin &&
          old.license == entry.value.license &&
          old.kind == entry.value.kind &&
          old.typeId == entry.value.typeId) {
        unchanged.add(entry.key);
      } else {
        changed.add(entry.key);
      }
    }
    final deleted = _sources.keys.where((id) => !next.containsKey(id)).toList();
    changed.sort();
    unchanged.sort();
    deleted.sort();
    return KnowledgeChangePlan._(
      indexIdentity: _identity,
      ownerKey: ownerKey,
      workspaceId: workspaceId,
      baseGeneration: _generation,
      next: next,
      changed: changed,
      unchanged: unchanged,
      deleted: deleted,
    );
  }

  /// Reject plans calculated against a different state to avoid lost updates.
  void apply(KnowledgeChangePlan plan) {
    if (!identical(plan.indexIdentity, _identity) ||
        plan.ownerKey != ownerKey ||
        plan.workspaceId != workspaceId ||
        plan.baseGeneration != _generation) {
      throw StateError('Stale or cross-scope knowledge plan');
    }
    _sources = Map.of(plan.next);
    _generation++;
  }

  KnowledgeChangePlan rebuild(Iterable<KnowledgeContentSource> contents) {
    final next = plan(contents);
    apply(next);
    return next;
  }
}
