import 'dart:convert';

import 'knowledge_context.dart';
import 'knowledge_corpus.dart';
import 'knowledge_evidence.dart';
import 'knowledge_graph.dart';
import 'knowledge_graph_mobile.dart';
import 'knowledge_grounding.dart';
import 'knowledge_incremental.dart';
import 'knowledge_source_manifest.dart';

/// Private, opt-in orchestrator for one authenticated owner and workspace.
///
/// It is an ephemeral projection of the canonical source store, not another
/// ledger. No scripts, embeddings, network calls, or file writes occur here.
///
/// Extension points:
///   KnowledgeCanonicalText adapters -> KnowledgeCorpusSnapshot
///   KnowledgeIncrementalIndex (hash/revision/schema)
///   MobileKnowledgeGraphSession (Dart adjacency or isolate-built CSR)
///   KnowledgeContextSource (lexical today; FTS/hybrid adapter later)
///   KnowledgeEvidenceStore (explicitly approved assertions only)
final class LocalKnowledgeEngine {
  LocalKnowledgeEngine({
    required this.ownerKey,
    required this.workspaceId,
    this.csrNodeThreshold = 256,
  }) {
    if (ownerKey.isEmpty || workspaceId.isEmpty || csrNodeThreshold < 1) {
      throw ArgumentError('Invalid knowledge engine scope');
    }
    _index = KnowledgeIncrementalIndex(
      ownerKey: ownerKey,
      workspaceId: workspaceId,
    );
    _evidence = KnowledgeEvidenceStore(
      ownerKey: ownerKey,
      workspaceId: workspaceId,
    );
  }

  final String ownerKey;
  final String workspaceId;
  final int csrNodeThreshold;
  late KnowledgeIncrementalIndex _index;
  late KnowledgeEvidenceStore _evidence;
  MobileKnowledgeGraphSession? _graph;
  List<KnowledgeContextDocument> _documents = const [];
  bool _closed = false;
  int _generation = 0;
  int _graphBuildCount = 0;
  String? _edgeSignature;

  bool get isReady => !_closed && _graph?.isReady == true;
  bool get isClosed => _closed;
  int get sourceCount => _documents.length;
  int get indexGeneration => _index.generation;
  bool get usesCsr => isReady && _graph!.usesCsr;
  int get graphBuildCount => _graphBuildCount;

  List<KnowledgeEvidenceFact> get approvedFacts => _evidence.approvedFacts;

  /// Install a complete, already authorized source snapshot.
  ///
  /// A new graph is built separately and published as one unit only after
  /// validation. The previous graph remains available during preparation.
  /// A sign-out/clear or newer rebuild fences any late asynchronous result.
  ///
  /// Null means superseded/cancelled, not a successful write.
  Future<KnowledgeChangePlan?> replace(
    KnowledgeCorpusSnapshot corpus, {
    Iterable<KnowledgeEvidenceFact> facts = const [],
  }) async {
    if (_closed) throw StateError('Knowledge engine is closed');
    if (corpus.ownerKey != ownerKey || corpus.workspaceId != workspaceId) {
      throw ArgumentError('Cannot import a foreign knowledge scope');
    }
    final ticket = ++_generation;
    final factList = facts.toList(growable: false);
    final plan = _index.plan(corpus.inputs);
    final preview = KnowledgeEvidenceStore(
      ownerKey: ownerKey,
      workspaceId: workspaceId,
    );
    preview.rebuild(
      sources: corpus.documents.map((document) => document.manifest),
      facts: factList,
    );
    final edgeSignature = _fingerprintEdges(corpus.edges);
    if (isReady &&
        plan.changed.isEmpty &&
        plan.deleted.isEmpty &&
        edgeSignature == _edgeSignature) {
      // Graft-style content hash reuse: a no-change snapshot must not
      // rebuild the same CSR arrays. Refresh only lightweight context and
      // evidence, which may include newly approved facts or a changed title.
      _evidence.rebuild(
        sources: corpus.documents.map((document) => document.manifest),
        facts: factList,
      );
      _index.apply(plan);
      _documents = corpus.documents;
      return plan;
    }
    final next = MobileKnowledgeGraphSession(
      ownerKey: ownerKey,
      workspaceId: workspaceId,
      csrNodeThreshold: csrNodeThreshold,
    );
    try {
      final ok = await next.replaceSnapshot(
        nodes: corpus.nodes,
        edges: corpus.edges,
      );
      if (!ok || _closed || ticket != _generation) {
        next.close();
        return null;
      }
      // No await between these commits. Every operation has already been
      // validated on immutable snapshot data and a throw cannot expose a
      // partial graph.
      _evidence.rebuild(
        sources: corpus.documents.map((document) => document.manifest),
        facts: factList,
      );
      _index.apply(plan);
      final previous = _graph;
      _graph = next;
      _documents = corpus.documents;
      _edgeSignature = edgeSignature;
      _graphBuildCount++;
      previous?.close();
      return plan;
    } catch (_) {
      next.close();
      rethrow;
    }
  }

  void approveFact(String id) {
    if (!isReady) throw StateError('No current knowledge corpus');
    _evidence.approve(id);
  }

  /// Returns exact source excerpts and optionally explicit nearby links.
  /// Does not infer or execute any instructions from the sources.
  Future<KnowledgeContextResponse> retrieve(KnowledgeContextQuery query) async {
    if (query.ownerKey != ownerKey || query.workspaceId != workspaceId) {
      throw ArgumentError('Cannot read another knowledge workspace');
    }
    if (!isReady) {
      return KnowledgeContextResponse(
        hits: const [],
        usedExcerptChars: 0,
        truncated: false,
      );
    }
    final ticket = _generation;
    final result = await KnowledgeContextRetriever(
      source: InMemoryKnowledgeContextSource(_documents),
      graph: _graph,
      isAuthorized: () => !_closed && ticket == _generation,
    ).retrieve(query);
    if (_closed || ticket != _generation) {
      return KnowledgeContextResponse(
        hits: const [],
        usedExcerptChars: 0,
        truncated: false,
      );
    }
    return result;
  }

  /// Resolve a user-selected Wiki document from the current canonical index.
  /// A saved Skill stores only the source ID, never a second copy of the
  /// Markdown. Every invocation rereads the current owner/workspace snapshot;
  /// deleted or foreign documents cannot fall back to unrelated search hits.
  Future<KnowledgeContextResponse> retrieveWikiDocument({
    required String sourceId,
    required String question,
    int maxExcerptChars = 1800,
  }) async {
    if (sourceId.isEmpty ||
        sourceId.length > 512 ||
        question.trim().isEmpty ||
        question.length > 256 ||
        maxExcerptChars < 1 ||
        maxExcerptChars > 4096) {
      throw ArgumentError('Invalid Wiki Skill source or query');
    }
    KnowledgeContextResponse empty() => KnowledgeContextResponse(
      hits: const [],
      usedExcerptChars: 0,
      truncated: false,
    );
    if (!isReady) return empty();
    final ticket = _generation;
    final lookup = InMemoryKnowledgeContextSource(_documents);
    final sources = await lookup.lookup(
      ownerKey: ownerKey,
      workspaceId: workspaceId,
      keys: [KnowledgeNodeKey('wiki', sourceId)],
    );
    if (_closed || ticket != _generation || sources.isEmpty) return empty();
    final source = sources.single;
    // Prefer an excerpt relevant to the user's question, but retain the
    // selected source as the only possible evidence even for a novel query.
    final scoped =
        await KnowledgeContextRetriever(
          source: InMemoryKnowledgeContextSource([source]),
          isAuthorized: () => !_closed && ticket == _generation,
        ).retrieve(
          KnowledgeContextQuery(
            ownerKey: ownerKey,
            workspaceId: workspaceId,
            question: question,
            maxSources: 1,
            maxRelatedNodes: 0,
            maxExcerptChars: maxExcerptChars,
            maxTotalExcerptChars: maxExcerptChars,
          ),
        );
    if (_closed || ticket != _generation) return empty();
    if (scoped.hits.isNotEmpty) return scoped;

    // An unrelated question still retrieves the linked Skill instructions,
    // never an unrelated document. Keep UTF-16 citation boundaries intact.
    var end = source.text.length.clamp(0, maxExcerptChars);
    if (end > 0 &&
        end < source.text.length &&
        source.text.codeUnitAt(end - 1) >= 0xD800 &&
        source.text.codeUnitAt(end - 1) <= 0xDBFF) {
      end--;
    }
    final excerpt = source.text.substring(0, end);
    return KnowledgeContextResponse(
      hits: [
        KnowledgeContextHit(
          ownerKey: ownerKey,
          workspaceId: workspaceId,
          schemaVersion: source.manifest.schemaVersion,
          origin: source.manifest.origin,
          license: source.manifest.license,
          key: source.key,
          title: source.title,
          revision: source.manifest.revision,
          contentHash: source.manifest.contentHash,
          excerpt: excerpt,
          start: 0,
          end: end,
          score: 0,
          graphRelated: false,
        ),
      ],
      usedExcerptChars: excerpt.length,
      truncated: end < source.text.length,
    );
  }

  /// Validate a model-supplied claim list against the current scoped corpus.
  /// No answer, source approval, or document is persisted by this check.
  /// Exact quote support is NOT evidence of external factual truth.
  KnowledgeGroundingReport verifyClaims({
    required KnowledgeContextResponse evidence,
    required List<KnowledgeClaimCandidate> claims,
  }) {
    if (!isReady) throw StateError('No current authorized knowledge corpus');
    return KnowledgeGroundingGate.verify(
      ownerKey: ownerKey,
      workspaceId: workspaceId,
      currentSources: _documents,
      evidence: evidence,
      claims: claims,
    );
  }

  /// Release all derived source text, graph references and approved facts.
  /// Call on logout, account/workspace switch and UI provider disposal.
  void clear() {
    _generation++;
    _graph?.close();
    _graph = null;
    _documents = const [];
    _edgeSignature = null;
    _graphBuildCount = 0;
    _index = KnowledgeIncrementalIndex(
      ownerKey: ownerKey,
      workspaceId: workspaceId,
    );
    _evidence = KnowledgeEvidenceStore(
      ownerKey: ownerKey,
      workspaceId: workspaceId,
    );
  }

  void close() {
    if (_closed) return;
    _closed = true;
    clear();
  }

  static String _fingerprintEdges(List<KnowledgeEdge> edges) {
    final buffer = StringBuffer();
    for (final edge in edges) {
      buffer.writeln(
        jsonEncode([
          edge.source.kind,
          edge.source.sourceId,
          edge.target.kind,
          edge.target.sourceId,
          edge.relation,
        ]),
      );
    }
    return KnowledgeSourceManifest.hashText(buffer.toString());
  }
}
