import 'dart:typed_data';

import 'knowledge_graph.dart';

/// Immutable compressed sparse row (CSR) adjacency for one owner's workspace.
///
/// Only adjacency integers are packed; canonical content remains outside this
/// projection. Each row and the key table use encoded-key lexical ordering.
final class CsrKnowledgeGraph implements KnowledgeGraphTraversal {
  CsrKnowledgeGraph({
    required this.ownerKey,
    required this.workspaceId,
    required Iterable<KnowledgeNode> nodes,
    required Iterable<KnowledgeEdge> edges,
  }) {
    final keys = <KnowledgeNodeKey>[];
    final seen = <KnowledgeNodeKey>{};
    for (final node in nodes) {
      if (node.ownerKey != ownerKey || node.workspaceId != workspaceId) {
        throw ArgumentError('Node crosses the knowledge workspace boundary');
      }
      if (node.key.kind.isEmpty || node.key.sourceId.isEmpty) {
        throw ArgumentError('Knowledge node identity is missing');
      }
      if (!seen.add(node.key)) {
        throw ArgumentError('Duplicate knowledge node identity');
      }
      if (keys.length >= _maxUint32) {
        throw ArgumentError('CSR node count exceeds uint32 capacity');
      }
      keys.add(node.key);
    }
    keys.sort((a, b) => a.encoded.compareTo(b.encoded));
    _keys = List.unmodifiable(keys);
    _indices = {for (var i = 0; i < keys.length; i++) keys[i]: i};
    final forwardPairs = <(int, int)>{};
    final reversePairs = <(int, int)>{};
    for (final edge in edges) {
      final source = _indices[edge.source];
      final target = _indices[edge.target];
      if (edge.ownerKey != ownerKey ||
          edge.workspaceId != workspaceId ||
          source == null ||
          target == null ||
          edge.relation.trim().isEmpty) {
        throw ArgumentError('Invalid or cross-workspace knowledge edge');
      }
      if (forwardPairs.add((source, target))) {
        if (forwardPairs.length > _maxUint32) {
          throw ArgumentError('CSR adjacency exceeds uint32 capacity');
        }
        reversePairs.add((target, source));
      }
    }
    final forward = _pack(keys.length, forwardPairs);
    final reverse = _pack(keys.length, reversePairs);
    _forwardOffsets = forward.$1;
    _forwardTargets = forward.$2;
    _reverseOffsets = reverse.$1;
    _reverseTargets = reverse.$2;
  }

  static const int _maxUint32 = 0xffffffff;

  @override
  final String ownerKey;
  @override
  final String workspaceId;
  late final List<KnowledgeNodeKey> _keys;
  late final Map<KnowledgeNodeKey, int> _indices;
  late final Uint32List _forwardOffsets;
  late final Uint32List _forwardTargets;
  late final Uint32List _reverseOffsets;
  late final Uint32List _reverseTargets;

  int get nodeCount => _keys.length;
  int get adjacencyCount => _forwardTargets.length;

  /// Packed array bytes only; excludes Dart keys, index map and object headers.
  int get memoryBytes =>
      _forwardOffsets.lengthInBytes +
      _forwardTargets.lengthInBytes +
      _reverseOffsets.lengthInBytes +
      _reverseTargets.lengthInBytes;

  int get adjacencyBytes => memoryBytes;

  static (Uint32List, Uint32List) _pack(int count, Set<(int, int)> pairs) {
    final sorted = pairs.toList()
      ..sort((a, b) {
        final row = a.$1.compareTo(b.$1);
        return row != 0 ? row : a.$2.compareTo(b.$2);
      });
    final offsets = Uint32List(count + 1);
    final targets = Uint32List(sorted.length);
    for (var i = 0; i < sorted.length; i++) {
      final (source, target) = sorted[i];
      offsets[source + 1]++;
      targets[i] = target;
    }
    for (var i = 1; i < offsets.length; i++) {
      offsets[i] += offsets[i - 1];
    }
    return (offsets, targets);
  }

  List<KnowledgeNodeKey> _neighbors(
    KnowledgeNodeKey node,
    Uint32List offsets,
    Uint32List targets,
    int limit,
  ) {
    final index = _indices[node];
    final capped = limit.clamp(0, 2000);
    if (index == null || capped == 0) return const [];
    final end = (offsets[index] + capped).clamp(0, offsets[index + 1]);
    return List.unmodifiable([
      for (var i = offsets[index]; i < end; i++) _keys[targets[i]],
    ]);
  }

  @override
  List<KnowledgeNodeKey> outgoing(KnowledgeNodeKey node, {int limit = 200}) =>
      _neighbors(node, _forwardOffsets, _forwardTargets, limit);

  @override
  List<KnowledgeNodeKey> incoming(KnowledgeNodeKey node, {int limit = 200}) =>
      _neighbors(node, _reverseOffsets, _reverseTargets, limit);

  @override
  List<KnowledgeNodeKey> shortestPath(
    KnowledgeNodeKey start,
    KnowledgeNodeKey target, {
    int maxHops = 6,
    int maxVisited = 2000,
  }) {
    final startIndex = _indices[start];
    final targetIndex = _indices[target];
    if (startIndex == null ||
        targetIndex == null ||
        maxHops < 0 ||
        maxVisited < 1) {
      return const [];
    }
    if (startIndex == targetIndex) return [start];
    final budget = maxVisited.clamp(1, 2000);
    final parent = <int, int>{startIndex: -1};
    final queue = <(int, int)>[(startIndex, 0)];
    var head = 0;
    while (head < queue.length && parent.length <= budget) {
      final (current, depth) = queue[head++];
      if (depth >= maxHops) continue;
      for (
        var i = _forwardOffsets[current];
        i < _forwardOffsets[current + 1];
        i++
      ) {
        final next = _forwardTargets[i];
        if (parent.containsKey(next)) continue;
        if (parent.length >= budget) return const [];
        parent[next] = current;
        if (next == targetIndex) {
          final path = <KnowledgeNodeKey>[];
          var walker = next;
          while (walker != -1) {
            path.add(_keys[walker]);
            walker = parent[walker]!;
          }
          return List.unmodifiable(path.reversed);
        }
        queue.add((next, depth + 1));
      }
    }
    return const [];
  }
}
