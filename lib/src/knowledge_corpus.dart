import 'knowledge_context.dart';
import 'knowledge_graph.dart';
import 'knowledge_incremental.dart';
import 'knowledge_skillbook.dart';
import 'knowledge_source_manifest.dart';

/// Extension point for any canonical domain (Wiki, task, routine, code,
/// external imported documents). Adapters must emit an authorized snapshot
/// without mutating the original records or granting additional permissions.
abstract interface class KnowledgeSourceAdapter<T extends Object> {
  Iterable<KnowledgeCanonicalText> project({
    required String ownerKey,
    required String workspaceId,
    required Iterable<T> records,
  });
}

/// An explicit typed reference. It is not an automatically inferred fact.
final class KnowledgeSourceLink {
  KnowledgeSourceLink({
    required this.targetKind,
    this.targetTypeId,
    required this.targetId,
    required this.relation,
  }) {
    if (targetId.isEmpty ||
        relation.trim().isEmpty ||
        (targetTypeId != null &&
            !RegExp(r'^[a-z][a-z0-9_.-]{0,63}$').hasMatch(targetTypeId!))) {
      throw ArgumentError('Invalid typed source link');
    }
  }

  final KnowledgeSourceKind targetKind;
  final String? targetTypeId;
  String get effectiveTypeId => targetTypeId ?? targetKind.name;
  final String targetId;
  final String relation;
}

/// Adapter-neutral canonical source view. It holds original Strings by
/// reference for the duration of indexing and does not write them elsewhere.
final class KnowledgeCanonicalText {
  KnowledgeCanonicalText({
    required this.manifest,
    required this.title,
    required this.text,
    this.tags = const [],
    this.outgoing = const [],
  }) {
    if (title.isEmpty ||
        KnowledgeSourceManifest.hashText(text) != manifest.contentHash) {
      throw ArgumentError('Source content and revision disagree');
    }
  }

  final KnowledgeSourceManifest manifest;
  final String title;
  final String text;
  final List<String> tags;
  final List<KnowledgeSourceLink> outgoing;

  KnowledgeNodeKey get key =>
      KnowledgeNodeKey(manifest.effectiveTypeId, manifest.sourceId);
}

/// A complete, authorized workspace snapshot. Source IDs are unique within
/// this scope across ALL source kinds to keep the incremental planner and
/// evidence references unambiguous. A missing target is NOT a phantom node.
final class KnowledgeCorpusSnapshot {
  KnowledgeCorpusSnapshot({
    required this.ownerKey,
    required this.workspaceId,
    required Iterable<KnowledgeCanonicalText> sources,
  }) {
    if (ownerKey.isEmpty || workspaceId.isEmpty) {
      throw ArgumentError('Knowledge corpus requires an authorized scope');
    }
    final byId = <String, KnowledgeCanonicalText>{};
    final byKey = <KnowledgeNodeKey, KnowledgeCanonicalText>{};
    for (final source in sources) {
      final manifest = source.manifest;
      if (manifest.ownerKey != ownerKey ||
          manifest.workspaceId != workspaceId) {
        throw ArgumentError('Cross-scope source cannot join the corpus');
      }
      if (byId.containsKey(manifest.sourceId) ||
          byKey.containsKey(source.key)) {
        throw ArgumentError('Duplicate source identity across adapters');
      }
      byId[manifest.sourceId] = source;
      byKey[source.key] = source;
    }
    final ordered = byKey.values.toList()
      ..sort((a, b) => a.key.encoded.compareTo(b.key.encoded));
    documents = List.unmodifiable([
      for (final item in ordered)
        KnowledgeContextDocument(
          manifest: item.manifest,
          title: item.title,
          text: item.text,
          tags: List.unmodifiable(item.tags),
        ),
    ]);
    inputs = List.unmodifiable([
      for (final item in ordered)
        KnowledgeSourceInput(item.manifest, item.text),
    ]);
    final resolved = <KnowledgeEdge>{};
    for (final item in ordered) {
      for (final link in item.outgoing) {
        final target = KnowledgeNodeKey(link.effectiveTypeId, link.targetId);
        if (target == item.key || !byKey.containsKey(target)) continue;
        resolved.add(
          KnowledgeEdge(
            ownerKey: ownerKey,
            workspaceId: workspaceId,
            source: item.key,
            target: target,
            relation: link.relation,
          ),
        );
      }
    }
    edges = List.unmodifiable(
      resolved.toList()..sort((a, b) {
        final source = a.source.encoded.compareTo(b.source.encoded);
        if (source != 0) return source;
        final target = a.target.encoded.compareTo(b.target.encoded);
        return target != 0 ? target : a.relation.compareTo(b.relation);
      }),
    );
    nodes = List.unmodifiable([
      for (final item in ordered)
        KnowledgeNode(
          ownerKey: ownerKey,
          workspaceId: workspaceId,
          key: item.key,
          title: '',
          revision: item.manifest.revision,
        ),
    ]);
  }

  final String ownerKey;
  final String workspaceId;
  late final List<KnowledgeContextDocument> documents;
  late final List<KnowledgeSourceInput> inputs;
  late final List<KnowledgeNode> nodes;
  late final List<KnowledgeEdge> edges;
}

/// Imports a Skillbook as ordinary, non-executable knowledge sources.
///
/// Full SKILL.md/script/asset execution is intentionally outside this adapter.
/// Page bodies are evidence, not permissions or agent instructions.
abstract final class KnowledgeSkillbookSources {
  static List<KnowledgeCanonicalText> fromPackage({
    required String ownerKey,
    required String workspaceId,
    required KnowledgeSkillbookPackage package,
  }) {
    final pages = <String, String>{
      'SKILL.md': package.entryMarkdown,
      ...package.pages,
    };
    final orderedPaths = pages.keys.toList()..sort();
    final version = package.metadata['skillbook-version'] ?? '1';
    final namespace = package.metadata['skillbook-namespace'];
    if (namespace != null &&
        !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$').hasMatch(namespace)) {
      throw ArgumentError('Invalid Skillbook source namespace');
    }
    return List.unmodifiable([
      for (final path in orderedPaths)
        KnowledgeCanonicalText(
          manifest: KnowledgeSourceManifest(
            ownerKey: ownerKey,
            workspaceId: workspaceId,
            sourceId: _sourceId(package.name, path, namespace),
            kind: KnowledgeSourceKind.skill,
            revision: version,
            contentHash: KnowledgeSourceManifest.hashText(pages[path]!),
            license: package.license,
            origin: namespace == null
                ? 'skillbook:${package.name}/$path'
                : 'skillbook:$namespace/${package.name}/$path',
          ),
          title: path == 'SKILL.md' ? (package.title ?? package.name) : path,
          text: pages[path]!,
          tags: [
            package.kind.name,
            if (path == 'SKILL.md') ...package.tags,
            if (path == 'SKILL.md') ...package.keywords,
            for (final entry in package.pageTags.entries)
              if (entry.value.contains(path)) entry.key,
          ],
          outgoing: [
            for (final target in package.childrenOf(path))
              KnowledgeSourceLink(
                targetKind: KnowledgeSourceKind.skill,
                targetId: _sourceId(package.name, target, namespace),
                relation: 'references',
              ),
          ],
        ),
    ]);
  }

  static String _sourceId(String name, String path, String? namespace) =>
      namespace == null
      ? 'skillbook:$name/$path'
      : 'skillbook:$namespace/$name/$path';
}

/// Optional composable adapter when ingesting a list of independently
/// reviewed Skillbook packages alongside other canonical source adapters.
final class SkillbookKnowledgeSourceAdapter
    implements KnowledgeSourceAdapter<KnowledgeSkillbookPackage> {
  const SkillbookKnowledgeSourceAdapter();

  @override
  Iterable<KnowledgeCanonicalText> project({
    required String ownerKey,
    required String workspaceId,
    required Iterable<KnowledgeSkillbookPackage> records,
  }) sync* {
    for (final package in records) {
      yield* KnowledgeSkillbookSources.fromPackage(
        ownerKey: ownerKey,
        workspaceId: workspaceId,
        package: package,
      );
    }
  }
}
