import 'dart:convert';

import 'knowledge_source_manifest.dart';

/// A portable, inert Agent Skills / Skillbook document bundle.
/// No file system reads, link fetching, or script execution occur here.
final class KnowledgeSkillbookPackage {
  KnowledgeSkillbookPackage({
    required this.kind,
    required this.name,
    required this.description,
    required this.entryMarkdown,
    Map<String, String> pages = const {},
    Map<String, String> metadata = const {},
    List<String> tags = const [],
    List<String> keywords = const [],
    Map<String, List<String>> pageTags = const {},
    this.title,
    this.license,
    Map<String, String>? originalFiles,
  }) : pages = Map.unmodifiable(pages),
       metadata = Map.unmodifiable(metadata),
       tags = List.unmodifiable(tags),
       keywords = List.unmodifiable(keywords),
       pageTags = Map.unmodifiable(
         pageTags.map(
           (tag, paths) => MapEntry(tag, List<String>.unmodifiable(paths)),
         ),
       ),
       _originalFiles = originalFiles == null
           ? null
           : Map.unmodifiable(originalFiles) {
    _validateIdentity(name, description);
    if (license != null && (license!.trim().isEmpty || license!.length > 128)) {
      throw const FormatException('Invalid Skillbook license identifier');
    }
    _validateSize('SKILL.md', entryMarkdown);
    if (pages.length > 1024) {
      throw const FormatException('Skillbook exceeds file count limit');
    }
    var totalBytes = utf8.encode(entryMarkdown).length;
    for (final path in pages.keys) {
      _validatePath(path);
      if (path == 'SKILL.md' || !path.endsWith('.md')) {
        throw FormatException('Invalid Skillbook page: $path');
      }
      totalBytes += _validateSize(path, pages[path]!);
    }
    if (totalBytes > 16 * 1024 * 1024) {
      throw const FormatException('Skillbook exceeds memory budget');
    }
    _validateTagIndex(this.pageTags, this.pages);
  }

  final KnowledgePackageKind kind;
  final String name;
  final String description;
  final String entryMarkdown;
  final Map<String, String> pages;
  final Map<String, String> metadata;
  final List<String> tags;
  final List<String> keywords;

  /// Explicit tag-to-page navigation; root-level [tags] map to SKILL.md.
  final Map<String, List<String>> pageTags;
  final String? title;
  final String? license;
  final Map<String, String>? _originalFiles;

  List<String> pagesForTag(String tag) => List.unmodifiable({
    if (tags.contains(tag)) 'SKILL.md',
    ...?pageTags[tag],
  });

  /// Markdown TOC references, including nested reference pages.
  List<String> childrenOf(String path) {
    _validatePath(path);
    final content = path == 'SKILL.md' ? entryMarkdown : pages[path];
    if (content == null) return const [];
    final parent = path.contains('/')
        ? path.substring(0, path.lastIndexOf('/') + 1)
        : '';
    final found = <String>{};
    final links = RegExp(r'\[[^\]]+\]\(([^)]+)\)');
    for (final match in links.allMatches(content)) {
      var target = match.group(1)!.trim();
      if (target.startsWith('<') && target.endsWith('>')) {
        target = target.substring(1, target.length - 1);
      }
      target = target.split('#').first;
      if (target.isEmpty) continue;
      final candidate = '$parent$target';
      try {
        _validatePath(candidate);
        if (pages.containsKey(candidate)) found.add(candidate);
      } on FormatException {
        // An untrusted external or traversal link is never followed.
      }
    }
    // Skillbook TOCs commonly use inline code paths rather than Markdown links.
    for (final match in RegExp(
      r'`([a-zA-Z0-9_./-]+\.md)`',
    ).allMatches(content)) {
      final candidate = '$parent${match.group(1)!}';
      try {
        _validatePath(candidate);
        if (pages.containsKey(candidate)) found.add(candidate);
      } on FormatException {
        // Never resolve traversal paths.
      }
    }
    return List.unmodifiable(found);
  }
}

/// Supported YAML: simple string scalars, quoted strings, inline string lists,
/// block string lists (tags/keywords), and a flat `metadata:` string map.
/// Rejects YAML directives, aliases, merge keys, folded scalars and arbitrary
/// nested structures. Imported source files are retained byte-for-byte on export.
abstract final class KnowledgeSkillbookAdapter {
  static KnowledgeSkillbookPackage importFiles(Map<String, String> files) {
    if (files.length > 1024) {
      throw const FormatException('Skillbook exceeds file count limit');
    }
    var totalBytes = 0;
    for (final entry in files.entries) {
      totalBytes += _validateSize(entry.key, entry.value);
      if (totalBytes > 16 * 1024 * 1024) {
        throw const FormatException('Skillbook exceeds memory budget');
      }
    }
    if (!files.containsKey('SKILL.md')) {
      throw const FormatException('Missing SKILL.md');
    }
    for (final path in files.keys) {
      _validatePath(path);
      if (path != 'SKILL.md' &&
          path != 'TAG-INDEX.json' &&
          !path.endsWith('.md')) {
        // Non-Markdown assets are deliberately preserved but never executed.
        if (!path.startsWith('scripts/') && !path.startsWith('assets/')) {
          throw FormatException('Unexpected Skillbook file: $path');
        }
      }
    }
    final source = files['SKILL.md']!;
    final match = RegExp(r'^---\r?\n([\s\S]*?)\r?\n---(?:\r?\n|$)')
        .firstMatch(source);
    if (match == null) {
      throw const FormatException('Missing SKILL.md YAML frontmatter');
    }
    final yaml = _parseFrontmatter(match.group(1)!);
    final name = yaml['name'];
    final description = yaml['description'];
    if (name is! String || description is! String) {
      throw const FormatException('Skill requires name and description');
    }
    _validateIdentity(name, description);
    final metadata =
        (yaml['metadata'] as Map<String, String>?) ?? <String, String>{};
    final kindValue = metadata['skillbook-type'] ?? 'reference';
    final kind = switch (kindValue) {
      'reference' => KnowledgePackageKind.reference,
      'guide' => KnowledgePackageKind.guide,
      _ => throw const FormatException('Unsupported skillbook-type'),
    };
    final pages = <String, String>{};
    for (final entry in files.entries) {
      if (entry.key != 'SKILL.md' && entry.key.endsWith('.md')) {
        pages[entry.key] = entry.value;
      }
    }
    final pageTags = <String, List<String>>{};
    if (files.containsKey('TAG-INDEX.json')) {
      final decoded = jsonDecode(files['TAG-INDEX.json']!);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Invalid TAG-INDEX.json');
      }
      for (final entry in decoded.entries) {
        if (entry.key.isEmpty ||
            entry.value is! List ||
            !(entry.value as List).every((value) => value is String)) {
          throw const FormatException('Invalid TAG-INDEX.json entries');
        }
        pageTags[entry.key] = List<String>.from(entry.value as List);
      }
      _validateTagIndex(pageTags, pages);
    }
    return KnowledgeSkillbookPackage(
      kind: kind,
      name: name,
      description: description,
      entryMarkdown: source.substring(match.end),
      pages: pages,
      metadata: metadata,
      title: (yaml['title'] as String?) ?? metadata['skillbook-title'],
      license: (yaml['license'] as String?) ?? metadata['skillbook-license'],
      tags: yaml.containsKey('tags')
          ? _stringList(yaml['tags'])
          : _csv(metadata['skillbook-tags']),
      keywords: yaml.containsKey('keywords')
          ? _stringList(yaml['keywords'])
          : _csv(metadata['skillbook-keywords']),
      pageTags: pageTags,
      originalFiles: files,
    );
  }

  static Map<String, String> exportFiles(KnowledgeSkillbookPackage bundle) {
    if (bundle._originalFiles case final originals?) {
      return Map.unmodifiable(originals);
    }
    final lines = <String>[
      '---',
      'name: ${_quote(bundle.name)}',
      'description: ${_quote(bundle.description)}',
      if (bundle.title != null) 'title: ${_quote(bundle.title!)}',
      if (bundle.license != null) 'license: ${_quote(bundle.license!)}',
      if (bundle.keywords.isNotEmpty) 'keywords: ${_list(bundle.keywords)}',
      if (bundle.tags.isNotEmpty) 'tags: ${_list(bundle.tags)}',
      'metadata:',
      '  skillbook-type: ${_quote(bundle.kind.name)}',
      for (final entry in bundle.metadata.entries)
        if (entry.key != 'skillbook-type')
          '  ${_key(entry.key)}: ${_quote(entry.value)}',
      '---',
      bundle.entryMarkdown,
    ];
    final result = <String, String>{
      'SKILL.md': lines.join('\n'),
      ...bundle.pages,
    };
    if (bundle.tags.isNotEmpty || bundle.pageTags.isNotEmpty) {
      final index = <String, List<String>>{
        for (final tag in bundle.tags) tag: ['SKILL.md'],
      };
      for (final entry in bundle.pageTags.entries) {
        index[entry.key] = <String>{
          if (bundle.tags.contains(entry.key)) 'SKILL.md',
          ...entry.value,
        }.toList();
      }
      result['TAG-INDEX.json'] = jsonEncode(index);
    }
    return Map.unmodifiable(result);
  }
}

void _validateTagIndex(
  Map<String, List<String>> index,
  Map<String, String> pages,
) {
  for (final entry in index.entries) {
    if (entry.key.trim().isEmpty) {
      throw const FormatException('Empty TAG-INDEX tag');
    }
    for (final path in entry.value) {
      _validatePath(path);
      if (path != 'SKILL.md' &&
          (!path.endsWith('.md') || !pages.containsKey(path))) {
        throw FormatException('Unknown TAG-INDEX Markdown page: $path');
      }
    }
  }
}

void _validateIdentity(String name, String description) {
  if (name.length > 64 ||
      !RegExp(r'^[a-z0-9]+(?:-[a-z0-9]+)*$').hasMatch(name)) {
    throw const FormatException('Invalid Agent Skills name');
  }
  if (description.trim().isEmpty || description.length > 1024) {
    throw const FormatException('Invalid Agent Skills description');
  }
}

void _validatePath(String path) {
  if (path.isEmpty ||
      path.length > 256 ||
      path.startsWith('/') ||
      path.contains('\\') ||
      path.contains('?') ||
      path.contains('#') ||
      path.contains('%') ||
      path.contains(':') ||
      path.contains('\x00') ||
      path
          .split('/')
          .any((part) => part.isEmpty || part == '.' || part == '..') ||
      RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:').hasMatch(path)) {
    throw FormatException('Unsafe virtual path: $path');
  }
}

int _validateSize(String path, String content) {
  final size = utf8.encode(content).length;
  if (size > 256 * 1024) {
    throw FormatException('Skillbook file exceeds size budget: $path');
  }
  return size;
}

Map<String, Object> _parseFrontmatter(String source) {
  final output = <String, Object>{};
  String? section;
  for (final raw in source.split(RegExp(r'\r?\n'))) {
    if (raw.trim().isEmpty || raw.trimLeft().startsWith('#')) continue;
    if (raw.contains('\t') ||
        raw.trimLeft().startsWith('%') ||
        raw.trimLeft().startsWith('---')) {
      throw const FormatException('Unsupported YAML syntax');
    }
    final indent = raw.length - raw.trimLeft().length;
    if (indent == 0) {
      final match = RegExp(r'^([a-z][a-z0-9-]*):(?: (.*))?$').firstMatch(raw);
      if (match == null) throw const FormatException('Invalid YAML field');
      final key = match.group(1)!;
      if (!{
            'name',
            'description',
            'author',
            'license',
            'compatibility',
            'allowed-tools',
            'title',
            'keywords',
            'tags',
            'metadata',
          }.contains(key) ||
          output.containsKey(key)) {
        throw FormatException('Unknown or duplicate YAML field: $key');
      }
      final value = match.group(2);
      section = null;
      if (value == null || value.isEmpty) {
        if (key == 'metadata') {
          output[key] = <String, String>{};
        } else if (key == 'tags' || key == 'keywords') {
          output[key] = <String>[];
        } else {
          throw FormatException('Missing scalar: $key');
        }
        section = key;
      } else if (key == 'metadata') {
        throw const FormatException('Metadata must be a mapping');
      } else if (key == 'tags' || key == 'keywords') {
        output[key] = _parseInlineList(value);
      } else {
        output[key] = _scalar(value);
        if (key == 'compatibility' && (output[key]! as String).length > 500) {
          throw const FormatException('Compatibility exceeds 500 characters');
        }
      }
    } else if (indent == 2 && section == 'metadata') {
      final match = RegExp(r'^  ([a-z][a-z0-9-]*): (.+)$').firstMatch(raw);
      if (match == null) throw const FormatException('Invalid metadata field');
      final values = output['metadata']! as Map<String, String>;
      final key = match.group(1)!;
      if (values.containsKey(key)) {
        throw const FormatException('Duplicate metadata field');
      }
      values[key] = _scalar(match.group(2)!);
    } else if (indent == 2 && (section == 'tags' || section == 'keywords')) {
      if (!raw.startsWith('  - ')) {
        throw const FormatException('Invalid YAML list');
      }
      (output[section]! as List<String>).add(_scalar(raw.substring(4)));
    } else {
      throw const FormatException('Unsupported nested YAML');
    }
  }
  return output;
}

String _scalar(String input) {
  final value = input.trim();
  if (value.startsWith('"')) {
    try {
      final decoded = jsonDecode(value);
      if (decoded is String) return decoded;
    } on FormatException {
      // Strictly reject incomplete strings.
    }
    throw const FormatException('Invalid quoted YAML scalar');
  }
  if (value.startsWith("'")) {
    if (!value.endsWith("'") || value.length < 2) {
      throw const FormatException('Invalid single-quoted YAML scalar');
    }
    return value.substring(1, value.length - 1).replaceAll("''", "'");
  }
  if (value.isEmpty ||
      RegExp(r'(^[!&*>{}|@`\[\]{}-]|\s+#|:\s|\s$)').hasMatch(value)) {
    throw const FormatException('Unsupported YAML scalar');
  }
  return value;
}

List<String> _parseInlineList(String value) {
  if (!value.startsWith('[') || !value.endsWith(']')) {
    throw const FormatException('Expected inline YAML list');
  }
  // JSON arrays are a valid YAML subset and avoid ambiguous comma quoting.
  try {
    final parsed = jsonDecode(value);
    if (parsed is List && parsed.every((item) => item is String)) {
      return List<String>.from(parsed);
    }
  } on FormatException {
    // Rejected below.
  }
  throw const FormatException('Unsupported inline YAML list');
}

List<String> _stringList(Object? input) =>
    input == null ? const [] : List<String>.unmodifiable(input as List<String>);

List<String> _csv(String? input) => input == null || input.trim().isEmpty
    ? const []
    : List.unmodifiable(
        input
            .split(',')
            .map((item) => item.trim())
            .where((item) => item.isNotEmpty),
      );

String _quote(String value) => jsonEncode(value);
String _list(List<String> values) => jsonEncode(values);
String _key(String key) {
  if (!RegExp(r'^[a-z][a-z0-9-]*$').hasMatch(key)) {
    throw FormatException('Invalid metadata key: $key');
  }
  return key;
}
