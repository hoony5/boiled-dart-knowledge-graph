import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Provider-independent source identity and provenance for a derived graph.
/// A skill, a wiki page, and a code symbol use the same revision contract.
enum KnowledgeSourceKind { wiki, task, document, skill, code, external }

enum KnowledgePackageKind { reference, guide }

final class KnowledgeSourceManifest {
  KnowledgeSourceManifest({
    required this.ownerKey,
    required this.workspaceId,
    required this.sourceId,
    required this.kind,
    this.typeId,
    required this.revision,
    required this.contentHash,
    this.schemaVersion = 1,
    this.origin,
    this.license,
  }) {
    if (ownerKey.isEmpty ||
        workspaceId.isEmpty ||
        sourceId.isEmpty ||
        revision.isEmpty ||
        (typeId != null &&
            !RegExp(r'^[a-z][a-z0-9_.-]{0,63}$').hasMatch(typeId!)) ||
        schemaVersion < 1 ||
        (origin != null && origin!.length > 512) ||
        (license != null && license!.length > 128) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(contentHash)) {
      throw ArgumentError('Invalid knowledge source manifest');
    }
  }

  final String ownerKey;
  final String workspaceId;
  final String sourceId;
  final KnowledgeSourceKind kind;

  /// Open source-type extension point, e.g. `routine`, `roadmap`, `invoice`.
  /// Built-in kinds remain stable for existing Wiki/Skillbook consumers.
  final String? typeId;
  String get effectiveTypeId => typeId ?? kind.name;
  final String revision;
  final String contentHash;

  /// Bump when the same source bytes must be reinterpreted by a new adapter.
  final int schemaVersion;
  final String? origin;

  /// License identifier supplied by the adapter, never inferred from text.
  final String? license;

  static String hashText(String content) =>
      sha256.convert(utf8.encode(content)).toString();

  bool hasChangedFrom(KnowledgeSourceManifest previous) =>
      ownerKey != previous.ownerKey ||
      workspaceId != previous.workspaceId ||
      sourceId != previous.sourceId ||
      kind != previous.kind ||
      typeId != previous.typeId ||
      revision != previous.revision ||
      schemaVersion != previous.schemaVersion ||
      origin != previous.origin ||
      license != previous.license ||
      contentHash != previous.contentHash;
}

/// An assertion is distinct from its evidence. Extraction does not make it
/// true; the canonical evidence revision must still be checked on retrieval.
final class KnowledgeAssertion {
  KnowledgeAssertion({
    required this.subject,
    required this.predicate,
    required this.object,
    required this.evidenceSourceId,
    required this.evidenceRevision,
    required this.evidenceHash,
    this.approved = false,
  }) {
    if (subject.isEmpty ||
        predicate.isEmpty ||
        object.isEmpty ||
        evidenceSourceId.isEmpty ||
        evidenceRevision.isEmpty ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(evidenceHash)) {
      throw ArgumentError('An assertion requires exact evidence provenance');
    }
  }

  final String subject;
  final String predicate;
  final String object;
  final String evidenceSourceId;
  final String evidenceRevision;
  final String evidenceHash;
  final bool approved;
}
