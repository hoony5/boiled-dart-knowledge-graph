import 'package:dart_knowledge_graph/dart_knowledge_graph.dart';

void main() {
  const a = KnowledgeNodeKey('note', 'a');
  const b = KnowledgeNodeKey('note', 'b');
  final graph = CsrKnowledgeGraph(ownerKey: 'example', workspaceId: 'example', nodes: const [KnowledgeNode(ownerKey: 'example', workspaceId: 'example', key: a, title: 'A', revision: '1'), KnowledgeNode(ownerKey: 'example', workspaceId: 'example', key: b, title: 'B', revision: '1')], edges: const [KnowledgeEdge(ownerKey: 'example', workspaceId: 'example', source: a, target: b, relation: 'links')]);
  print(graph.shortestPath(a, b));
}
