final _heading = RegExp(r'^( {0,3})(#{1,6})([ \t]+)(\S.*)$');
final _ordinal = RegExp(r'^\d{1,3}([.)])([ \t]+)');
final _listItem = RegExp(r'^( {0,3})(\d{1,9})([.)])([ \t]+)(\S.*)$');
final _standaloneItem = RegExp(
  r'^( {0,3})(?:\d{1,9}([.)])|([-+*]))[ \t]+(\S.*)$',
);
final _fence = RegExp(r'^ {0,3}(`{3,}|~{3,})(.*)$');
final _specialBlock = RegExp(
  r'^(?: {4}|\t| {0,3}(?:[>|<]|[-*+]\s|\d+[.)]\s|\[[^\]]+\]:|:?-{3,}|={3,}|\*{3,}|_{3,}))',
);

String withoutHeadingOrdinal(String text) => text.replaceFirst(_ordinal, '');
bool isDraftHeading(String text) => _heading.hasMatch(text);

Iterable<({String text, bool fenced})> draftMarkdownLines(String body) sync* {
  String? fence;
  for (final line in body.split('\n')) {
    final marker = _fence.firstMatch(line);
    final wasFenced = fence != null;
    if (marker != null) {
      if (fence == null) {
        fence = marker[1];
      } else if (marker[1]!.startsWith(fence) && marker[2]!.trim().isEmpty) {
        fence = null;
      }
    }
    yield (text: line, fenced: wasFenced || fence != null);
  }
}

/// Repairs structural numbering and exact repeats without rewriting prose.
String normalizeDraftStructure(String body) {
  final root = _Section(null);
  final parents = [root];
  for (final line in draftMarkdownLines(body.replaceAll('\r\n', '\n'))) {
    final heading = line.fenced ? null : _heading.firstMatch(line.text);
    if (heading == null) {
      parents.last.lines.add(line);
      continue;
    }
    final section = _Section(heading);
    while (parents.last.level >= section.level) {
      parents.removeLast();
    }
    parents.last.children.add(section);
    parents.add(section);
  }

  final output = <String>[];
  void write(_Section section, {int? number}) {
    if (section.heading case final heading?) {
      final prefix = '${heading[1]}${heading[2]}${heading[3]}';
      final original = heading[4]!;
      final ordinal = _ordinal.firstMatch(original);
      final title = number != null && ordinal != null
          ? '$number${ordinal[1]}${ordinal[2]}${original.substring(ordinal.end)}'
          : original;
      output.add('$prefix$title');
    }
    output.addAll(_cleanBody(section.lines));

    final seen = <String>{};
    final unique = section.children
        .where((child) => seen.add(child.signature))
        .toList();
    final counts = <int, int>{};
    for (final child in unique.where((child) => child.numbered)) {
      counts.update(child.level, (count) => count + 1, ifAbsent: () => 1);
    }
    final next = <int, int>{};
    for (final child in unique) {
      final number = child.numbered && counts[child.level]! > 1
          ? next.update(child.level, (value) => value + 1, ifAbsent: () => 1)
          : null;
      write(child, number: number);
    }
  }

  write(root);
  return output.join('\n').trim();
}

class _Section {
  _Section(this.heading);

  final RegExpMatch? heading;
  final lines = <({String text, bool fenced})>[];
  final children = <_Section>[];

  int get level => heading?[2]?.length ?? 0;
  bool get numbered => _ordinal.hasMatch(heading?[4] ?? '');
  String get signature => [
    '$level ${withoutHeadingOrdinal(heading?[4] ?? '').trim()}',
    lines
        .map((line) => line.text)
        .join('\n')
        .replaceFirst(RegExp(r'^(?:[ \t]*\n)+'), '')
        .replaceFirst(RegExp(r'(?:\n[ \t]*)+$'), ''),
    ...children.map((child) => child.signature),
  ].join('\u0000');
}

List<String> _cleanBody(List<({String text, bool fenced})> lines) {
  final result = <String>[];
  final block = <String>[];
  final paragraphs = <String>{};
  var plain = true;
  (String, String)? listStyle;
  var number = 0;
  var blank = false;
  // Repeated items can safely be removed from a flat list with no continuations.
  final listItems = lines
      .where((line) => line.text.trim().isNotEmpty)
      .map((line) => line.fenced ? null : _standaloneItem.firstMatch(line.text))
      .toList();
  final firstItem = listItems.firstOrNull;
  final standalone =
      firstItem != null &&
      listItems.every(
        (item) =>
            item != null &&
            item[1] == firstItem[1] &&
            item[2] == firstItem[2] &&
            item[3] == firstItem[3],
      );
  final items = <String>{};

  bool flush() {
    final duplicate =
        block.isNotEmpty && plain && !paragraphs.add(block.join('\n').trim());
    if (!duplicate) result.addAll(block);
    block.clear();
    plain = true;
    return duplicate;
  }

  for (final line in lines) {
    final text = line.text;
    if ((standalone ? _standaloneItem.firstMatch(text) : null) case final item?
        when !items.add(item[4]!.trimRight())) {
      continue;
    }
    if (!line.fenced && text.trim().isEmpty) {
      if (!flush()) result.add(text);
      blank = true;
      continue;
    }
    final item = line.fenced ? null : _listItem.firstMatch(text);
    if (item != null) {
      final style = (item[1]!, item[3]!);
      number = style == listStyle ? number + 1 : int.parse(item[2]!);
      listStyle = style;
      block.add('${item[1]}$number${item[3]}${item[4]}${item[5]}');
    } else {
      if (blank && text == text.trimLeft()) listStyle = null;
      block.add(text);
    }
    plain = plain && !line.fenced && !_specialBlock.hasMatch(text);
    blank = false;
  }
  flush();
  return result;
}
