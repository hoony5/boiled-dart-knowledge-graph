import 'package:dart_knowledge_graph/src/knowledge_graph.dart';
import 'package:dart_knowledge_graph/src/knowledge_graph_csr.dart';
import 'package:test/test.dart';

const owner = 'owner';
const workspace = 'workspace';

KnowledgeNodeKey key(int i, {String kind = 'wiki'}) =>
    KnowledgeNodeKey(kind, 'id:$i');

KnowledgeNode node(
  int i, {
  String kind = 'wiki',
  String? ownerKey,
  String? workspaceId,
}) => KnowledgeNode(
  ownerKey: ownerKey ?? owner,
  workspaceId: workspaceId ?? workspace,
  key: key(i, kind: kind),
  title: '$i',
  revision: '1',
);

KnowledgeEdge edge(
  KnowledgeNodeKey source,
  KnowledgeNodeKey target, {
  String relation = 'link',
  String ownerKey = owner,
  String workspaceId = workspace,
}) => KnowledgeEdge(
  ownerKey: ownerKey,
  workspaceId: workspaceId,
  source: source,
  target: target,
  relation: relation,
);

CsrKnowledgeGraph csr(
  Iterable<KnowledgeNode> nodes,
  Iterable<KnowledgeEdge> edges,
) => CsrKnowledgeGraph(
  ownerKey: owner,
  workspaceId: workspace,
  nodes: nodes,
  edges: edges,
);

void main() {
  test('CSR parity across 3, 17, 100 and 1000 nodes and shuffled input', () {
    for (final count in [3, 17, 100, 1000]) {
      final nodes = [for (var i = count - 1; i >= 0; i--) node(i)];
      final edges = <KnowledgeEdge>[];
      for (var i = count - 1; i >= 0; i--) {
        edges.add(edge(key(i), key((i + 1) % count)));
        edges.add(edge(key(i), key((i + 1) % count), relation: 'other'));
        if (i + 2 < count) edges.add(edge(key(i), key(i + 2)));
      }
      final packed = csr(nodes, edges);
      final local = LocalKnowledgeGraph(
        ownerKey: owner,
        workspaceId: workspace,
        nodes: nodes,
        edges: edges,
      );
      expect(packed.nodeCount, count);
      expect(packed.adjacencyCount, count * 2 - 2);
      expect(packed.memoryBytes, 8 * (count + 1) + 8 * packed.adjacencyCount);
      for (final i in [0, 1, count ~/ 2, count - 1]) {
        expect(packed.outgoing(key(i)), local.outgoing(key(i)));
        expect(packed.incoming(key(i)), local.incoming(key(i)));
        expect(
          packed.outgoing(key(i), limit: 1),
          local.outgoing(key(i), limit: 1),
        );
        expect(
          packed.shortestPath(key(i), key((i + 2) % count)),
          local.shortestPath(key(i), key((i + 2) % count)),
        );
      }
    }
  });

  test('typed keys, cycles, missing keys and traversal budgets', () {
    final a = key(1);
    final b = key(1, kind: 'task');
    final c = key(2);
    final graph = csr(
      [node(1), node(1, kind: 'task'), node(2)],
      [edge(a, b), edge(b, c), edge(c, a), edge(a, a)],
    );
    expect(graph.outgoing(a), [b, a]);
    expect(graph.incoming(a), [a, c]);
    expect(graph.shortestPath(a, c), [a, b, c]);
    expect(graph.shortestPath(a, c, maxHops: 1), isEmpty);
    expect(graph.shortestPath(a, c, maxVisited: 2), isEmpty);
    expect(graph.shortestPath(a, c, maxVisited: 0), isEmpty);
    expect(graph.shortestPath(a, a, maxHops: 0), [a]);
    expect(graph.shortestPath(a, c, maxHops: -1), isEmpty);
    expect(graph.outgoing(key(99)), isEmpty);
    expect(graph.incoming(a, limit: -1), isEmpty);
    expect(graph.outgoing(a, limit: 0), isEmpty);
    expect(graph.shortestPath(a, key(99)), isEmpty);
    expect(() => graph.outgoing(a).clear(), throwsUnsupportedError);
  });

  test('scope and graph integrity violations are rejected', () {
    expect(() => csr([node(1, ownerKey: 'foreign')], []), throwsArgumentError);
    expect(
      () => csr([node(1, workspaceId: 'foreign')], []),
      throwsArgumentError,
    );
    expect(() => csr([node(1), node(1)], []), throwsArgumentError);
    expect(
      () => csr([node(1), node(2)], [edge(key(1), key(3))]),
      throwsArgumentError,
    );
    expect(
      () =>
          csr([node(1), node(2)], [edge(key(1), key(2), ownerKey: 'foreign')]),
      throwsArgumentError,
    );
    expect(
      () => csr(
        [node(1), node(2)],
        [edge(key(1), key(2), workspaceId: 'foreign')],
      ),
      throwsArgumentError,
    );
    expect(
      () => csr([node(1), node(2)], [edge(key(1), key(2), relation: ' ')]),
      throwsArgumentError,
    );
    expect(() => csr([node(1, kind: '')], []), throwsArgumentError);
    expect(
      () => csr([node(1)], [edge(key(1), key(1, kind: 'task'))]),
      throwsArgumentError,
    );
  });

  test('empty graph has only two zero offsets', () {
    final graph = csr([], []);
    expect(graph.nodeCount, 0);
    expect(graph.adjacencyCount, 0);
    expect(graph.memoryBytes, 8);
  });
}
