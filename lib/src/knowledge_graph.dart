import 'dart:collection';

import 'package:directed_graph/directed_graph.dart';

/// A stable reference to an existing canonical record, not a second record ID.
///
/// Prefixing the kind avoids collisions such as a Wiki and a Reminder having
/// the same source ID. The workspace is intentionally kept outside the key:
/// each graph instance and every SQL query are scoped to one workspace.
final class KnowledgeNodeKey {
  const KnowledgeNodeKey(this.kind, this.sourceId);

  final String kind;
  final String sourceId;

  /// Length-prefixed so even user-defined separators in IDs are unambiguous.
  String get encoded => '${kind.length}:$kind$sourceId';

  factory KnowledgeNodeKey.decode(String encoded) {
    final colon = encoded.indexOf(':');
    if (colon <= 0) throw const FormatException('Invalid knowledge node key');
    final length = int.tryParse(encoded.substring(0, colon));
    if (length == null || length < 1 || length > 64) {
      throw const FormatException('Invalid knowledge node kind length');
    }
    final first = colon + 1;
    if (first + length >= encoded.length) {
      throw const FormatException('Invalid knowledge node key content');
    }
    return KnowledgeNodeKey(
      encoded.substring(first, first + length),
      encoded.substring(first + length),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is KnowledgeNodeKey &&
      kind == other.kind &&
      sourceId == other.sourceId;

  @override
  int get hashCode => Object.hash(kind, sourceId);

  @override
  String toString() => encoded;
}

/// Small, replayable metadata for a canonical record. No body copy is stored
/// in SQL: [searchText] is only consumed while rebuilding the FTS index.
final class KnowledgeNode {
  const KnowledgeNode({
    required this.ownerKey,
    required this.workspaceId,
    required this.key,
    required this.title,
    required this.revision,
    this.tags = const [],
    this.searchText = '',
    this.metadata = const {},
  });

  final String ownerKey;
  final String workspaceId;
  final KnowledgeNodeKey key;
  final String title;
  final String revision;
  final List<String> tags;
  final String searchText;
  final Map<String, String> metadata;
}

/// A grounded relation: similarity never becomes a canonical edge.
final class KnowledgeEdge {
  const KnowledgeEdge({
    required this.ownerKey,
    required this.workspaceId,
    required this.source,
    required this.target,
    required this.relation,
  });

  final String ownerKey;
  final String workspaceId;
  final KnowledgeNodeKey source;
  final KnowledgeNodeKey target;
  final String relation;

  @override
  bool operator ==(Object other) =>
      other is KnowledgeEdge &&
      ownerKey == other.ownerKey &&
      workspaceId == other.workspaceId &&
      source == other.source &&
      target == other.target &&
      relation == other.relation;

  @override
  int get hashCode =>
      Object.hash(ownerKey, workspaceId, source, target, relation);
}

/// Common graph-read contract, regardless of whether adjacency is held in
/// Dart memory, queried directly from SQLite, or provided by a native engine.
///
/// Callers must resolve IDs against the live canonical ledger before using a
/// result as an authorized document, task, or other user-visible record.
abstract interface class KnowledgeGraphTraversal {
  String get ownerKey;
  String get workspaceId;

  List<KnowledgeNodeKey> outgoing(KnowledgeNodeKey node, {int limit = 200});

  List<KnowledgeNodeKey> incoming(KnowledgeNodeKey node, {int limit = 200});

  List<KnowledgeNodeKey> shortestPath(
    KnowledgeNodeKey start,
    KnowledgeNodeKey target, {
    int maxHops = 6,
    int maxVisited = 2000,
  });
}

/// A one-workspace memory projection backed by package:directed_graph.
///
/// Parallel edge types live in [relations] while the adjacency set remains
/// deduplicated. Traversals are capped to avoid accidentally crawling an
/// entire large offline knowledge base from a single reader interaction.
final class LocalKnowledgeGraph implements KnowledgeGraphTraversal {
  LocalKnowledgeGraph({
    required this.ownerKey,
    required this.workspaceId,
    required Iterable<KnowledgeNode> nodes,
    required Iterable<KnowledgeEdge> edges,
  }) {
    final outgoing = <KnowledgeNodeKey, Set<KnowledgeNodeKey>>{};
    final incoming = <KnowledgeNodeKey, Set<KnowledgeNodeKey>>{};
    for (final node in nodes) {
      if (node.ownerKey != ownerKey || node.workspaceId != workspaceId) {
        throw ArgumentError('Node crosses the knowledge workspace boundary');
      }
      if (node.key.kind.isEmpty || node.key.sourceId.isEmpty) {
        throw ArgumentError('Knowledge node identity is missing');
      }
      if (_nodes.containsKey(node.key)) {
        throw ArgumentError('Duplicate knowledge node identity');
      }
      _nodes[node.key] = node;
      outgoing[node.key] = <KnowledgeNodeKey>{};
      incoming[node.key] = <KnowledgeNodeKey>{};
    }
    for (final edge in edges) {
      if (edge.ownerKey != ownerKey ||
          edge.workspaceId != workspaceId ||
          !_nodes.containsKey(edge.source) ||
          !_nodes.containsKey(edge.target) ||
          edge.relation.trim().isEmpty) {
        throw ArgumentError('Invalid or cross-workspace knowledge edge');
      }
      outgoing[edge.source]!.add(edge.target);
      incoming[edge.target]!.add(edge.source);
      _edges.add(edge);
    }
    _forward = DirectedGraph<KnowledgeNodeKey>(outgoing);
    _reverse = DirectedGraph<KnowledgeNodeKey>(incoming);
  }

  @override
  final String ownerKey;
  @override
  final String workspaceId;
  final Map<KnowledgeNodeKey, KnowledgeNode> _nodes = {};
  final Set<KnowledgeEdge> _edges = {};
  late final DirectedGraph<KnowledgeNodeKey> _forward;
  late final DirectedGraph<KnowledgeNodeKey> _reverse;

  int get nodeCount => _nodes.length;
  int get edgeCount => _edges.length;
  List<KnowledgeNode> get nodes => List.unmodifiable(_nodes.values);
  List<KnowledgeEdge> get relations => List.unmodifiable(_edges);
  KnowledgeNode? node(KnowledgeNodeKey key) => _nodes[key];

  @override
  List<KnowledgeNodeKey> outgoing(KnowledgeNodeKey node, {int limit = 200}) =>
      _neighborKeys(_forward, node, limit.clamp(0, 2000));

  @override
  List<KnowledgeNodeKey> incoming(KnowledgeNodeKey node, {int limit = 200}) =>
      _neighborKeys(_reverse, node, limit.clamp(0, 2000));

  List<KnowledgeNodeKey> _neighborKeys(
    DirectedGraph<KnowledgeNodeKey> graph,
    KnowledgeNodeKey node,
    int limit,
  ) {
    if (!_nodes.containsKey(node) || limit <= 0) return const [];
    final neighbors = graph.edges(node).toList()
      ..sort((a, b) => a.encoded.compareTo(b.encoded));
    return List.unmodifiable(neighbors.take(limit));
  }

  /// Bounded breadth-first traversal, including cycle-safe termination.
  @override
  List<KnowledgeNodeKey> shortestPath(
    KnowledgeNodeKey start,
    KnowledgeNodeKey target, {
    int maxHops = 6,
    int maxVisited = 2000,
  }) {
    if (!_nodes.containsKey(start) ||
        !_nodes.containsKey(target) ||
        maxHops < 0 ||
        maxVisited < 1) {
      return const [];
    }
    if (start == target) return [start];
    // The SQL-only reader uses the same hard safety ceiling. A supplied value
    // above 2000 must not silently give one implementation a larger budget.
    final budget = maxVisited.clamp(1, 2000);
    final queue = Queue<(KnowledgeNodeKey, int)>()..add((start, 0));
    final parent = <KnowledgeNodeKey, KnowledgeNodeKey?>{start: null};
    while (queue.isNotEmpty && parent.length <= budget) {
      final (current, depth) = queue.removeFirst();
      if (depth >= maxHops) continue;
      // Make equivalent shortest paths deterministic across snapshot orders
      // and storage backends. The adjacency collection itself is an unordered
      // Set, so choosing its insertion order would leak source iteration order.
      for (final next in _neighborKeys(_forward, current, _nodes.length)) {
        if (parent.containsKey(next)) continue;
        if (parent.length >= budget) return const [];
        parent[next] = current;
        if (next == target) {
          final path = <KnowledgeNodeKey>[target];
          var walker = target;
          while (true) {
            final previous = parent[walker];
            if (previous == null) break;
            path.add(previous);
            walker = previous;
          }
          return List.unmodifiable(path.reversed);
        }
        queue.add((next, depth + 1));
      }
    }
    return const [];
  }
}
