import 'dart:isolate';

import 'knowledge_graph.dart';
import 'knowledge_graph_csr.dart';

/// An ephemeral mobile-first graph reader. No SQL file, vector index, or
/// background upload is created by this component.
///
/// Small graphs use package:directed_graph through [LocalKnowledgeGraph].
/// Larger read-heavy graphs use immutable compressed adjacency arrays (CSR),
/// assembled off the UI isolate to avoid long Dart build/layout frames.
///
/// Call [clear] on sign-out and workspace changes. Results contain source IDs
/// only and must be resolved against the canonical, authorized record store.
final class MobileKnowledgeGraphSession implements KnowledgeGraphTraversal {
  MobileKnowledgeGraphSession({
    required this.ownerKey,
    required this.workspaceId,
    this.csrNodeThreshold = 256,
    this.csrEdgeThreshold = 768,
    this.maxNodes = 50000,
    this.maxEdges = 250000,
  }) {
    if (ownerKey.isEmpty || workspaceId.isEmpty) {
      throw ArgumentError('Knowledge graph requires owner and workspace');
    }
    if (csrNodeThreshold < 1 ||
        csrEdgeThreshold < 1 ||
        maxNodes < 1 ||
        maxEdges < 0) {
      throw ArgumentError('Invalid mobile graph capacity or threshold');
    }
  }

  @override
  final String ownerKey;

  @override
  final String workspaceId;

  /// Configuration limits are safeguards, not a graph truncation policy.
  final int csrNodeThreshold;
  final int csrEdgeThreshold;
  final int maxNodes;
  final int maxEdges;

  KnowledgeGraphTraversal? _current;
  bool _building = false;
  bool _closed = false;
  bool _usesCsr = false;
  int _epoch = 0;

  bool get isReady => _current != null && !_closed;
  bool get isBuilding => _building;
  bool get usesCsr => isReady && _usesCsr;
  bool get isClosed => _closed;

  /// Replaces one immutable snapshot. No persistent database is touched.
  ///
  /// The outgoing input is intentionally reduced to IDs and relations:
  /// titles, Markdown, search text, user tags and metadata are NOT duplicated
  /// in the graph's long-lived memory or copied to the isolate.
  ///
  /// If two rebuilds overlap, only the most recent may publish a result.
  /// Invalid inputs and a failed build leave this reader empty (fail closed).
  Future<bool> replaceSnapshot({
    required Iterable<KnowledgeNode> nodes,
    required Iterable<KnowledgeEdge> edges,
  }) async {
    if (_closed) throw StateError('Mobile knowledge session has been closed');
    final ticket = ++_epoch;
    _current = null;
    _usesCsr = false;
    _building = true;
    try {
      final rawNodes = nodes.toList(growable: false);
      final rawEdges = edges.toList(growable: false);
      if (rawNodes.length > maxNodes || rawEdges.length > maxEdges) {
        throw StateError('Mobile graph exceeds its configured safety budget');
      }
      final owner = ownerKey;
      final workspace = workspaceId;
      final minimalNodes = <KnowledgeNode>[
        for (final node in rawNodes)
          if (node.ownerKey == owner && node.workspaceId == workspace)
            KnowledgeNode(
              ownerKey: owner,
              workspaceId: workspace,
              key: node.key,
              title: '',
              revision: '',
            )
          else
            throw ArgumentError('Foreign owner or workspace in node snapshot'),
      ];
      final minimalEdges = <KnowledgeEdge>[
        for (final edge in rawEdges)
          if (edge.ownerKey == owner && edge.workspaceId == workspace)
            KnowledgeEdge(
              ownerKey: owner,
              workspaceId: workspace,
              source: edge.source,
              target: edge.target,
              relation: edge.relation,
            )
          else
            throw ArgumentError('Foreign owner or workspace in edge snapshot'),
      ];

      final compressed =
          minimalNodes.length >= csrNodeThreshold ||
          minimalEdges.length >= csrEdgeThreshold;
      final KnowledgeGraphTraversal next;
      if (compressed) {
        // Isolate.run is available on the native Dart VM (iOS, Android,
        // desktop); web callers should continue using the existing Wiki V2
        // local search or its web-specific adapter.
        next = await Isolate.run(
          () => CsrKnowledgeGraph(
            ownerKey: owner,
            workspaceId: workspace,
            nodes: minimalNodes,
            edges: minimalEdges,
          ),
        );
      } else {
        next = LocalKnowledgeGraph(
          ownerKey: owner,
          workspaceId: workspace,
          nodes: minimalNodes,
          edges: minimalEdges,
        );
      }

      if (_closed || _epoch != ticket) return false;
      _current = next;
      _usesCsr = compressed;
      _building = false;
      return true;
    } catch (_) {
      if (_epoch == ticket) {
        _current = null;
        _usesCsr = false;
        _building = false;
      }
      rethrow;
    }
  }

  /// Immediately invalidate every previous result and in-flight generation.
  /// The index contains only derived IDs and can be rebuilt from the ledger.
  void clear() {
    _epoch++;
    _current = null;
    _building = false;
    _usesCsr = false;
  }

  void close() {
    clear();
    _closed = true;
  }

  @override
  List<KnowledgeNodeKey> outgoing(KnowledgeNodeKey node, {int limit = 200}) =>
      _current?.outgoing(node, limit: limit) ?? const [];

  @override
  List<KnowledgeNodeKey> incoming(KnowledgeNodeKey node, {int limit = 200}) =>
      _current?.incoming(node, limit: limit) ?? const [];

  @override
  List<KnowledgeNodeKey> shortestPath(
    KnowledgeNodeKey start,
    KnowledgeNodeKey target, {
    int maxHops = 6,
    int maxVisited = 2000,
  }) =>
      _current?.shortestPath(
        start,
        target,
        maxHops: maxHops,
        maxVisited: maxVisited,
      ) ??
      const [];
}
