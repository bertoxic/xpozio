import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'report_markdown.dart';

enum ReportFormat {
  pdf('PDF', 'pdf'),
  word('Word', 'docx'),
  markdown('Markdown', 'md');

  const ReportFormat(this.label, this.extension);
  final String label;
  final String extension;
}

Future<Uint8List> exportReport(
  ReportFormat format,
  String title,
  String body,
) => Isolate.run(() async {
  if (format == ReportFormat.markdown) {
    return Uint8List.fromList(utf8.encode(body));
  }
  final blocks = parseReport(title, body);
  return format == ReportFormat.word
      ? _WordReport().encode(blocks)
      : await _pdf(title, blocks);
});

Future<Uint8List> _pdf(String title, List<ReportBlock> blocks) async {
  final fonts = Platform.isWindows
      ? '${Platform.environment['WINDIR'] ?? r'C:\Windows'}/Fonts'
      : '';
  Future<pw.Font?> font(String name) async {
    if (fonts.isEmpty) return null;
    try {
      return pw.Font.ttf(
        ByteData.sublistView(await File('$fonts/$name').readAsBytes()),
      );
    } on FileSystemException {
      return null;
    }
  }

  final resolved = await Future.wait([
    font('segoeui.ttf'),
    font('segoeuib.ttf'),
    font('segoeuii.ttf'),
    font('segoeuiz.ttf'),
    font('consola.ttf'),
    font('seguisym.ttf'),
    font('georgiab.ttf'),
  ]);
  final base = resolved[0] ?? pw.Font.helvetica();
  final bold = resolved[1] ?? pw.Font.helveticaBold();
  final italic = resolved[2] ?? pw.Font.helveticaOblique();
  final boldItalic = resolved[3] ?? pw.Font.helveticaBoldOblique();
  final mono = resolved[4] ?? pw.Font.courier();
  final fallback = [?resolved[5]];
  final display = resolved[6] ?? pw.Font.timesBold();
  const ink = PdfColor.fromInt(0xff1b302b);
  const muted = PdfColor.fromInt(0xff465c54);
  const accent = PdfColor.fromInt(0xff24654f);
  const linkColor = PdfColor.fromInt(0xff14618b);
  const line = PdfColor.fromInt(0xffd2e0d8);
  const tint = PdfColor.fromInt(0xffeef5f1);
  const pale = PdfColor.fromInt(0xfff6f9f7);

  pw.RichText text(
    List<ReportRun> runs, {
    double size = 11,
    bool headline = false,
    bool quote = false,
    bool title = false,
    PdfColor color = ink,
    PdfColor links = linkColor,
    String? marker,
    bool tableCell = false,
  }) => pw.RichText(
    overflow: tableCell ? pw.TextOverflow.visible : pw.TextOverflow.span,
    text: pw.TextSpan(
      style: pw.TextStyle(
        font: title
            ? display
            : headline
            ? bold
            : quote
            ? italic
            : base,
        fontSize: size,
        fontFallback: fallback,
        color: color,
        lineSpacing: tableCell ? 2 : 4,
      ),
      children: [
        if (marker != null)
          pw.TextSpan(
            text: '$marker  ',
            style: pw.TextStyle(font: bold, color: accent),
          ),
        for (final part in runs)
          pw.TextSpan(
            text: part.text,
            style: pw.TextStyle(
              font: part.code
                  ? mono
                  : title && !part.italic
                  ? display
                  : (headline || part.bold) && (quote || part.italic)
                  ? boldItalic
                  : headline || part.bold
                  ? bold
                  : quote || part.italic
                  ? italic
                  : base,
              color: part.link == null ? color : links,
              decoration: part.link != null
                  ? pw.TextDecoration.underline
                  : part.strike
                  ? pw.TextDecoration.lineThrough
                  : null,
            ),
            annotation: part.link == null
                ? null
                : pw.AnnotationUrl(part.link.toString()),
          ),
      ],
    ),
  );

  pw.Widget pageLabel(String label, {bool wordmark = false}) => pw.Text(
    label,
    style: pw.TextStyle(
      font: wordmark ? bold : base,
      fontSize: wordmark ? 11 : 9,
      letterSpacing: wordmark ? 2 : .3,
      color: wordmark ? accent : muted,
      fontFallback: fallback,
    ),
  );

  pw.Widget paragraph(ReportParagraph block) {
    final heading = block.heading != 0;
    final result = text(
      block.runs,
      size: switch (block.heading) {
        1 || 2 => 19,
        3 => 14,
        0 when block.code => 9.5,
        _ => 11,
      },
      headline: heading,
      quote: block.quote,
      color: heading ? accent : (block.quote ? muted : ink),
      marker: block.marker,
    );
    if (block.quote || block.code) {
      return pw.DecoratedBox(
        decoration: pw.BoxDecoration(
          color: block.code ? pale : tint,
          border: pw.Border(
            left: pw.BorderSide(color: block.code ? line : accent, width: 2),
          ),
        ),
        child: pw.SizedBox(
          width: double.infinity,
          child: pw.Padding(
            padding: const pw.EdgeInsets.fromLTRB(13, 9, 13, 9),
            child: result,
          ),
        ),
      );
    }
    if (block.indent == 0) return result;
    return pw.Padding(
      padding: pw.EdgeInsets.only(
        left: (block.indent * 12).clamp(0, 96).toDouble(),
      ),
      child: result,
    );
  }

  final cover = blocks.first as ReportParagraph;
  final titleLength = cover.runs.fold(
    0,
    (length, run) => length + run.text.length,
  );
  final document = pw.Document(title: title, creator: 'Xpozio');
  document.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.letter,
      margin: const pw.EdgeInsets.fromLTRB(54, 33, 54, 28),
      maxPages: 150,
      header: (page) => pw.Column(
        mainAxisSize: pw.MainAxisSize.min,
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pageLabel('XPOZIO', wordmark: true),
          pw.SizedBox(height: 9),
          pw.Container(height: .7, color: line),
          pw.SizedBox(height: page.pageNumber == 1 ? 29 : 20),
        ],
      ),
      footer: (page) => pw.Column(
        mainAxisSize: pw.MainAxisSize.min,
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.SizedBox(height: 16),
          pw.Container(height: .7, color: line),
          pw.SizedBox(height: 8),
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pageLabel('${page.pageNumber} / ${page.pagesCount}'),
          ),
        ],
      ),
      build: (_) => [
        pw.Container(
          alignment: pw.Alignment.centerLeft,
          child: pw.Container(width: 38, height: 4, color: accent),
        ),
        pw.SizedBox(height: 13),
        text(
          cover.runs,
          size: titleLength > 100 ? 29 : 36,
          headline: true,
          title: true,
        ),
        pw.SizedBox(height: 18),
        pw.Container(height: .7, color: line),
        pw.SizedBox(height: 19),
        for (final block in blocks.skip(1))
          ...switch (block) {
            ReportParagraph() => [
              if (block.heading != 0) ...[
                pw.NewPage(freeSpace: block.heading <= 2 ? 78 : 58),
                pw.SizedBox(height: block.heading <= 2 ? 9 : 5),
              ],
              if (block.runs.isNotEmpty) paragraph(block),
              pw.SizedBox(
                height: block.marker != null || block.heading != 0 ? 6 : 11,
              ),
            ],
            ReportTable() => [
              pw.NewPage(freeSpace: 75),
              pw.Table(
                border: const pw.TableBorder(
                  bottom: pw.BorderSide(color: line, width: .6),
                  horizontalInside: pw.BorderSide(color: line, width: .5),
                ),
                children: [
                  for (final (index, row) in block.rows.indexed)
                    pw.TableRow(
                      repeat: index == 0,
                      decoration: pw.BoxDecoration(
                        color: index == 0
                            ? accent
                            : (index.isEven ? pale : PdfColors.white),
                      ),
                      children: [
                        for (final cell in row)
                          pw.Padding(
                            padding: const pw.EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            child: text(
                              cell,
                              size: block.rows.first.length <= 5 ? 9.5 : 8.5,
                              headline: index == 0,
                              color: index == 0 ? PdfColors.white : ink,
                              links: index == 0 ? PdfColors.white : linkColor,
                              tableCell: true,
                            ),
                          ),
                      ],
                    ),
                ],
              ),
              pw.SizedBox(height: 12),
            ],
          },
      ],
    ),
  );
  return document.save();
}

const _wordNs = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main';
const _officeRels =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const _packageRels =
    'http://schemas.openxmlformats.org/package/2006/relationships';
const _wordType =
    'application/vnd.openxmlformats-officedocument.wordprocessingml';
const _declaration = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';

String _xml(String value) => const HtmlEscape(HtmlEscapeMode.attribute).convert(
  value.replaceAll(RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\ufffe\uffff]'), ''),
);

class _WordReport {
  final _links = <Uri, String>{};

  Uint8List encode(List<ReportBlock> blocks) {
    final body = blocks
        .map(
          (block) => switch (block) {
            ReportParagraph() => _paragraph(block),
            ReportTable() => _table(block),
          },
        )
        .join();
    final parts = {
      '[Content_Types].xml':
          '''
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/word/document.xml" ContentType="$_wordType.document.main+xml"/>
  <Override PartName="/word/styles.xml" ContentType="$_wordType.styles+xml"/>
</Types>''',
      '_rels/.rels':
          '''
<Relationships xmlns="$_packageRels">
  <Relationship Id="rId1" Type="$_officeRels/officeDocument" Target="word/document.xml"/>
</Relationships>''',
      'word/_rels/document.xml.rels':
          '''
<Relationships xmlns="$_packageRels">
  <Relationship Id="rIdStyles" Type="$_officeRels/styles" Target="styles.xml"/>
  ${_links.entries.map((link) => '<Relationship Id="${link.value}" Type="$_officeRels/hyperlink" Target="${_xml(link.key.toString())}" TargetMode="External"/>').join()}
</Relationships>''',
      'word/document.xml':
          '''
<w:document xmlns:w="$_wordNs" xmlns:r="$_officeRels">
  <w:body>
    $body
    <w:sectPr>
      <w:pgSz w:w="12240" w:h="15840"/>
      <w:pgMar w:top="1100" w:right="1440" w:bottom="1100" w:left="1440" w:header="600" w:footer="600" w:gutter="0"/>
    </w:sectPr>
  </w:body>
</w:document>''',
      'word/styles.xml': _styles(),
    };
    final archive = Archive();
    for (final part in parts.entries) {
      final data = utf8.encode('$_declaration${part.value}');
      archive.addFile(ArchiveFile.bytes(part.key, data));
    }
    return ZipEncoder().encodeBytes(archive);
  }

  String _paragraph(
    ReportParagraph block, {
    bool header = false,
    bool inTable = false,
  }) {
    final style = switch (block.heading) {
      1 => 'Title',
      > 1 => 'Heading${block.heading - 1}',
      _ when inTable => 'TableText',
      _ when block.quote => 'Quote',
      _ => 'Normal',
    };
    final ind = block.indent == 0
        ? ''
        : '<w:ind w:left="${block.indent * 280}"/>';
    final marker = block.marker;
    final runs = block.runs.map((run) => _run(run, forceBold: header)).join();
    return '<w:p><w:pPr><w:pStyle w:val="$style"/>$ind</w:pPr>'
        '${marker == null ? '' : '<w:r><w:t xml:space="preserve">${_xml(marker)}  </w:t></w:r>'}'
        '$runs</w:p>';
  }

  String _run(ReportRun run, {required bool forceBold}) {
    final link = run.link;
    final formatting = [
      if (link != null) '<w:rStyle w:val="Hyperlink"/>',
      if (run.code) '<w:rFonts w:ascii="Consolas" w:hAnsi="Consolas"/>',
      if (run.bold || forceBold) '<w:b/>',
      if (run.italic) '<w:i/>',
      if (run.strike) '<w:strike/>',
    ].join();
    final content = run.text
        .split('\n')
        .map((line) => '<w:t xml:space="preserve">${_xml(line)}</w:t>')
        .join('<w:br/>');
    final element = '<w:r><w:rPr>$formatting</w:rPr>$content</w:r>';
    if (link == null) return element;
    final id = _links.putIfAbsent(link, () => 'rIdLink${_links.length + 1}');
    return '<w:hyperlink r:id="$id">$element</w:hyperlink>';
  }

  String _table(ReportTable table) {
    final width = 9360 ~/ table.rows.first.length;
    return '''
<w:tbl>
  <w:tblPr>
    <w:tblW w:w="9360" w:type="dxa"/>
    <w:tblBorders>${['top', 'left', 'bottom', 'right', 'insideH', 'insideV'].map((edge) => '<w:$edge w:val="single" w:sz="4" w:color="CCD6D1"/>').join()}</w:tblBorders>
    <w:tblCellMar><w:top w:w="85" w:type="dxa"/><w:left w:w="135" w:type="dxa"/><w:bottom w:w="85" w:type="dxa"/><w:right w:w="135" w:type="dxa"/></w:tblCellMar>
  </w:tblPr>
  <w:tblGrid>${List.filled(table.rows.first.length, '<w:gridCol w:w="$width"/>').join()}</w:tblGrid>
  ${table.rows.indexed.map((entry) {
      final (index, row) = entry;
      final header = index == 0;
      return '<w:tr>${header ? '<w:trPr><w:tblHeader/></w:trPr>' : ''}'
          '${row.map((cell) => '<w:tc><w:tcPr><w:tcW w:w="$width" w:type="dxa"/>${header ? '<w:shd w:val="clear" w:fill="E8EFEB"/>' : ''}</w:tcPr>${_paragraph(ReportParagraph(cell), header: header, inTable: true)}</w:tc>').join()}'
          '</w:tr>';
    }).join()}
</w:tbl>''';
  }

  String _styles() =>
      '''
<w:styles xmlns:w="$_wordNs">
  <w:style w:type="paragraph" w:default="1" w:styleId="Normal">
    <w:name w:val="Normal"/>
    <w:pPr><w:spacing w:after="140" w:line="280" w:lineRule="auto"/></w:pPr>
    <w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri"/><w:sz w:val="22"/></w:rPr>
  </w:style>
  <w:style w:type="paragraph" w:styleId="Title">
    <w:name w:val="Title"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/>
    <w:pPr><w:keepNext/><w:spacing w:after="280"/></w:pPr>
    <w:rPr><w:b/><w:sz w:val="50"/></w:rPr>
  </w:style>
  ${[32, 27, 24, 22, 22].indexed.map((entry) => '''
  <w:style w:type="paragraph" w:styleId="Heading${entry.$1 + 1}">
    <w:name w:val="heading ${entry.$1 + 1}"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/>
    <w:pPr><w:keepNext/><w:spacing w:before="220" w:after="100"/><w:outlineLvl w:val="${entry.$1}"/></w:pPr>
    <w:rPr><w:b/><w:sz w:val="${entry.$2}"/></w:rPr>
  </w:style>''').join()}
  <w:style w:type="paragraph" w:styleId="Quote">
    <w:name w:val="Quote"/><w:basedOn w:val="Normal"/>
    <w:rPr><w:i/><w:color w:val="4E6259"/></w:rPr>
  </w:style>
  <w:style w:type="paragraph" w:styleId="TableText">
    <w:name w:val="Table Text"/><w:basedOn w:val="Normal"/>
    <w:pPr><w:spacing w:after="0"/></w:pPr>
    <w:rPr><w:sz w:val="20"/></w:rPr>
  </w:style>
  <w:style w:type="character" w:styleId="Hyperlink">
    <w:name w:val="Hyperlink"/>
    <w:rPr><w:color w:val="135B94"/><w:u w:val="single"/></w:rPr>
  </w:style>
</w:styles>''';
}
