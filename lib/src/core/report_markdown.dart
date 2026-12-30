import 'package:markdown/markdown.dart' as md;

import 'draft_structure.dart';

Uri? reportLink(String? address) {
  if (address == null ||
      address.length > 2048 ||
      RegExp(r'[\x00-\x20\x7f\\]').hasMatch(address)) {
    return null;
  }
  final uri = Uri.tryParse(address);
  return uri != null &&
          (uri.scheme == 'https' || uri.scheme == 'http') &&
          uri.hasAuthority &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty
      ? uri
      : null;
}

String reportPreview(String title, String body) {
  final firstLine = body.indexOf('\n');
  return firstLine >= 0 &&
          body.substring(0, firstLine).trimRight() == '# $title'
      ? body.substring(firstLine + 1).trimLeft()
      : body;
}

// Older reports wrapped source addresses in backticks. Keep those references
// clickable without changing the saved Markdown or linking fenced code blocks.
final reportMarkdown = md.ExtensionSet(
  md.ExtensionSet.gitHubFlavored.blockSyntaxes,
  [_QuotedLink(), ...md.ExtensionSet.gitHubFlavored.inlineSyntaxes],
);

class _QuotedLink extends md.InlineSyntax {
  _QuotedLink() : super(r'`(https?://[^\s`<>]+)`(?!`)', startCharacter: 0x60);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final address = match[1]!;
    final link = reportLink(address);
    final element = md.Element.text(link == null ? 'code' : 'a', address);
    if (link != null) element.attributes['href'] = link.toString();
    parser.addNode(element);
    return true;
  }
}

typedef ReportRun = ({
  String text,
  bool bold,
  bool italic,
  bool code,
  bool strike,
  Uri? link,
});

sealed class ReportBlock {}

class ReportParagraph extends ReportBlock {
  ReportParagraph(
    this.runs, {
    this.heading = 0,
    this.quote = false,
    this.code = false,
    this.indent = 0,
    this.marker,
  });

  final List<ReportRun> runs;
  final int heading;
  final bool quote;
  final bool code;
  final int indent;
  final String? marker;
}

class ReportTable extends ReportBlock {
  ReportTable(this.rows);

  final List<List<List<ReportRun>>> rows;
}

List<ReportBlock> parseReport(String title, String body) {
  final nodes = md.Document(
    extensionSet: reportMarkdown,
    encodeHtml: false,
  ).parse(body);
  final first = nodes.firstOrNull;
  return [
    if (first is! md.Element || first.tag != 'h1')
      ReportParagraph(_runs([md.Text(title)]).toList(), heading: 1),
    ..._blocks(nodes),
  ];
}

String reportPlainText(String body, {bool includeOrdinals = true}) {
  String text(List<ReportRun> runs) => runs.map((run) => run.text).join();
  return parseReport('', body)
      .map(
        (block) => switch (block) {
          ReportParagraph(:final runs, :final heading)
              when !includeOrdinals && heading > 0 =>
            withoutHeadingOrdinal(text(runs)),
          ReportParagraph(:final runs, :final marker) =>
            '${includeOrdinals && marker != null ? '$marker ' : ''}${text(runs)}',
          ReportTable(:final rows) =>
            rows.map((row) => row.map(text).join(', ')).join('\n'),
        },
      )
      .where((line) => line.trim().isNotEmpty)
      .join('\n\n');
}

String draftProse(String markdown) => reportPlainText(
  markdown,
  includeOrdinals: false,
).replaceAll(RegExp(r'\s+'), ' ').trim();

final _sourceUrl = RegExp(r'''https?://[^\s<>`"\]]+''');

Set<String> draftSourceLinks(String markdown) => _sourceUrl
    .allMatches(markdown)
    .map((match) => match[0]!.replaceFirst(RegExp(r'[).,;]+$'), ''))
    .toSet();

List<String> missingDraftFacts(String original, String revised) =>
    _missingDraftFacts(
      original,
      revised,
      draftProse(original),
      draftProse(revised),
    );

List<String> _missingDraftFacts(
  String original,
  String revised,
  String before,
  String after,
) {
  final numbers = RegExp(r'\b\d+(?:[,.]\d+)*%?');
  Set<String> figures(String value) => numbers
      .allMatches(value)
      .map((match) => match[0]!.replaceAll(RegExp(r',(?=\d{3}\b)'), ''))
      .toSet();
  return [
    ...figures(before).difference(figures(after)),
    ...draftSourceLinks(original).difference(draftSourceLinks(revised)),
  ];
}

bool preservesDraftDetail(String original, String revised) {
  final before = draftProse(original);
  final after = draftProse(revised);
  return after.isNotEmpty &&
      after.length * 5 >= before.length * 4 &&
      _missingDraftFacts(original, revised, before, after).isEmpty;
}

Iterable<ReportBlock> _blocks(
  Iterable<md.Node> nodes, {
  bool quote = false,
  int indent = 0,
  String? marker,
}) sync* {
  final inline = <md.Node>[];
  ReportParagraph paragraph(
    Iterable<md.Node> content, {
    int heading = 0,
    bool code = false,
  }) {
    final block = ReportParagraph(
      _runs(content, code: code).toList(),
      heading: heading,
      quote: quote,
      code: code,
      indent: indent,
      marker: marker,
    );
    marker = null;
    return block;
  }

  for (final node in nodes) {
    final tag = node is md.Element ? node.tag : '';
    final heading = tag.length == 2 && tag.startsWith('h')
        ? int.tryParse(tag.substring(1)) ?? 0
        : 0;
    if (heading == 0 &&
        !const {
          'p',
          'ul',
          'ol',
          'blockquote',
          'pre',
          'table',
          'hr',
        }.contains(tag)) {
      inline.add(node);
      continue;
    }
    if (inline.isNotEmpty) {
      yield paragraph(inline);
      inline.clear();
    }
    final children = (node as md.Element).children ?? const <md.Node>[];
    switch (tag) {
      case 'ul':
      case 'ol':
        var number = int.tryParse(node.attributes['start'] ?? '') ?? 1;
        for (final item in children.whereType<md.Element>()) {
          yield* _blocks(
            item.children ?? const [],
            quote: quote,
            indent: indent + 1,
            marker: tag == 'ul' ? '•' : '${number++}.',
          );
        }
      case 'blockquote':
        yield* _blocks(
          children,
          quote: true,
          indent: indent + 1,
          marker: marker,
        );
        marker = null;
      case 'table':
        final rows = [
          for (final group in children.whereType<md.Element>())
            for (final row
                in (group.children ?? const []).whereType<md.Element>())
              [
                for (final cell
                    in (row.children ?? const []).whereType<md.Element>())
                  _runs(cell.children ?? const []).toList(),
              ],
        ];
        if (rows.isNotEmpty && rows.first.isNotEmpty) yield ReportTable(rows);
      case 'pre':
        yield paragraph([md.Text(node.textContent.trimRight())], code: true);
      case 'hr':
        yield paragraph(const []);
      default:
        yield paragraph(children, heading: heading);
    }
  }
  if (inline.isNotEmpty) yield paragraph(inline);
}

Iterable<ReportRun> _runs(
  Iterable<md.Node> nodes, {
  bool bold = false,
  bool italic = false,
  bool code = false,
  bool strike = false,
  Uri? link,
}) sync* {
  for (final node in nodes) {
    if (node is md.Element && node.tag != 'br') {
      yield* _runs(
        node.tag == 'img'
            ? [md.Text(node.attributes['alt'] ?? 'Image')]
            : node.children ?? const [],
        bold: bold || node.tag == 'strong',
        italic: italic || node.tag == 'em',
        code: code || node.tag == 'code',
        strike: strike || node.tag == 'del',
        link: node.tag == 'a' ? reportLink(node.attributes['href']) : link,
      );
    } else {
      yield (
        text: node is md.Element ? '\n' : node.textContent,
        bold: bold,
        italic: italic,
        code: code,
        strike: strike,
        link: link,
      );
    }
  }
}
