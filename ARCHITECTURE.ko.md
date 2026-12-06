# Dart Knowledge Graph 아키텍처

[English](README.md) | [한국어](README.ko.md) | [Architecture](ARCHITECTURE.md) | [아키텍처](ARCHITECTURE.ko.md)

범위 지정 원본 기반 지식 그래프·제한 탐색·압축 CSR 인접 구조·근거 검증.

## 설계 원칙

작고 독립적인 재사용 단위, 명시적인 계약과 경계, 단방향 의존성, 호스트 소유의 상태 및 부작용을 우선한다. 라이브러리는 호스트의 도메인 규칙이나 운영 인프라를 대신 소유하지 않는다. 각 책임은 실제 코드의 계약과 테스트로 확인한다.

## 구성과 책임

- KnowledgeSourceManifest/KnowledgeCorpus: 원본 변환
- LocalKnowledgeGraph/CsrKnowledgeGraph: 결정적 제한 탐색·Uint32List 인접 구조
- MobileKnowledgeGraphSession/KnowledgeIncrementalIndex: isolate·리비전 생명주기
- KnowledgeGroundingGate/KnowledgeAnswerGuard: 근거 검증.

## 데이터 흐름

~~~text
정본 원본 → 범위 지정 코퍼스 → 그래프·CSR → 탐색 → 근거 검증 → 호스트 권한 재검증
~~~

## 경계와 제약

정본 DB나 권한 서비스가 아니다. 반환 ID의 실제 권한을 다시 검증해야 한다. CSR memoryBytes는 압축 배열만 계산하며 isolate는 플랫폼에 따라 달라진다.

## 검증

~~~sh
dart pub get
dart analyze
dart test
~~~

실행 결과가 확인되기 전에는 테스트 통과나 성능을 보장하지 않는다.

## 라이선스

[MIT](LICENSE) · BOILED (보일드) / hoony5. 제3자 권리 고지는 별도로 적용된다.
