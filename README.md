# Dart Knowledge Graph

[English](README.md) | [한국어](README.ko.md) | [Architecture](ARCHITECTURE.md) | [아키텍처](ARCHITECTURE.ko.md)

Scoped source-grounded graph projections, bounded traversal, packed CSR adjacency and evidence gates.

## Installation

This release is distributed through GitHub only, not pub.dev. Add this dependency to your pubspec.yaml.

~~~yaml
dependencies:
  dart_knowledge_graph:
    git:
      url: https://github.com/hoony5/boiled-dart-knowledge-graph.git
      ref: v0.2.1
~~~

dart pub get

## Example

~~~dart
import 'package:dart_knowledge_graph/dart_knowledge_graph.dart';

void main() {
  const a = KnowledgeNodeKey('note', 'a');
  const b = KnowledgeNodeKey('note', 'b');
  final graph = CsrKnowledgeGraph(ownerKey: 'example', workspaceId: 'example', nodes: const [KnowledgeNode(ownerKey: 'example', workspaceId: 'example', key: a, title: 'A', revision: '1'), KnowledgeNode(ownerKey: 'example', workspaceId: 'example', key: b, title: 'B', revision: '1')], edges: const [KnowledgeEdge(ownerKey: 'example', workspaceId: 'example', source: a, target: b, relation: 'links')]);
  print(graph.shortestPath(a, b));
}
~~~

## Components and responsibilities

- KnowledgeSourceManifest/KnowledgeCorpus: source adaptation
- LocalKnowledgeGraph/CsrKnowledgeGraph: deterministic bounded traversal and packed Uint32List adjacency
- MobileKnowledgeGraphSession/KnowledgeIncrementalIndex: isolate and revision lifecycle
- KnowledgeGroundingGate/KnowledgeAnswerGuard: evidence checks.

## Data flow

~~~text
Canonical sources → scoped corpus → graph / CSR → retrieval → evidence gate → host reauthorization
~~~

## Boundaries and limitations

Not an authoritative database or authorization service. Recheck returned IDs against live permissions. CSR memoryBytes counts packed arrays only; isolate support depends on platform.

## Verification

~~~sh
dart pub get
dart analyze
dart test
~~~

Passing status and performance claims require actual execution evidence.

## License

[MIT](LICENSE) · BOILED / hoony5. Third-party notices remain applicable.
