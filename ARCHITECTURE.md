# Dart Knowledge Graph Architecture

[English](README.md) | [한국어](README.ko.md) | [Architecture](ARCHITECTURE.md) | [아키텍처](ARCHITECTURE.ko.md)

Scoped source-grounded graph projections, bounded traversal, packed CSR adjacency and evidence gates.

## Design principles

BOILED libraries favor small reusable units, explicit contracts and boundaries, one-way dependencies, and host-owned state and effects. Libraries do not take ownership of host business rules or production infrastructure. Each responsibility is validated against source contracts and tests.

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
