import 'package:dart_knowledge_graph/src/knowledge_graph.dart';
import 'package:test/test.dart';

const _owner = 'local-owner';
const _workspace = 'personal';

KnowledgeNode _node(
  String id, {
  String owner = _owner,
  String workspace = _workspace,
  String kind = 'wiki',
}) => KnowledgeNode(
  ownerKey: owner,
  workspaceId: workspace,
  key: KnowledgeNodeKey(kind, id),
  title: id,
  revision: 'r1',
);

KnowledgeEdge _edge(
  String from,
  String to, {
  String relation = 'wiki_link',
  String owner = _owner,
  String workspace = _workspace,
}) => KnowledgeEdge(
  ownerKey: owner,
  workspaceId: workspace,
  source: KnowledgeNodeKey('wiki', from),
  target: KnowledgeNodeKey('wiki', to),
  relation: relation,
);

LocalKnowledgeGraph _graph(
  Iterable<KnowledgeNode> nodes,
  Iterable<KnowledgeEdge> edges,
) => LocalKnowledgeGraph(
  ownerKey: _owner,
  workspaceId: _workspace,
  nodes: nodes,
  edges: edges,
);

void main() {
  test('typed keys are stable with punctuation and cannot collide', () {
    const a = KnowledgeNodeKey('wiki', 'doc:1|a/b');
    const b = KnowledgeNodeKey('task', 'doc:1|a/b');
    const c = KnowledgeNodeKey('wiki', 'doc:1|a/b');
    expect(a, c);
    expect(a, isNot(b));
    expect(a.encoded, isNot(b.encoded));
    expect(KnowledgeNodeKey.decode(a.encoded), a);
    expect(KnowledgeNodeKey.decode(b.encoded), b);
    expect(() => KnowledgeNodeKey.decode('invalid'), throwsFormatException);
    expect(() => KnowledgeNodeKey.decode('3:x'), throwsFormatException);
    expect(() => KnowledgeNodeKey.decode('0::id'), throwsFormatException);
  });

  test('cross-owner, cross-workspace and duplicate nodes fail closed', () {
    expect(
      () => _graph([_node('a', owner: 'other')], const []),
      throwsArgumentError,
    );
    expect(
      () => _graph([_node('a', workspace: 'other')], const []),
      throwsArgumentError,
    );
    expect(
      () => _graph([_node('a'), _node('a')], const []),
      throwsArgumentError,
    );
  });

  test('foreign, dangling or untyped relations never become edges', () {
    final nodes = [_node('a'), _node('b')];
    expect(() => _graph(nodes, [_edge('a', 'missing')]), throwsArgumentError);
    expect(
      () => _graph(nodes, [_edge('a', 'b', owner: 'other')]),
      throwsArgumentError,
    );
    expect(
      () => _graph(nodes, [_edge('a', 'b', workspace: 'other')]),
      throwsArgumentError,
    );
    expect(
      () => _graph(nodes, [_edge('a', 'b', relation: ' ')]),
      throwsArgumentError,
    );
  });

  test('parallel relation labels do not duplicate neighbor references', () {
    const a = KnowledgeNodeKey('wiki', 'a');
    const b = KnowledgeNodeKey('wiki', 'b');
    final graph = _graph(
      [_node('a'), _node('b')],
      [
        _edge('a', 'b'),
        _edge('a', 'b'),
        _edge('a', 'b', relation: 'linked_from_task'),
      ],
    );
    expect(graph.nodeCount, 2);
    expect(graph.edgeCount, 2);
    expect(graph.outgoing(a), [b]);
    expect(graph.incoming(b), [a]);
    expect(graph.incoming(a), isEmpty);
    expect(graph.outgoing(b), isEmpty);
    expect(graph.outgoing(a, limit: 0), isEmpty);
  });

  test('cyclic graph traversal respects depth and visit budgets', () {
    const a = KnowledgeNodeKey('wiki', 'a');
    const c = KnowledgeNodeKey('wiki', 'c');
    final graph = _graph(
      [_node('a'), _node('b'), _node('c'), _node('d')],
      [_edge('a', 'b'), _edge('b', 'c'), _edge('c', 'a')],
    );
    expect(graph.shortestPath(a, c), [
      a,
      const KnowledgeNodeKey('wiki', 'b'),
      c,
    ]);
    expect(graph.shortestPath(a, c, maxHops: 1), isEmpty);
    expect(graph.shortestPath(a, c, maxVisited: 2), isEmpty);
    expect(graph.shortestPath(a, a, maxHops: 0), [a]);
    expect(graph.shortestPath(a, const KnowledgeNodeKey('wiki', 'd')), isEmpty);
    expect(
      graph.shortestPath(a, const KnowledgeNodeKey('wiki', 'unknown')),
      isEmpty,
    );
  });

  test(
    '1000 local nodes with three links each have deterministic bounded paths',
    () {
      final nodes = [_node('root')];
      final edges = <KnowledgeEdge>[];
      for (var i = 0; i < 999; i++) {
        nodes.add(_node('n$i'));
      }
      for (var i = 0; i < 999; i++) {
        if (i < 3) edges.add(_edge('root', 'n$i'));
        if (i + 3 < 999) {
          edges.add(_edge('n$i', 'n${i + 3}'));
        }
      }
      final graph = _graph(nodes, edges);
      expect(graph.nodeCount, 1000);
      expect(graph.outgoing(const KnowledgeNodeKey('wiki', 'root')), [
        const KnowledgeNodeKey('wiki', 'n0'),
        const KnowledgeNodeKey('wiki', 'n1'),
        const KnowledgeNodeKey('wiki', 'n2'),
      ]);
      expect(
        graph.shortestPath(
          const KnowledgeNodeKey('wiki', 'root'),
          const KnowledgeNodeKey('wiki', 'n9'),
          maxHops: 4,
        ),
        hasLength(5),
      );
      expect(
        graph.shortestPath(
          const KnowledgeNodeKey('wiki', 'root'),
          const KnowledgeNodeKey('wiki', 'n900'),
          maxHops: 5,
        ),
        isEmpty,
      );
    },
  );
}
