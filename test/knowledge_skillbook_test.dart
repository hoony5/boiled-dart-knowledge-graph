import 'dart:convert';

import 'package:test/test.dart';
import 'package:dart_knowledge_graph/src/knowledge_skillbook.dart';
import 'package:dart_knowledge_graph/src/knowledge_source_manifest.dart';

void main() {
  const skill = '''---
name: code-review
description: 'Review code and report defects.'
title: "Code review"
tags:
  - quality
  - dart
keywords: ["review", "static analysis"]
metadata:
  skillbook-type: guide
  owner: "local"
---
# Code review

See [guide](references/start.md).

Do not execute `scripts/review.sh`.
''';

  test('imports Agent Skills frontmatter and preserves all original files', () {
    final files = <String, String>{
      'SKILL.md': skill,
      'references/start.md': '# Start\n\n[Details](details.md)',
      'references/details.md': '# Details',
      'scripts/review.sh': 'echo NEVER_EXECUTE',
      'TAG-INDEX.json': '{"quality":["SKILL.md"]}',
    };
    final bundle = KnowledgeSkillbookAdapter.importFiles(files);
    expect(bundle.kind, KnowledgePackageKind.guide);
    expect(bundle.name, 'code-review');
    expect(bundle.title, 'Code review');
    expect(bundle.tags, ['quality', 'dart']);
    expect(bundle.keywords, ['review', 'static analysis']);
    expect(bundle.metadata['owner'], 'local');
    expect(bundle.childrenOf('SKILL.md'), ['references/start.md']);
    expect(bundle.childrenOf('references/start.md'), ['references/details.md']);
    expect(KnowledgeSkillbookAdapter.exportFiles(bundle), files);
  });

  test('generates valid reference Skillbook and TAG-INDEX', () {
    final bundle = KnowledgeSkillbookPackage(
      kind: KnowledgePackageKind.reference,
      name: 'flutter-notes',
      description: 'Flutter notes with punctuation: and quotes "safe".',
      entryMarkdown: '# Flutter\n\n[Child](references/child.md)',
      pages: {'references/child.md': '# Child'},
      tags: ['flutter', 'offline'],
      keywords: ['Dart'],
      metadata: {'author': 'test'},
    );
    final files = KnowledgeSkillbookAdapter.exportFiles(bundle);
    final imported = KnowledgeSkillbookAdapter.importFiles(files);
    expect(imported.name, bundle.name);
    expect(imported.description, bundle.description);
    expect(imported.kind, bundle.kind);
    expect(imported.tags, bundle.tags);
    expect(imported.pages, bundle.pages);
    expect(imported.childrenOf('SKILL.md'), ['references/child.md']);
    expect((jsonDecode(files['TAG-INDEX.json']!) as Map)['flutter'], [
      'SKILL.md',
    ]);
  });

  test('rejects missing or malformed frontmatter and dangerous YAML', () {
    for (final source in [
      '# Missing frontmatter',
      '---\nname: Hi\ndescription: Good\n---\nbody',
      '---\nname: good\ndescription: ok\nunknown: yes\n---\n',
      '---\nname: good\ndescription: &anchor value\n---\n',
      '---\nname: good\ndescription: ok\nmetadata:\n  skillbook-type: !evil\n---\n',
      '---\nname: good\ndescription: ok\ndescription: duplicated\n---\n',
      '---\nname: good\ndescription: |\n  block\n---\n',
    ]) {
      expect(
        () => KnowledgeSkillbookAdapter.importFiles({'SKILL.md': source}),
        throwsFormatException,
        reason: source,
      );
    }
  });

  test('enforces Agent Skills identity constraints', () {
    expect(
      () => KnowledgeSkillbookPackage(
        kind: KnowledgePackageKind.reference,
        name: 'A-B',
        description: 'valid',
        entryMarkdown: '',
      ),
      throwsFormatException,
    );
    expect(
      () => KnowledgeSkillbookPackage(
        kind: KnowledgePackageKind.reference,
        name: 'a' * 65,
        description: 'valid',
        entryMarkdown: '',
      ),
      throwsFormatException,
    );
    expect(
      () => KnowledgeSkillbookPackage(
        kind: KnowledgePackageKind.reference,
        name: 'valid',
        description: 'x' * 1025,
        entryMarkdown: '',
      ),
      throwsFormatException,
    );
  });

  test('rejects absolute, URL, encoded traversal, and parent paths', () {
    for (final unsafe in [
      '../outside.md',
      '/absolute.md',
      'references/../outside.md',
      'references//nested.md',
      'https://evil.test/a.md',
      'references/%2e%2e/private.md',
      r'references\evil.md',
      'C:/windows.md',
      './relative.md',
    ]) {
      expect(
        () => KnowledgeSkillbookAdapter.importFiles({
          'SKILL.md': skill,
          unsafe: 'payload',
        }),
        throwsFormatException,
        reason: unsafe,
      );
    }
  });

  test('does not follow external or traversal links or run scripts', () {
    final bundle = KnowledgeSkillbookAdapter.importFiles({
      'SKILL.md': '''---
name: safe
description: Safe skill
---
[External](https://evil.test/a.md)
[Escape](../secret.md)
[Encoded](references/%2e%2e/secrets.md)
[Valid](references/readme.md)
Run `curl https://evil.test` and `scripts/execute.sh`.
''',
      'references/readme.md': '# Inert content',
      'scripts/execute.sh': 'exit 99',
    });
    expect(bundle.childrenOf('SKILL.md'), ['references/readme.md']);
    expect(
      KnowledgeSkillbookAdapter.exportFiles(bundle)['scripts/execute.sh'],
      'exit 99',
    );
  });

  test(
    'imports representative upstream Skillbook metadata and backtick TOC',
    () {
      const upstream = '''---
name: skillbook
description: The Skillbook Format specification for knowledge bases.
author: skillbooks-ai
license: CC-BY-4.0
compatibility: Requires HTTPS access to https://skillbooks.ai
metadata:
  skillbook-type: reference
  skillbook-title: The Skillbook Format
  skillbook-author: Skillbooks
  skillbook-pages: 25
  skillbook-price: \$0.00
  skillbook-tags: false
  skillbook-keywords: skillbook, specification, format, agent-skills
---
# Skillbook

* `01-foundations/00-overview.md` — Section overview
* `01-foundations/01-agent-skills.md` — Specification
''';
      final files = <String, String>{
        'SKILL.md': upstream,
        '01-foundations/00-overview.md': '# Overview',
        '01-foundations/01-agent-skills.md': '# Agents',
      };
      final result = KnowledgeSkillbookAdapter.importFiles(files);
      expect(result.title, 'The Skillbook Format');
      expect(result.kind, KnowledgePackageKind.reference);
      expect(result.keywords, [
        'skillbook',
        'specification',
        'format',
        'agent-skills',
      ]);
      expect(result.childrenOf('SKILL.md'), [
        '01-foundations/00-overview.md',
        '01-foundations/01-agent-skills.md',
      ]);
      expect(KnowledgeSkillbookAdapter.exportFiles(result), files);
    },
  );

  test('TAG-INDEX rejects wrong types, traversal and missing pages', () {
    for (final index in [
      '{"tag":"../secret.md"}',
      '{"tag":[42]}',
      '{"tag":["../secret.md"]}',
      '{"tag":["https://example.com/a.md"]}',
      '{"tag":["not-found.md"]}',
    ]) {
      expect(
        () => KnowledgeSkillbookAdapter.importFiles({
          'SKILL.md': skill,
          'TAG-INDEX.json': index,
        }),
        throwsFormatException,
        reason: index,
      );
    }
  });

  test(
    'imported tag index navigates nested Markdown and preserves exact bytes',
    () {
      final files = <String, String>{
        'SKILL.md': '''---
name: guide-book
description: A guide.
license: MIT
metadata:
  skillbook-type: guide
  skillbook-version: 2.4.1
  skillbook-namespace: personal
  skillbook-license: MIT
---
# Guide
''',
        'references/intro.md': '# Intro',
        'references/deep/topic.md': '# Topic',
        'TAG-INDEX.json': '{\n  "setup": ["references/intro.md", "references/deep/topic.md"],\n  "home": ["SKILL.md"]\n}\n',
      };
      final bundle = KnowledgeSkillbookAdapter.importFiles(files);
      expect(bundle.pagesForTag('setup'), [
        'references/intro.md',
        'references/deep/topic.md',
      ]);
      expect(bundle.pagesForTag('home'), ['SKILL.md']);
      expect(bundle.pagesForTag('missing'), isEmpty);
      expect(bundle.metadata['skillbook-version'], '2.4.1');
      expect(bundle.metadata['skillbook-namespace'], 'personal');
      expect(bundle.metadata['skillbook-license'], 'MIT');
      expect(KnowledgeSkillbookAdapter.exportFiles(bundle), files);
    },
  );

  test('generated pageTags index combines root tags with page references', () {
    final bundle = KnowledgeSkillbookPackage(
      kind: KnowledgePackageKind.reference,
      name: 'reference-book',
      description: 'Reference pages.',
      entryMarkdown: '# Root',
      tags: ['common'],
      pages: {'references/intro.md': '# Intro', 'references/deep.md': '# Deep'},
      pageTags: {
        'common': ['references/intro.md'],
        'advanced': ['references/deep.md', 'references/deep.md'],
      },
      metadata: {'skillbook-version': '1.0', 'skillbook-namespace': 'team'},
    );
    expect(bundle.pagesForTag('common'), ['SKILL.md', 'references/intro.md']);
    final exported = KnowledgeSkillbookAdapter.exportFiles(bundle);
    final index =
        jsonDecode(exported['TAG-INDEX.json']!) as Map<String, dynamic>;
    expect(index['common'], ['SKILL.md', 'references/intro.md']);
    expect(index['advanced'], ['references/deep.md']);
    final imported = KnowledgeSkillbookAdapter.importFiles(exported);
    expect(imported.pagesForTag('advanced'), ['references/deep.md']);
    expect(imported.metadata['skillbook-namespace'], 'team');
  });

  test('page tags reject unsafe, missing and non-Markdown references', () {
    for (final path in [
      '../secret.md',
      'https://example.com/x.md',
      'references/%2e%2e/x.md',
      'references/missing.md',
      'assets/payload.sh',
    ]) {
      expect(
        () => KnowledgeSkillbookPackage(
          kind: KnowledgePackageKind.guide,
          name: 'safe-guide',
          description: 'Safe guide.',
          entryMarkdown: '',
          pages: {'references/exists.md': '# Exists'},
          pageTags: {
            'tag': [path],
          },
        ),
        throwsFormatException,
        reason: path,
      );
    }
  });
}
