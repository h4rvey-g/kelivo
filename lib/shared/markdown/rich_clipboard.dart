import 'package:markstream/markstream.dart';
import 'package:super_clipboard/super_clipboard.dart';
import 'dart:convert';

String _plainHtml(String text) => text.isEmpty
    ? ''
    : '<p>${const HtmlEscape().convert(text).replaceAll('\n', '<br>')}</p>';

Future<void> copyRichTextSnapshot(
  String text, {
  String? markdown,
  ClipboardWriter? writer,
  void Function(Iterable<String>)? verifyBudget,
}) async {
  final html = markdown == null
      ? _plainHtml(text)
      : toHtml(const MarkdownParser().parse(markdown));
  verifyBudget?.call([text, html]);
  final clipboard = writer ?? SystemClipboard.instance;
  if (clipboard == null) {
    throw UnsupportedError('Rich clipboard is unavailable');
  }
  await clipboard.write([
    DataWriterItem()
      ..add(Formats.htmlText(html))
      ..add(Formats.plainText(text)),
  ]);
}

/// Snapshot before dismissing the native toolbar: dismissal can clear selection.
/// Both representations belong to one item so paste targets choose their format.
Future<void> copyRichMarkdownSelection(
  MarkstreamSelectionController controller, {
  required String text,
  ClipboardWriter? writer,
  int? byteLimit,
}) async {
  final documents = controller.selectedDocuments;
  if (documents.isEmpty) {
    return;
  }
  // A selection can span native text and Markdown in the same card.
  final markdownText = controller.selectedPlainText;
  final start = markdownText.isEmpty ? -1 : text.indexOf(markdownText);
  final html = start < 0
      ? _plainHtml(text)
      : _plainHtml(text.substring(0, start)) +
            documents.map(toHtml).join('\n') +
            _plainHtml(text.substring(start + markdownText.length));
  controller.verifyCopyBudget([text, html], byteLimit: byteLimit);
  final clipboard = writer ?? SystemClipboard.instance;
  if (clipboard == null) {
    throw UnsupportedError('Rich clipboard is unavailable');
  }
  final item = DataWriterItem()
    ..add(Formats.htmlText(html))
    ..add(Formats.plainText(text));
  await clipboard.write([item]);
}
