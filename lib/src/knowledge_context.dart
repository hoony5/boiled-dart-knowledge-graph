import 'dart:convert';

import 'knowledge_graph.dart';
import 'knowledge_source_manifest.dart';

/// Caller-supplied canonical text. This is not a second data store.
final class KnowledgeContextDocument {
  KnowledgeContextDocument({
    required this.manifest,
    required this.title,
    required this.text,
    this.tags = const [],
  }) {
    if (title.isEmpty ||
        title.length > 512 ||
        KnowledgeSourceManifest.hashText(text) != manifest.contentHash) {
      throw ArgumentError('Invalid or stale source content');
    }
  }

  final KnowledgeSourceManifest manifest;
  final String title;
  final String text;
  final List<String> tags;

  KnowledgeNodeKey get key =>
      KnowledgeNodeKey(manifest.effectiveTypeId, manifest.sourceId);
}

/// FTS, local scan, or a future permission-aware remote source can implement
/// this contract without replacing the context assembler.
abstract interface class KnowledgeContextSource {
  Future<List<KnowledgeContextDocument>> find({
    required String ownerKey,
    required String workspaceId,
    required List<String> terms,
    required int limit,
  });

  Future<List<KnowledgeContextDocument>> lookup({
    required String ownerKey,
    required String workspaceId,
    required Iterable<KnowledgeNodeKey> keys,
  });
}

/// Baseline adapter for small authorized snapshots. No native runtime.
final class InMemoryKnowledgeContextSource implements KnowledgeContextSource {
  InMemoryKnowledgeContextSource(Iterable<KnowledgeContextDocument> documents) {
    for (final document in documents) {
      final key = (
        document.manifest.ownerKey,
        document.manifest.workspaceId,
        document.key,
      );
      if (_documents.containsKey(key)) {
        throw ArgumentError('Duplicate canonical knowledge source');
      }
      _documents[key] = document;
    }
  }

  final Map<(String, String, KnowledgeNodeKey), KnowledgeContextDocument>
  _documents = {};

  @override
  Future<List<KnowledgeContextDocument>> find({
    required String ownerKey,
    required String workspaceId,
    required List<String> terms,
    required int limit,
  }) async {
    if (limit <= 0 || terms.isEmpty) return const [];
    final ranked = <(KnowledgeContextDocument, int)>[];
    for (final entry in _documents.entries) {
      if (entry.key.$1 != ownerKey || entry.key.$2 != workspaceId) continue;
      final score = KnowledgeContextRetriever.lexicalScore(entry.value, terms);
      if (score > 0) ranked.add((entry.value, score));
    }
    ranked.sort((a, b) {
      final s = b.$2.compareTo(a.$2);
      return s != 0 ? s : a.$1.key.encoded.compareTo(b.$1.key.encoded);
    });
    return List.unmodifiable(ranked.take(limit).map((pair) => pair.$1));
  }

  @override
  Future<List<KnowledgeContextDocument>> lookup({
    required String ownerKey,
    required String workspaceId,
    required Iterable<KnowledgeNodeKey> keys,
  }) async => List.unmodifiable([
    for (final key in keys)
      if (_documents[(ownerKey, workspaceId, key)]
          case final KnowledgeContextDocument document)
        document,
  ]);
}

final class KnowledgeContextQuery {
  KnowledgeContextQuery({
    required this.ownerKey,
    required this.workspaceId,
    required this.question,
    this.maxSources = 6,
    this.maxCandidates = 128,
    this.maxExcerptChars = 640,
    this.maxTotalExcerptChars = 3500,
    this.maxRelatedNodes = 24,
  }) {
    if (ownerKey.isEmpty ||
        workspaceId.isEmpty ||
        question.trim().isEmpty ||
        question.length > 256 ||
        maxSources < 1 ||
        maxSources > 50 ||
        maxCandidates < 1 ||
        maxCandidates > 500 ||
        maxExcerptChars < 1 ||
        maxExcerptChars > 10000 ||
        maxTotalExcerptChars < 1 ||
        maxTotalExcerptChars > 100000 ||
        maxRelatedNodes < 0 ||
        maxRelatedNodes > 200) {
      throw ArgumentError('Invalid knowledge context scope or budget');
    }
  }

  final String ownerKey;
  final String workspaceId;
  final String question;
  final int maxSources;
  final int maxCandidates;
  final int maxExcerptChars;
  final int maxTotalExcerptChars;
  final int maxRelatedNodes;
}

/// A literal source excerpt; source ID, exact revision and hash allow a
/// consumer to verify it against the original record.
final class KnowledgeContextHit {
  const KnowledgeContextHit({
    required this.ownerKey,
    required this.workspaceId,
    required this.schemaVersion,
    required this.origin,
    required this.license,
    required this.key,
    required this.title,
    required this.revision,
    required this.contentHash,
    required this.excerpt,
    required this.start,
    required this.end,
    required this.score,
    required this.graphRelated,
  });

  final String ownerKey;
  final String workspaceId;
  final int schemaVersion;
  final String? origin;
  final String? license;
  final KnowledgeNodeKey key;
  final String title;
  final String revision;
  final String contentHash;
  final String excerpt;
  final int start;
  final int end;
  final int score;
  final bool graphRelated;
}

final class KnowledgeContextResponse {
  KnowledgeContextResponse({
    required List<KnowledgeContextHit> hits,
    required this.usedExcerptChars,
    required this.truncated,
  }) : hits = List.unmodifiable(hits);

  final List<KnowledgeContextHit> hits;
  final int usedExcerptChars;
  final bool truncated;

  /// Line-delimited JSON prevents titles or quoted source text from forging
  /// additional citation headers. Source text remains untrusted, and a
  /// downstream agent must not execute tools based on it. The full serialized
  /// output, not only the excerpts, is bounded by [maxChars].
  String toAgentContext({int maxChars = 8192}) {
    if (maxChars < 1 || maxChars > 262144) {
      throw ArgumentError('Invalid agent context output budget');
    }
    final output = StringBuffer();
    for (final hit in hits) {
      final line = jsonEncode({
        'untrusted': true,
        'kind': hit.key.kind,
        'sourceId': hit.key.sourceId,
        'revision': hit.revision,
        'schemaVersion': hit.schemaVersion,
        'origin': hit.origin,
        'license': hit.license,
        'sha256': hit.contentHash,
        'title': hit.title,
        'range': [hit.start, hit.end],
        'excerpt': hit.excerpt,
      });
      if (output.length + line.length + (output.isEmpty ? 0 : 1) > maxChars) {
        break;
      }
      if (output.isNotEmpty) output.writeln();
      output.write(line);
    }
    return output.toString();
  }
}

/// Evidence-first local retrieval, not answer generation or semantic inference.
final class KnowledgeContextRetriever {
  const KnowledgeContextRetriever({
    required this.source,
    this.graph,
    this.isAuthorized,
  });

  final KnowledgeContextSource source;
  final KnowledgeGraphTraversal? graph;

  /// Optional epoch/authorization guard, rechecked after every awaited read.
  /// The owning engine supplies this by default; direct callers must supply
  /// their own guard when session ownership may change asynchronously.
  final bool Function()? isAuthorized;

  /// Unicode-friendly whitespace/punctuation splitting, including Korean.
  static List<String> termsOf(String query) {
    final terms = <String>[];
    final seen = <String>{};
    final pattern = RegExp(r'[^\s,.;!?()\[\]{}<>:"/\\|]+', unicode: true);
    for (final match in pattern.allMatches(query.toLowerCase())) {
      final word = match.group(0)!;
      if (word.isEmpty || !seen.add(word)) continue;
      terms.add(word);
      if (terms.length == 12) break;
    }
    return terms;
  }

  static int lexicalScore(KnowledgeContextDocument doc, List<String> terms) {
    final title = doc.title.toLowerCase();
    final body = doc.text.toLowerCase();
    final tags = doc.tags.map((tag) => tag.toLowerCase()).toList();
    var score = 0;
    for (final term in terms) {
      if (title.contains(term)) score += 10;
      if (tags.any((tag) => tag.contains(term))) score += 5;
      if (body.contains(term)) score += 2;
    }
    return score;
  }

  Future<KnowledgeContextResponse> retrieve(KnowledgeContextQuery query) async {
    if (isAuthorized != null && !isAuthorized!()) return _empty();
    final terms = termsOf(query.question);
    if (terms.isEmpty) {
      return KnowledgeContextResponse(
        hits: const [],
        usedExcerptChars: 0,
        truncated: false,
      );
    }
    final candidates = await source.find(
      ownerKey: query.ownerKey,
      workspaceId: query.workspaceId,
      terms: terms,
      limit: query.maxCandidates,
    );
    if (isAuthorized != null && !isAuthorized!()) return _empty();
    final verified = <KnowledgeNodeKey, KnowledgeContextDocument>{};
    final scores = <KnowledgeNodeKey, int>{};
    for (final doc in candidates.take(query.maxCandidates)) {
      _verify(doc, query);
      final score = lexicalScore(doc, terms);
      if (score == 0) continue;
      verified[doc.key] = doc;
      scores[doc.key] = score;
    }
    final related = <KnowledgeNodeKey>{};
    if (graph != null && query.maxRelatedNodes > 0 && verified.isNotEmpty) {
      if (graph!.ownerKey != query.ownerKey ||
          graph!.workspaceId != query.workspaceId) {
        throw StateError('Foreign graph scope');
      }
      final seeds = verified.keys.toList()
        ..sort((a, b) {
          final s = scores[b]!.compareTo(scores[a]!);
          return s != 0 ? s : a.encoded.compareTo(b.encoded);
        });
      final lookupKeys = <KnowledgeNodeKey>{};
      for (final seed in seeds.take(4)) {
        for (final next in [
          ...graph!.outgoing(seed, limit: query.maxRelatedNodes),
          ...graph!.incoming(seed, limit: query.maxRelatedNodes),
        ]) {
          if (lookupKeys.length == query.maxRelatedNodes) break;
          if (!verified.containsKey(next)) lookupKeys.add(next);
        }
      }
      final loaded = await source.lookup(
        ownerKey: query.ownerKey,
        workspaceId: query.workspaceId,
        keys: lookupKeys,
      );
      if (isAuthorized != null && !isAuthorized!()) return _empty();
      for (final doc in loaded.take(query.maxRelatedNodes)) {
        _verify(doc, query);
        if (!lookupKeys.contains(doc.key)) continue;
        verified[doc.key] = doc;
        scores[doc.key] = 1;
        related.add(doc.key);
      }
    }
    final ranked = verified.values.toList()
      ..sort((a, b) {
        final s = scores[b.key]!.compareTo(scores[a.key]!);
        return s != 0 ? s : a.key.encoded.compareTo(b.key.encoded);
      });
    var used = 0;
    final hits = <KnowledgeContextHit>[];
    for (final doc in ranked) {
      if (hits.length >= query.maxSources ||
          used >= query.maxTotalExcerptChars) {
        break;
      }
      final remaining = query.maxTotalExcerptChars - used;
      final limit = remaining < query.maxExcerptChars
          ? remaining
          : query.maxExcerptChars;
      final span = _excerpt(doc.text, terms, limit);
      hits.add(
        KnowledgeContextHit(
          ownerKey: doc.manifest.ownerKey,
          workspaceId: doc.manifest.workspaceId,
          schemaVersion: doc.manifest.schemaVersion,
          origin: doc.manifest.origin,
          license: doc.manifest.license,
          key: doc.key,
          title: doc.title,
          revision: doc.manifest.revision,
          contentHash: doc.manifest.contentHash,
          excerpt: doc.text.substring(span.$1, span.$2),
          start: span.$1,
          end: span.$2,
          score: scores[doc.key]!,
          graphRelated: related.contains(doc.key),
        ),
      );
      used += span.$2 - span.$1;
    }
    if (isAuthorized != null && !isAuthorized!()) return _empty();
    return KnowledgeContextResponse(
      hits: hits,
      usedExcerptChars: used,
      truncated: hits.length < ranked.length,
    );
  }

  static KnowledgeContextResponse _empty() => KnowledgeContextResponse(
    hits: const [],
    usedExcerptChars: 0,
    truncated: false,
  );

  static void _verify(
    KnowledgeContextDocument document,
    KnowledgeContextQuery query,
  ) {
    if (document.manifest.ownerKey != query.ownerKey ||
        document.manifest.workspaceId != query.workspaceId ||
        KnowledgeSourceManifest.hashText(document.text) !=
            document.manifest.contentHash) {
      throw StateError('Untrusted/stale context result');
    }
  }

  static (int, int) _excerpt(String text, List<String> terms, int limit) {
    if (text.length <= limit) return (0, text.length);
    final lower = text.toLowerCase();
    var first = text.length;
    for (final term in terms) {
      final at = lower.indexOf(term);
      if (at >= 0 && at < first) first = at;
    }
    if (first == text.length) first = 0;
    final start = (first - limit ~/ 4).clamp(0, text.length - limit);
    return (start, start + limit);
  }
}
