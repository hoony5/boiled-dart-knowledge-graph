import 'package:dart_knowledge_graph/src/knowledge_graph.dart';
import 'package:dart_knowledge_graph/src/knowledge_graph_mobile.dart';
import 'package:test/test.dart';

const owner = 'owner-hash';
const workspace = 'workspace-1';
const a = KnowledgeNodeKey('wiki', 'a');
const b = KnowledgeNodeKey('task', 'b');
const c = KnowledgeNodeKey('wiki', 'c');

KnowledgeNode node(
  KnowledgeNodeKey key, {
  String ownerKey = owner,
  String workspaceId = workspace,
}) => KnowledgeNode(
  ownerKey: ownerKey,
  workspaceId: workspaceId,
  key: key,
  title: 'Private title never stored in graph',
  revision: 'revision-1',
  tags: const ['private-tag'],
  searchText: 'Private long Markdown body',
  metadata: const {'source-secret': 'private'},
);

KnowledgeEdge edge(
  KnowledgeNodeKey source,
  KnowledgeNodeKey target, {
  String ownerKey = owner,
  String workspaceId = workspace,
}) => KnowledgeEdge(
  ownerKey: ownerKey,
  workspaceId: workspaceId,
  source: source,
  target: target,
  relation: 'explicit_link',
);

void main() {
  test(
    'mobile reader is empty until explicitly built, then memory-only',
    () async {
      final session = MobileKnowledgeGraphSession(
        ownerKey: owner,
        workspaceId: workspace,
        csrNodeThreshold: 10,
      );
      addTearDown(session.close);
      expect(session.isReady, isFalse);
      expect(session.outgoing(a), isEmpty);
      expect(
        await session.replaceSnapshot(
          nodes: [node(a), node(b), node(c)],
          edges: [edge(a, b), edge(b, c)],
        ),
        isTrue,
      );
      expect(session.isReady, isTrue);
      expect(session.usesCsr, isFalse);
      expect(session.outgoing(a), [b]);
      expect(session.incoming(c), [b]);
      expect(session.shortestPath(a, c), [a, b, c]);
      session.clear();
      expect(session.isReady, isFalse);
      expect(session.incoming(c), isEmpty);
      expect(session.shortestPath(a, c), isEmpty);
    },
  );

  test('native mobile large graph uses off-isolate CSR reader', () async {
    const n = 1000;
    final session = MobileKnowledgeGraphSession(
      ownerKey: owner,
      workspaceId: workspace,
      csrNodeThreshold: 128,
    );
    addTearDown(session.close);
    final nodes = [
      for (var i = 0; i < n; i++) node(KnowledgeNodeKey('wiki', 'n$i')),
    ];
    final edges = [
      for (var i = 0; i < n; i++)
        for (var step = 1; step <= 3; step++)
          edge(
            KnowledgeNodeKey('wiki', 'n$i'),
            KnowledgeNodeKey('wiki', 'n${(i + step) % n}'),
          ),
    ];
    expect(await session.replaceSnapshot(nodes: nodes, edges: edges), isTrue);
    expect(session.usesCsr, isTrue);
    expect(
      session.shortestPath(
        const KnowledgeNodeKey('wiki', 'n0'),
        const KnowledgeNodeKey('wiki', 'n9'),
      ),
      hasLength(4),
    );
    expect(
      session.shortestPath(
        const KnowledgeNodeKey('wiki', 'n0'),
        const KnowledgeNodeKey('wiki', 'n900'),
        maxHops: 2,
      ),
      isEmpty,
    );
    expect(session.outgoing(const KnowledgeNodeKey('wiki', 'n0')), [
      const KnowledgeNodeKey('wiki', 'n1'),
      const KnowledgeNodeKey('wiki', 'n2'),
      const KnowledgeNodeKey('wiki', 'n3'),
    ]);
  });

  test(
    'cross-account/workspace input and oversized snapshot fail closed',
    () async {
      final session = MobileKnowledgeGraphSession(
        ownerKey: owner,
        workspaceId: workspace,
        maxNodes: 2,
        maxEdges: 2,
      );
      addTearDown(session.close);
      await session.replaceSnapshot(nodes: [node(a)], edges: const []);
      expect(session.isReady, isTrue);
      await expectLater(
        session.replaceSnapshot(
          nodes: [
            node(a),
            node(b, workspaceId: 'other'),
          ],
          edges: const [],
        ),
        throwsArgumentError,
      );
      expect(session.isReady, isFalse);
      await expectLater(
        session.replaceSnapshot(
          nodes: [node(a), node(b), node(c)],
          edges: const [],
        ),
        throwsStateError,
      );
      expect(session.outgoing(a), isEmpty);
    },
  );

  test('clear invalidates an in-flight isolate rebuild immediately', () async {
    final session = MobileKnowledgeGraphSession(
      ownerKey: owner,
      workspaceId: workspace,
      csrNodeThreshold: 1,
    );
    addTearDown(session.close);
    final pending = session.replaceSnapshot(
      nodes: [node(a), node(b)],
      edges: [edge(a, b)],
    );
    expect(session.isBuilding, isTrue);
    session.clear();
    expect(session.isReady, isFalse);
    expect(await pending, isFalse);
    expect(session.isReady, isFalse);
    await session.replaceSnapshot(nodes: [node(c)], edges: const []);
    expect(session.isReady, isTrue);
    session.close();
    expect(session.isClosed, isTrue);
    expect(session.shortestPath(c, c), isEmpty);
    await expectLater(
      session.replaceSnapshot(nodes: const [], edges: const []),
      throwsStateError,
    );
  });
}
